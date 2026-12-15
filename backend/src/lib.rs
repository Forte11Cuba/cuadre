pub mod accounts;
pub mod attachments;
pub mod auth;
pub mod config;
pub mod contacts;
pub mod db;
pub mod error;
pub mod exports;
pub mod fx;
pub mod notifications;
pub mod operations;
pub mod stats;

use axum::{
    extract::State,
    http::{header, HeaderValue, Method, StatusCode},
    routing::{get, patch, post},
    Json, Router,
};
use rust_decimal::{Decimal, RoundingStrategy};
use serde::{Deserialize, Serialize};
use sqlx::PgPool;
use std::sync::Arc;
use tower_http::{
    cors::{AllowOrigin, Any, CorsLayer},
    limit::RequestBodyLimitLayer,
    trace::TraceLayer,
};

use crate::{config::Config, fx::FxService, notifications::NotificationService};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, sqlx::Type)]
#[sqlx(type_name = "currency_code", rename_all = "UPPERCASE")]
#[serde(rename_all = "UPPERCASE")]
pub enum CurrencyCode {
    Usd,
    Cup,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, sqlx::Type)]
#[sqlx(type_name = "account_kind", rename_all = "lowercase")]
#[serde(rename_all = "lowercase")]
pub enum AccountKind {
    Cash,
    Card,
}

#[derive(Clone)]
pub struct AppState {
    pub pool: PgPool,
    pub config: Arc<Config>,
    pub fx: Arc<FxService>,
    pub notifications: Arc<NotificationService>,
}

/// Round to 2 decimal places (commercial half-away-from-zero) and pad trailing zeros
/// so `serde-with-str` consistently formats values like `"490.00"` or `"0.00"`.
pub fn round_2dp(value: Decimal) -> Decimal {
    let mut rounded = value.round_dp_with_strategy(2, RoundingStrategy::MidpointAwayFromZero);
    if rounded.scale() < 2 {
        rounded.rescale(2);
    }
    rounded
}

#[derive(Serialize)]
struct HealthResponse {
    status: &'static str,
    version: &'static str,
    db: &'static str,
}

async fn health(State(state): State<AppState>) -> (StatusCode, Json<HealthResponse>) {
    let db_ok = sqlx::query_scalar::<_, i32>("SELECT 1")
        .fetch_one(&state.pool)
        .await
        .is_ok();

    if db_ok {
        (
            StatusCode::OK,
            Json(HealthResponse {
                status: "ok",
                version: env!("CARGO_PKG_VERSION"),
                db: "ok",
            }),
        )
    } else {
        (
            StatusCode::SERVICE_UNAVAILABLE,
            Json(HealthResponse {
                status: "degraded",
                version: env!("CARGO_PKG_VERSION"),
                db: "error",
            }),
        )
    }
}

fn build_cors_layer(allowed_origins: &[String]) -> CorsLayer {
    let base = CorsLayer::new()
        .allow_methods([
            Method::GET,
            Method::POST,
            Method::PATCH,
            Method::PUT,
            Method::DELETE,
            Method::OPTIONS,
        ])
        .allow_headers([
            header::AUTHORIZATION,
            header::CONTENT_TYPE,
            header::ACCEPT,
        ]);

    if allowed_origins.is_empty() {
        return base.allow_origin(Any);
    }

    let origins: Vec<HeaderValue> = allowed_origins
        .iter()
        .filter_map(|origin| HeaderValue::from_str(origin).ok())
        .collect();

    if origins.is_empty() {
        base.allow_origin(Any)
    } else {
        base.allow_origin(AllowOrigin::list(origins))
    }
}

pub fn build_router(state: AppState) -> Router {
    let cors = build_cors_layer(&state.config.cors_allowed_origins);

    Router::new()
        .route("/api/health", get(health))
        .route("/api/auth/login", post(auth::login))
        .route("/api/auth/refresh", post(auth::refresh))
        .route("/api/auth/logout", post(auth::logout))
        .route("/api/auth/me", get(auth::me))
        .route("/api/fx/latest", get(fx::get_latest))
        .route("/api/fx/refresh", post(fx::refresh))
        .route("/api/accounts/balances", get(accounts::get_balances))
        .route("/api/delivery-zones", get(accounts::list_delivery_zones))
        .route(
            "/api/delivery-zones/{id}",
            patch(accounts::update_delivery_zone),
        )
        .route(
            "/api/operations",
            get(operations::list_operations).post(operations::create_operation),
        )
        .route("/api/operations/adjustment", post(operations::create_adjustment))
        .route("/api/operations/{id}", get(operations::get_operation))
        .route("/api/operations/{id}/hold", post(operations::hold_operation))
        .route(
            "/api/operations/{id}/confirm",
            post(operations::confirm_operation),
        )
        .route(
            "/api/operations/{id}/settle-deposit",
            post(operations::settle_deposit),
        )
        .route(
            "/api/operations/{id}/review",
            post(operations::review_operation),
        )
        .route(
            "/api/operations/{id}/cancel",
            post(operations::cancel_operation),
        )
        .route(
            "/api/operations/{id}/reverse",
            post(operations::reverse_operation),
        )
        .route(
            "/api/operations/{id}/attachments",
            post(attachments::upload_attachment)
                .layer(axum::extract::DefaultBodyLimit::max(22 * 1024 * 1024)),
        )
        .route("/api/attachments/{id}", get(attachments::download_attachment))
        .route(
            "/api/operations/{id}/comments",
            post(attachments::create_comment),
        )
        .route("/api/devices/token", post(notifications::register_device_token))
        .route("/api/notifications", get(notifications::list_notifications))
        .route(
            "/api/notifications/{id}/read",
            post(notifications::mark_notification_read),
        )
        .route(
            "/api/notifications/read-all",
            post(notifications::mark_all_notifications_read),
        )
        .route("/api/events/stream", get(notifications::events_stream))
        .route("/api/stats/summary", get(stats::get_summary))
        .route("/api/stats/timeseries", get(stats::get_timeseries))
        .route("/api/exports/excel", get(exports::export_excel))
        .route("/api/exports/pdf", get(exports::export_pdf))
        .route(
            "/api/clients",
            get(contacts::list_clients).post(contacts::create_client),
        )
        .route(
            "/api/clients/{id}",
            patch(contacts::update_client).delete(contacts::delete_client),
        )
        .route(
            "/api/clients/{id}/avatar",
            get(contacts::get_client_avatar)
                .delete(contacts::delete_client_avatar)
                .merge(
                    post(contacts::upload_client_avatar)
                        .layer(axum::extract::DefaultBodyLimit::max(22 * 1024 * 1024)),
                ),
        )
        .route(
            "/api/clients/{id}/recipients",
            post(contacts::create_recipient),
        )
        .route(
            "/api/recipients/{id}",
            patch(contacts::update_recipient).delete(contacts::delete_recipient),
        )
        .route(
            "/api/recipients/{id}/avatar",
            get(contacts::get_recipient_avatar)
                .delete(contacts::delete_recipient_avatar)
                .merge(
                    post(contacts::upload_recipient_avatar)
                        .layer(axum::extract::DefaultBodyLimit::max(22 * 1024 * 1024)),
                ),
        )
        .layer(RequestBodyLimitLayer::new(22 * 1024 * 1024))
        .layer(cors)
        .layer(TraceLayer::new_for_http())
        .with_state(state)
}
