use async_trait::async_trait;
use axum::{
    extract::{Path, Query, State},
    response::sse::{Event, KeepAlive, Sse},
    Json,
};
use chrono::{DateTime, Utc};
use futures_util::stream::Stream;
use jsonwebtoken::{encode, Algorithm, EncodingKey, Header};
use serde::{Deserialize, Serialize};
use sqlx::PgPool;
use std::{
    convert::Infallible,
    path::Path as StdPath,
    sync::Arc,
    time::{Duration, Instant},
};
use tokio::sync::{broadcast, RwLock};
use tokio_stream::{
    wrappers::{errors::BroadcastStreamRecvError, BroadcastStream},
    StreamExt as _,
};
use uuid::Uuid;

use crate::{auth::AuthUser, config::Config, error::AppError, AppState};

const BROADCAST_CAPACITY: usize = 256;
const FCM_SCOPE: &str = "https://www.googleapis.com/auth/firebase.messaging";
const DEFAULT_TOKEN_URI: &str = "https://oauth2.googleapis.com/token";
const DEFAULT_FCM_BASE_URL: &str = "https://fcm.googleapis.com";
const TOKEN_REFRESH_MARGIN_SECS: u64 = 60;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RealtimeEventKind {
    OperationCreated,
    OperationUpdated,
    BalanceChanged,
    NotificationCreated,
}

impl RealtimeEventKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::OperationCreated => "operation_created",
            Self::OperationUpdated => "operation_updated",
            Self::BalanceChanged => "balance_changed",
            Self::NotificationCreated => "notification_created",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RealtimeEvent {
    pub event: RealtimeEventKind,
    pub operation_id: Option<Uuid>,
    pub recipient_id: Option<Uuid>,
}

impl RealtimeEvent {
    pub fn operation_created(operation_id: Uuid) -> Self {
        Self {
            event: RealtimeEventKind::OperationCreated,
            operation_id: Some(operation_id),
            recipient_id: None,
        }
    }

    pub fn operation_updated(operation_id: Uuid) -> Self {
        Self {
            event: RealtimeEventKind::OperationUpdated,
            operation_id: Some(operation_id),
            recipient_id: None,
        }
    }

    pub fn balance_changed(operation_id: Option<Uuid>) -> Self {
        Self {
            event: RealtimeEventKind::BalanceChanged,
            operation_id,
            recipient_id: None,
        }
    }

    pub fn notification_created(recipient_id: Uuid, operation_id: Option<Uuid>) -> Self {
        Self {
            event: RealtimeEventKind::NotificationCreated,
            operation_id,
            recipient_id: Some(recipient_id),
        }
    }
}

#[async_trait]
pub trait PushNotifier: Send + Sync {
    async fn send_silent_sync(&self, fcm_token: &str, notification_id: Uuid) -> Result<(), String>;
}

#[derive(Debug, Clone, Default)]
pub struct NoopPushNotifier;

#[async_trait]
impl PushNotifier for NoopPushNotifier {
    async fn send_silent_sync(
        &self,
        _fcm_token: &str,
        _notification_id: Uuid,
    ) -> Result<(), String> {
        Ok(())
    }
}

#[derive(Debug, Clone, Deserialize)]
pub struct ServiceAccountKey {
    pub client_email: String,
    pub private_key: String,
    #[serde(default = "default_token_uri")]
    pub token_uri: String,
    pub project_id: Option<String>,
}

fn default_token_uri() -> String {
    DEFAULT_TOKEN_URI.to_string()
}

#[derive(Debug, Clone)]
struct CachedAccessToken {
    access_token: String,
    expires_at: Instant,
}

#[derive(Debug, Serialize)]
struct GoogleJwtClaims<'a> {
    iss: &'a str,
    scope: &'a str,
    aud: &'a str,
    iat: i64,
    exp: i64,
}

#[derive(Debug, Deserialize)]
struct GoogleOAuthTokenResponse {
    access_token: String,
    expires_in: Option<u64>,
}

#[derive(Debug, Serialize)]
struct FcmMessageEnvelope<'a> {
    message: FcmMessage<'a>,
}

#[derive(Debug, Serialize)]
struct FcmMessage<'a> {
    token: &'a str,
    android: FcmAndroidConfig<'a>,
    data: FcmSilentData,
}

#[derive(Debug, Serialize)]
struct FcmAndroidConfig<'a> {
    priority: &'a str,
}

#[derive(Debug, Serialize)]
struct FcmSilentData {
    #[serde(rename = "type")]
    kind: &'static str,
    notification_id: String,
}

/// Firebase Cloud Messaging HTTP v1 notifier using strictly empty data-only silent sync pushes.
pub struct FcmSilentNotifier {
    project_id: String,
    client_email: String,
    encoding_key: EncodingKey,
    token_uri: String,
    fcm_base_url: String,
    http: reqwest::Client,
    token_cache: Arc<RwLock<Option<CachedAccessToken>>>,
}

impl FcmSilentNotifier {
    /// Load a Google service account JSON file and validate its RSA private key.
    pub fn from_file(path: &StdPath, project_id_override: Option<&str>) -> Result<Self, String> {
        let raw = std::fs::read_to_string(path).map_err(|e| {
            format!(
                "no se pudo leer service-account.json ({}): {e}",
                path.display()
            )
        })?;
        let sa: ServiceAccountKey = serde_json::from_str(&raw)
            .map_err(|e| format!("service-account.json inválido: {e}"))?;

        let project_id = project_id_override
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_owned)
            .or_else(|| {
                sa.project_id
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(str::to_owned)
            })
            .ok_or_else(|| {
                "fcm_project_id no configurado ni presente en service-account.json".to_string()
            })?;

        Self::from_service_account(sa, project_id)
    }

    /// Construct an `FcmSilentNotifier` directly from a parsed `ServiceAccountKey`.
    pub fn from_service_account(sa: ServiceAccountKey, project_id: String) -> Result<Self, String> {
        let client_email = sa.client_email.trim().to_owned();
        if client_email.is_empty() {
            return Err("client_email vacío en service-account.json".to_string());
        }

        let token_uri = if sa.token_uri.trim().is_empty() {
            DEFAULT_TOKEN_URI.to_string()
        } else {
            sa.token_uri.trim().to_owned()
        };

        let encoding_key = EncodingKey::from_rsa_pem(sa.private_key.as_bytes())
            .map_err(|e| format!("clave privada RSA inválida en service-account.json: {e}"))?;

        let http = reqwest::Client::builder()
            .timeout(Duration::from_secs(10))
            .build()
            .unwrap_or_else(|_| reqwest::Client::new());

        Ok(Self {
            project_id,
            client_email,
            encoding_key,
            token_uri,
            fcm_base_url: DEFAULT_FCM_BASE_URL.to_string(),
            http,
            token_cache: Arc::new(RwLock::new(None)),
        })
    }

    /// Override the FCM API base URL (useful for testing with a local mock server).
    pub fn with_fcm_base_url(mut self, fcm_base_url: impl Into<String>) -> Self {
        self.fcm_base_url = fcm_base_url.into().trim_end_matches('/').to_string();
        self
    }

    fn build_silent_payload(fcm_token: &str, notification_id: Uuid) -> FcmMessageEnvelope<'_> {
        FcmMessageEnvelope {
            message: FcmMessage {
                token: fcm_token,
                android: FcmAndroidConfig { priority: "high" },
                data: FcmSilentData {
                    kind: "sync",
                    notification_id: notification_id.to_string(),
                },
            },
        }
    }

    fn sign_assertion_jwt(&self, now_secs: i64) -> Result<String, String> {
        let claims = GoogleJwtClaims {
            iss: &self.client_email,
            scope: FCM_SCOPE,
            aud: &self.token_uri,
            iat: now_secs,
            exp: now_secs + 3600,
        };

        encode(&Header::new(Algorithm::RS256), &claims, &self.encoding_key)
            .map_err(|e| format!("error al firmar JWT RS256 para FCM: {e}"))
    }

    async fn get_access_token(&self) -> Result<String, String> {
        {
            let guard = self.token_cache.read().await;
            if let Some(cached) = guard.as_ref() {
                if is_token_fresh(cached) {
                    return Ok(cached.access_token.clone());
                }
            }
        }

        let mut guard = self.token_cache.write().await;
        if let Some(cached) = guard.as_ref() {
            if is_token_fresh(cached) {
                return Ok(cached.access_token.clone());
            }
        }

        let now = Utc::now().timestamp();
        let jwt = self.sign_assertion_jwt(now)?;

        let resp = self
            .http
            .post(&self.token_uri)
            .form(&[
                ("grant_type", "urn:ietf:params:oauth:grant-type:jwt-bearer"),
                ("assertion", jwt.as_str()),
            ])
            .send()
            .await
            .map_err(|e| format!("error HTTP solicitando token OAuth2 de Google: {e}"))?;

        if !resp.status().is_success() {
            let status = resp.status();
            let body = resp.text().await.unwrap_or_default();
            return Err(format!("Google OAuth2 respondió {status}: {body}"));
        }

        let token_resp: GoogleOAuthTokenResponse = resp
            .json()
            .await
            .map_err(|e| format!("respuesta OAuth2 de Google inválida: {e}"))?;

        let ttl_secs = token_resp.expires_in.unwrap_or(3600);
        *guard = Some(CachedAccessToken {
            access_token: token_resp.access_token.clone(),
            expires_at: Instant::now() + Duration::from_secs(ttl_secs),
        });

        Ok(token_resp.access_token)
    }

    async fn invalidate_access_token(&self) {
        let mut guard = self.token_cache.write().await;
        *guard = None;
    }

    async fn post_fcm_message(
        &self,
        access_token: &str,
        fcm_token: &str,
        notification_id: Uuid,
    ) -> Result<reqwest::Response, String> {
        let url = format!(
            "{}/v1/projects/{}/messages:send",
            self.fcm_base_url, self.project_id
        );
        let payload = Self::build_silent_payload(fcm_token, notification_id);

        self.http
            .post(url)
            .bearer_auth(access_token)
            .json(&payload)
            .send()
            .await
            .map_err(|e| format!("error HTTP enviando push FCM: {e}"))
    }
}

fn is_token_fresh(cached: &CachedAccessToken) -> bool {
    cached
        .expires_at
        .checked_duration_since(Instant::now())
        .map(|rem| rem > Duration::from_secs(TOKEN_REFRESH_MARGIN_SECS))
        .unwrap_or(false)
}

#[async_trait]
impl PushNotifier for FcmSilentNotifier {
    async fn send_silent_sync(&self, fcm_token: &str, notification_id: Uuid) -> Result<(), String> {
        let token = self.get_access_token().await?;
        let mut resp = self
            .post_fcm_message(&token, fcm_token, notification_id)
            .await?;

        if resp.status() == reqwest::StatusCode::UNAUTHORIZED {
            self.invalidate_access_token().await;
            let refreshed = self.get_access_token().await?;
            resp = self
                .post_fcm_message(&refreshed, fcm_token, notification_id)
                .await?;
        }

        if !resp.status().is_success() {
            let status = resp.status();
            let body = resp.text().await.unwrap_or_default();
            return Err(format!("FCM respondió {status}: {body}"));
        }

        Ok(())
    }
}

#[derive(Clone)]
pub struct NotificationService {
    tx: broadcast::Sender<RealtimeEvent>,
    push: Arc<dyn PushNotifier>,
}

impl NotificationService {
    pub fn new(push: Arc<dyn PushNotifier>) -> Self {
        let (tx, _) = broadcast::channel(BROADCAST_CAPACITY);
        Self { tx, push }
    }

    /// Build `NotificationService` from `Config`, falling back to `NoopPushNotifier`
    /// when FCM is not configured.
    pub fn from_config(config: &Config) -> Self {
        let push: Arc<dyn PushNotifier> = match &config.fcm_service_account_path {
            Some(path) => {
                match FcmSilentNotifier::from_file(path, config.fcm_project_id.as_deref()) {
                    Ok(notifier) => {
                        tracing::info!("FCM silent push notifier initialized");
                        Arc::new(notifier)
                    }
                    Err(err) => {
                        tracing::error!(error = %err, "failed to initialize FCM notifier; using NoopPushNotifier");
                        Arc::new(NoopPushNotifier)
                    }
                }
            }
            None => {
                tracing::info!("FCM_SERVICE_ACCOUNT_PATH not set; using NoopPushNotifier");
                Arc::new(NoopPushNotifier)
            }
        };

        Self::new(push)
    }

    pub fn subscribe(&self) -> broadcast::Receiver<RealtimeEvent> {
        self.tx.subscribe()
    }

    pub fn emit(&self, event: RealtimeEvent) {
        let _ = self.tx.send(event);
    }

    /// Persist notifications for all active users other than `actor_id`, broadcast SSE events,
    /// and dispatch silent FCM pushes in a background task without blocking the HTTP response.
    pub async fn notify_other_users(
        &self,
        pool: &PgPool,
        actor_id: Uuid,
        operation_id: Option<Uuid>,
        kind: &str,
        title: &str,
        body: &str,
    ) -> Result<(), AppError> {
        let inserted = sqlx::query_as::<_, InsertedNotificationRow>(
            "INSERT INTO notifications (recipient_id, operation_id, title, body, kind)
             SELECT u.id, $2, $3, $4, $5
             FROM users u
             WHERE u.is_active = TRUE AND u.id <> $1
             RETURNING id, recipient_id",
        )
        .bind(actor_id)
        .bind(operation_id)
        .bind(title)
        .bind(body)
        .bind(kind)
        .fetch_all(pool)
        .await?;

        if inserted.is_empty() {
            return Ok(());
        }

        for row in &inserted {
            self.emit(RealtimeEvent::notification_created(
                row.recipient_id,
                operation_id,
            ));
        }

        let pool = pool.clone();
        let push = Arc::clone(&self.push);
        tokio::spawn(async move {
            dispatch_silent_pushes(&pool, push.as_ref(), &inserted).await;
        });

        Ok(())
    }
}

#[derive(sqlx::FromRow)]
struct InsertedNotificationRow {
    id: Uuid,
    recipient_id: Uuid,
}

#[derive(sqlx::FromRow)]
struct UserDeviceTokenRow {
    user_id: Uuid,
    fcm_token: String,
}

async fn dispatch_silent_pushes(
    pool: &PgPool,
    push: &dyn PushNotifier,
    notifications: &[InsertedNotificationRow],
) {
    let recipient_ids: Vec<Uuid> = notifications.iter().map(|n| n.recipient_id).collect();
    let tokens = match sqlx::query_as::<_, UserDeviceTokenRow>(
        "SELECT user_id, fcm_token
         FROM device_tokens
         WHERE user_id = ANY($1)",
    )
    .bind(&recipient_ids)
    .fetch_all(pool)
    .await
    {
        Ok(rows) => rows,
        Err(err) => {
            tracing::warn!(error = %err, "failed to query device_tokens for silent push");
            return;
        }
    };

    for notif in notifications {
        for dev in tokens.iter().filter(|d| d.user_id == notif.recipient_id) {
            if let Err(err) = push.send_silent_sync(&dev.fcm_token, notif.id).await {
                tracing::warn!(
                    notification_id = %notif.id,
                    recipient_id = %notif.recipient_id,
                    error = %err,
                    "silent FCM delivery failed"
                );
            }
        }
    }
}

#[derive(Debug, Deserialize)]
pub struct RegisterDeviceTokenRequest {
    pub platform: String,
    pub fcm_token: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, sqlx::FromRow)]
pub struct DeviceTokenDto {
    pub id: Uuid,
    pub user_id: Uuid,
    pub platform: String,
    pub updated_at: DateTime<Utc>,
}

#[derive(Debug, Default, Deserialize)]
pub struct ListNotificationsQuery {
    pub unread_only: Option<bool>,
    pub limit: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize, sqlx::FromRow)]
pub struct NotificationDto {
    pub id: Uuid,
    pub recipient_id: Uuid,
    pub operation_id: Option<Uuid>,
    pub title: String,
    pub body: String,
    pub kind: String,
    pub read_at: Option<DateTime<Utc>>,
    pub created_at: DateTime<Utc>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct NotificationListResponse {
    pub items: Vec<NotificationDto>,
    pub unread_count: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MarkAllReadResponse {
    pub updated: u64,
}

/// `POST /api/devices/token`
pub async fn register_device_token(
    State(state): State<AppState>,
    user: AuthUser,
    Json(req): Json<RegisterDeviceTokenRequest>,
) -> Result<Json<DeviceTokenDto>, AppError> {
    let platform = req.platform.trim().to_ascii_lowercase();
    if platform != "android" && platform != "web" {
        return Err(AppError::Validation(
            "La plataforma debe ser 'android' o 'web'.".into(),
        ));
    }

    let fcm_token = req.fcm_token.trim();
    if fcm_token.is_empty() {
        return Err(AppError::Validation(
            "El campo 'fcm_token' es obligatorio.".into(),
        ));
    }

    let saved = sqlx::query_as::<_, DeviceTokenDto>(
        "INSERT INTO device_tokens (user_id, platform, fcm_token, updated_at)
         VALUES ($1, $2, $3, now())
         ON CONFLICT (fcm_token) DO UPDATE
         SET user_id = EXCLUDED.user_id,
             platform = EXCLUDED.platform,
             updated_at = now()
         RETURNING id, user_id, platform, updated_at",
    )
    .bind(user.id)
    .bind(&platform)
    .bind(fcm_token)
    .fetch_one(&state.pool)
    .await?;

    Ok(Json(saved))
}

/// `GET /api/notifications?unread_only=true&limit=50`
pub async fn list_notifications(
    State(state): State<AppState>,
    user: AuthUser,
    Query(query): Query<ListNotificationsQuery>,
) -> Result<Json<NotificationListResponse>, AppError> {
    let unread_only = query.unread_only.unwrap_or(false);
    let limit = query.limit.unwrap_or(50).clamp(1, 100);

    let items = sqlx::query_as::<_, NotificationDto>(
        "SELECT id, recipient_id, operation_id, title, body, kind, read_at, created_at
         FROM notifications
         WHERE recipient_id = $1
           AND ($2 = FALSE OR read_at IS NULL)
         ORDER BY created_at DESC
         LIMIT $3",
    )
    .bind(user.id)
    .bind(unread_only)
    .bind(limit)
    .fetch_all(&state.pool)
    .await?;

    let unread_count: i64 = sqlx::query_scalar(
        "SELECT COUNT(*)
         FROM notifications
         WHERE recipient_id = $1 AND read_at IS NULL",
    )
    .bind(user.id)
    .fetch_one(&state.pool)
    .await?;

    Ok(Json(NotificationListResponse {
        items,
        unread_count,
    }))
}

/// `POST /api/notifications/{id}/read`
pub async fn mark_notification_read(
    State(state): State<AppState>,
    user: AuthUser,
    Path(id): Path<Uuid>,
) -> Result<Json<NotificationDto>, AppError> {
    let updated = sqlx::query_as::<_, NotificationDto>(
        "UPDATE notifications
         SET read_at = COALESCE(read_at, now())
         WHERE id = $1 AND recipient_id = $2
         RETURNING id, recipient_id, operation_id, title, body, kind, read_at, created_at",
    )
    .bind(id)
    .bind(user.id)
    .fetch_optional(&state.pool)
    .await?
    .ok_or_else(|| AppError::NotFound("Notificación no encontrada.".into()))?;

    Ok(Json(updated))
}

/// `POST /api/notifications/read-all`
pub async fn mark_all_notifications_read(
    State(state): State<AppState>,
    user: AuthUser,
) -> Result<Json<MarkAllReadResponse>, AppError> {
    let result = sqlx::query(
        "UPDATE notifications
         SET read_at = now()
         WHERE recipient_id = $1 AND read_at IS NULL",
    )
    .bind(user.id)
    .execute(&state.pool)
    .await?;

    Ok(Json(MarkAllReadResponse {
        updated: result.rows_affected(),
    }))
}

/// `GET /api/events/stream` — Authenticated Server-Sent Events stream filtered for `user.id`.
pub async fn events_stream(
    State(state): State<AppState>,
    user: AuthUser,
) -> Sse<impl Stream<Item = Result<Event, Infallible>>> {
    let rx = state.notifications.subscribe();
    let user_id = user.id;

    let stream = BroadcastStream::new(rx).filter_map(move |msg| match msg {
        Ok(evt) => {
            let visible = match evt.recipient_id {
                None => true,
                Some(recipient_id) => recipient_id == user_id,
            };
            if !visible {
                return None;
            }
            let event_name = evt.event.as_str();
            match serde_json::to_string(&evt) {
                Ok(data) => Some(Ok(Event::default().event(event_name).data(data))),
                Err(err) => {
                    tracing::error!(error = %err, "failed to serialize realtime event");
                    None
                }
            }
        }
        Err(BroadcastStreamRecvError::Lagged(skipped)) => {
            tracing::warn!(user_id = %user_id, skipped, "SSE subscriber lagged");
            None
        }
    });

    Sse::new(stream).keep_alive(
        KeepAlive::new()
            .interval(Duration::from_secs(20))
            .text("keep-alive"),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn silent_fcm_payload_is_strictly_data_only() {
        let notif_id = Uuid::nil();
        let envelope = FcmSilentNotifier::build_silent_payload("fcm_tok_123", notif_id);
        let value = serde_json::to_value(&envelope).expect("serialize");

        assert_eq!(
            value,
            serde_json::json!({
                "message": {
                    "token": "fcm_tok_123",
                    "android": { "priority": "high" },
                    "data": {
                        "type": "sync",
                        "notification_id": "00000000-0000-0000-0000-000000000000"
                    }
                }
            })
        );
        assert!(value["message"].get("notification").is_none());
    }

    #[test]
    fn realtime_event_serializes_expected_shape() {
        let op_id = Uuid::new_v4();
        let rec_id = Uuid::new_v4();
        let evt = RealtimeEvent::notification_created(rec_id, Some(op_id));
        let json = serde_json::to_value(&evt).expect("serialize");

        assert_eq!(json["event"], "notification_created");
        assert_eq!(json["operation_id"], op_id.to_string());
        assert_eq!(json["recipient_id"], rec_id.to_string());
    }
}
