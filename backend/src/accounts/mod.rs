use axum::{
    extract::{Path, State},
    Json,
};
use rust_decimal::Decimal;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::{
    auth::{AuthUser, RequireAdmin},
    error::AppError,
    fx::{amount_to_usd, FxRateDto},
    round_2dp, AccountKind, AppState, CurrencyCode,
};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AccountBalanceDto {
    pub id: Uuid,
    pub code: String,
    pub name: String,
    pub currency: CurrencyCode,
    pub kind: AccountKind,
    pub completed_balance: Decimal,
    pub held_balance: Decimal,
    pub physical_balance: Decimal,
    pub floating_in: Decimal,
    pub floating_out: Decimal,
    pub available_balance: Decimal,
    pub projected_balance: Decimal,
    pub has_deficit: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TotalsUsdEquivDto {
    pub physical_usd: Decimal,
    pub available_usd: Decimal,
    pub projected_usd: Decimal,
    pub held_usd: Decimal,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AccountsBalancesResponse {
    pub fx_rate: FxRateDto,
    pub accounts: Vec<AccountBalanceDto>,
    pub totals_usd_equiv: TotalsUsdEquivDto,
}

#[derive(sqlx::FromRow)]
struct AccountBalanceRow {
    id: Uuid,
    code: String,
    name: String,
    currency: CurrencyCode,
    kind: AccountKind,
    completed_balance: Decimal,
    held_balance: Decimal,
    physical_balance: Decimal,
    floating_in: Decimal,
    floating_out: Decimal,
    available_balance: Decimal,
    projected_balance: Decimal,
}

#[derive(Debug, Clone, Serialize, Deserialize, sqlx::FromRow)]
pub struct DeliveryZoneDto {
    pub id: Uuid,
    pub province: String,
    pub municipality: String,
    pub default_fee_usd: Decimal,
    pub is_active: bool,
}

#[derive(Debug, Deserialize)]
pub struct UpdateDeliveryZoneRequest {
    pub default_fee_usd: Option<Decimal>,
    pub is_active: Option<bool>,
}

/// `GET /api/accounts/balances`
pub async fn get_balances(
    State(state): State<AppState>,
    _user: AuthUser,
) -> Result<Json<AccountsBalancesResponse>, AppError> {
    let fx_rate = state.fx.get_latest().await?;

    let rows = sqlx::query_as::<_, AccountBalanceRow>(
        "SELECT id, code, name, currency, kind,
                completed_balance, held_balance, physical_balance,
                floating_in, floating_out, available_balance, projected_balance
         FROM account_balances_v
         ORDER BY sort_order ASC",
    )
    .fetch_all(&state.pool)
    .await?;

    let mut physical_usd = Decimal::ZERO;
    let mut available_usd = Decimal::ZERO;
    let mut projected_usd = Decimal::ZERO;
    let mut held_usd = Decimal::ZERO;

    let mut accounts = Vec::with_capacity(rows.len());
    for row in rows {
        physical_usd += amount_to_usd(row.physical_balance, row.currency, fx_rate.cup_per_usd);
        available_usd += amount_to_usd(row.available_balance, row.currency, fx_rate.cup_per_usd);
        projected_usd += amount_to_usd(row.projected_balance, row.currency, fx_rate.cup_per_usd);
        held_usd += amount_to_usd(row.held_balance, row.currency, fx_rate.cup_per_usd);

        accounts.push(AccountBalanceDto {
            id: row.id,
            code: row.code,
            name: row.name,
            currency: row.currency,
            kind: row.kind,
            completed_balance: round_2dp(row.completed_balance),
            held_balance: round_2dp(row.held_balance),
            physical_balance: round_2dp(row.physical_balance),
            floating_in: round_2dp(row.floating_in),
            floating_out: round_2dp(row.floating_out),
            available_balance: round_2dp(row.available_balance),
            projected_balance: round_2dp(row.projected_balance),
            has_deficit: row.available_balance < Decimal::ZERO,
        });
    }

    Ok(Json(AccountsBalancesResponse {
        fx_rate,
        accounts,
        totals_usd_equiv: TotalsUsdEquivDto {
            physical_usd: round_2dp(physical_usd),
            available_usd: round_2dp(available_usd),
            projected_usd: round_2dp(projected_usd),
            held_usd: round_2dp(held_usd),
        },
    }))
}

/// `GET /api/delivery-zones`
pub async fn list_delivery_zones(
    State(state): State<AppState>,
    _user: AuthUser,
) -> Result<Json<Vec<DeliveryZoneDto>>, AppError> {
    let zones = sqlx::query_as::<_, DeliveryZoneDto>(
        "SELECT id, province, municipality, default_fee_usd, is_active
         FROM delivery_zones
         WHERE is_active = TRUE
         ORDER BY default_fee_usd ASC, municipality ASC",
    )
    .fetch_all(&state.pool)
    .await?;

    Ok(Json(zones))
}

/// `PATCH /api/delivery-zones/{id}` (admin only)
pub async fn update_delivery_zone(
    State(state): State<AppState>,
    _admin: RequireAdmin,
    Path(id): Path<Uuid>,
    Json(req): Json<UpdateDeliveryZoneRequest>,
) -> Result<Json<DeliveryZoneDto>, AppError> {
    if req.default_fee_usd.is_none() && req.is_active.is_none() {
        return Err(AppError::Validation(
            "Debe enviar al menos default_fee_usd o is_active.".into(),
        ));
    }

    let fee = match req.default_fee_usd {
        Some(v) if v < Decimal::ZERO => {
            return Err(AppError::Validation(
                "La tarifa de mensajería no puede ser negativa.".into(),
            ));
        }
        Some(v) => Some(round_2dp(v)),
        None => None,
    };

    let updated = sqlx::query_as::<_, DeliveryZoneDto>(
        "UPDATE delivery_zones
         SET default_fee_usd = COALESCE($2, default_fee_usd),
             is_active = COALESCE($3, is_active)
         WHERE id = $1
         RETURNING id, province, municipality, default_fee_usd, is_active",
    )
    .bind(id)
    .bind(fee)
    .bind(req.is_active)
    .fetch_optional(&state.pool)
    .await?
    .ok_or_else(|| AppError::NotFound("Zona de entrega no encontrada.".into()))?;

    Ok(Json(updated))
}
