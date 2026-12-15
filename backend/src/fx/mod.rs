use axum::{extract::State, Json};
use chrono::{DateTime, Utc};
use rust_decimal::Decimal;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use sqlx::PgPool;
use std::{
    str::FromStr,
    sync::Arc,
    time::{Duration, Instant},
};
use tokio::sync::RwLock;

use crate::{auth::AuthUser, error::AppError, round_2dp, AppState, CurrencyCode};

pub const DEFAULT_YADIO_URL: &str = "https://api.yadio.io/rate/CUP/USD";
const CACHE_TTL: Duration = Duration::from_secs(15 * 60);
const STALE_RETRY_COOLDOWN: Duration = Duration::from_secs(60);

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FxRateDto {
    pub cup_per_usd: Decimal,
    pub source: String,
    pub fetched_at: DateTime<Utc>,
    pub stale: bool,
}

#[derive(sqlx::FromRow)]
struct FxRateRow {
    cup_per_usd: Decimal,
    source: String,
    fetched_at: DateTime<Utc>,
}

#[derive(Debug, Clone)]
struct CachedRate {
    dto: FxRateDto,
    cached_at: Instant,
}

#[derive(Clone)]
pub struct FxService {
    pool: PgPool,
    http: reqwest::Client,
    yadio_url: String,
    cache: Arc<RwLock<Option<CachedRate>>>,
}

impl FxService {
    pub fn new(pool: PgPool) -> Self {
        Self::with_url(pool, DEFAULT_YADIO_URL)
    }

    pub fn with_url(pool: PgPool, yadio_url: impl Into<String>) -> Self {
        let http = reqwest::Client::builder()
            .timeout(Duration::from_secs(8))
            .build()
            .unwrap_or_else(|_| reqwest::Client::new());

        Self {
            pool,
            http,
            yadio_url: yadio_url.into(),
            cache: Arc::new(RwLock::new(None)),
        }
    }

    /// Return the current CUP/USD rate from the 15-minute in-memory cache,
    /// fetching from Yadio on miss/expiry and falling back to PostgreSQL if Yadio fails.
    pub async fn get_latest(&self) -> Result<FxRateDto, AppError> {
        {
            let guard = self.cache.read().await;
            if let Some(cached) = guard.as_ref() {
                if is_cache_usable(cached) {
                    return Ok(cached.dto.clone());
                }
            }
        }

        let mut guard = self.cache.write().await;
        if let Some(cached) = guard.as_ref() {
            if is_cache_usable(cached) {
                return Ok(cached.dto.clone());
            }
        }

        let dto = self.fetch_or_fallback().await?;
        *guard = Some(CachedRate {
            dto: dto.clone(),
            cached_at: Instant::now(),
        });
        Ok(dto)
    }

    /// Bypass cache and request a fresh rate from Yadio (with DB fallback if Yadio is unreachable).
    pub async fn force_refresh(&self) -> Result<FxRateDto, AppError> {
        let dto = self.fetch_or_fallback().await?;
        let mut guard = self.cache.write().await;
        *guard = Some(CachedRate {
            dto: dto.clone(),
            cached_at: Instant::now(),
        });
        Ok(dto)
    }

    async fn fetch_or_fallback(&self) -> Result<FxRateDto, AppError> {
        match self.fetch_yadio_and_store().await {
            Ok(dto) => Ok(dto),
            Err(err) => {
                tracing::warn!(error = %err, "failed to fetch FX rate from Yadio; using DB fallback");
                self.latest_from_db_as_stale().await
            }
        }
    }

    async fn fetch_yadio_and_store(&self) -> Result<FxRateDto, AppError> {
        let resp = self
            .http
            .get(&self.yadio_url)
            .send()
            .await
            .map_err(|e| AppError::BadGateway(format!("Error consultando Yadio: {e}")))?;

        if !resp.status().is_success() {
            return Err(AppError::BadGateway(format!(
                "Yadio respondió con estado HTTP {}",
                resp.status()
            )));
        }

        let payload: Value = resp
            .json()
            .await
            .map_err(|e| AppError::BadGateway(format!("Respuesta JSON inválida de Yadio: {e}")))?;

        let cup_per_usd = parse_yadio_rate(&payload)?;

        let row = sqlx::query_as::<_, FxRateRow>(
            "INSERT INTO fx_rates (source, cup_per_usd, fetched_at)
             VALUES ('yadio', $1, now())
             RETURNING cup_per_usd, source, fetched_at",
        )
        .bind(cup_per_usd)
        .fetch_one(&self.pool)
        .await?;

        Ok(FxRateDto {
            cup_per_usd: round_2dp(row.cup_per_usd),
            source: row.source,
            fetched_at: row.fetched_at,
            stale: false,
        })
    }

    async fn latest_from_db_as_stale(&self) -> Result<FxRateDto, AppError> {
        let row = sqlx::query_as::<_, FxRateRow>(
            "SELECT cup_per_usd, source, fetched_at
             FROM fx_rates
             ORDER BY fetched_at DESC, id DESC
             LIMIT 1",
        )
        .fetch_optional(&self.pool)
        .await?
        .ok_or_else(|| {
            AppError::BadGateway(
                "No se pudo consultar Yadio y no existe una tasa previa en base de datos.".into(),
            )
        })?;

        Ok(FxRateDto {
            cup_per_usd: round_2dp(row.cup_per_usd),
            source: row.source,
            fetched_at: row.fetched_at,
            stale: true,
        })
    }
}

fn is_cache_usable(cached: &CachedRate) -> bool {
    let elapsed = cached.cached_at.elapsed();
    if cached.dto.stale {
        elapsed < STALE_RETRY_COOLDOWN
    } else {
        elapsed < CACHE_TTL
    }
}

/// Extract `rate` from Yadio JSON, validate `> 0`, and round up to whole CUP (`ceil`).
pub fn parse_yadio_rate(payload: &Value) -> Result<Decimal, AppError> {
    let raw_rate = payload
        .get("rate")
        .ok_or_else(|| AppError::BadGateway("Respuesta de Yadio sin campo 'rate'.".into()))?;

    let rate_str = match raw_rate {
        Value::Number(num) => num.to_string(),
        Value::String(s) => s.trim().to_string(),
        _ => {
            return Err(AppError::BadGateway(
                "Campo 'rate' de Yadio tiene formato inesperado.".into(),
            ));
        }
    };

    let parsed = Decimal::from_str(&rate_str)
        .map_err(|_| AppError::BadGateway("No se pudo parsear 'rate' de Yadio.".into()))?;

    if parsed <= Decimal::ZERO {
        return Err(AppError::BadGateway(
            "Yadio devolvió una tasa menor o igual a cero.".into(),
        ));
    }

    Ok(round_2dp(parsed.ceil()))
}

/// Pure calculation of FX profit/loss in USD for a swap between two accounts,
/// valued against `ref_rate` (CUP per 1 USD).
///
/// Positive means gain (value received in USD > value delivered in USD).
/// Negative means loss (e.g. street spread or transfer fee).
pub fn compute_fx_pnl_usd(
    from_amount: Decimal,
    from_currency: CurrencyCode,
    to_amount: Decimal,
    to_currency: CurrencyCode,
    ref_rate: Decimal,
) -> Result<Decimal, AppError> {
    if from_amount <= Decimal::ZERO || to_amount <= Decimal::ZERO {
        return Err(AppError::Validation(
            "Los montos del swap deben ser mayores a cero.".into(),
        ));
    }
    if ref_rate <= Decimal::ZERO {
        return Err(AppError::Validation(
            "La tasa de referencia debe ser mayor a cero.".into(),
        ));
    }

    let from_usd = amount_to_usd(from_amount, from_currency, ref_rate);
    let to_usd = amount_to_usd(to_amount, to_currency, ref_rate);

    Ok(round_2dp(to_usd - from_usd))
}

pub(crate) fn amount_to_usd(
    amount: Decimal,
    currency: CurrencyCode,
    cup_per_usd: Decimal,
) -> Decimal {
    match currency {
        CurrencyCode::Usd => amount,
        CurrencyCode::Cup => amount / cup_per_usd,
    }
}

/// `GET /api/fx/latest`
pub async fn get_latest(
    State(state): State<AppState>,
    _user: AuthUser,
) -> Result<Json<FxRateDto>, AppError> {
    let dto = state.fx.get_latest().await?;
    Ok(Json(dto))
}

/// `POST /api/fx/refresh`
pub async fn refresh(
    State(state): State<AppState>,
    _user: AuthUser,
) -> Result<Json<FxRateDto>, AppError> {
    let dto = state.fx.force_refresh().await?;
    Ok(Json(dto))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn dec(s: &str) -> Decimal {
        Decimal::from_str(s).unwrap()
    }

    #[test]
    fn parse_yadio_rate_applies_ceil_without_cup_cents() {
        let rate = parse_yadio_rate(&json!({ "rate": 489.12 })).expect("valid");
        assert_eq!(rate, dec("490.00"));
        assert_eq!(rate.to_string(), "490.00");

        let exact = parse_yadio_rate(&json!({ "rate": 490 })).expect("valid");
        assert_eq!(exact, dec("490.00"));

        let as_str = parse_yadio_rate(&json!({ "rate": "489.01" })).expect("valid");
        assert_eq!(as_str, dec("490.00"));
    }

    #[test]
    fn parse_yadio_rate_rejects_invalid_payloads() {
        assert!(parse_yadio_rate(&json!({})).is_err());
        assert!(parse_yadio_rate(&json!({ "rate": 0 })).is_err());
        assert!(parse_yadio_rate(&json!({ "rate": -10 })).is_err());
        assert!(parse_yadio_rate(&json!({ "rate": "abc" })).is_err());
    }

    #[test]
    fn fx_pnl_usd_to_cup_gain_and_loss() {
        // Sold 200 USD for 100,000 CUP (500 CUP/USD) when ref is 490 -> +4.08 USD
        let gain = compute_fx_pnl_usd(
            dec("200.00"),
            CurrencyCode::Usd,
            dec("100000.00"),
            CurrencyCode::Cup,
            dec("490.00"),
        )
        .unwrap();
        assert_eq!(gain, dec("4.08"));

        // Sold 200 USD for 96,000 CUP (480 CUP/USD) when ref is 490 -> -4.08 USD
        let loss = compute_fx_pnl_usd(
            dec("200.00"),
            CurrencyCode::Usd,
            dec("96000.00"),
            CurrencyCode::Cup,
            dec("490.00"),
        )
        .unwrap();
        assert_eq!(loss, dec("-4.08"));

        // Exact reference rate -> 0.00
        let neutral = compute_fx_pnl_usd(
            dec("200.00"),
            CurrencyCode::Usd,
            dec("98000.00"),
            CurrencyCode::Cup,
            dec("490.00"),
        )
        .unwrap();
        assert_eq!(neutral, dec("0.00"));
    }

    #[test]
    fn fx_pnl_cup_to_usd_gain_and_loss() {
        // Paid 96,000 CUP for 200 USD when ref is 490 -> +4.08 USD
        let gain = compute_fx_pnl_usd(
            dec("96000.00"),
            CurrencyCode::Cup,
            dec("200.00"),
            CurrencyCode::Usd,
            dec("490.00"),
        )
        .unwrap();
        assert_eq!(gain, dec("4.08"));

        // Paid 100,000 CUP for 200 USD when ref is 490 -> -4.08 USD
        let loss = compute_fx_pnl_usd(
            dec("100000.00"),
            CurrencyCode::Cup,
            dec("200.00"),
            CurrencyCode::Usd,
            dec("490.00"),
        )
        .unwrap();
        assert_eq!(loss, dec("-4.08"));
    }

    #[test]
    fn fx_pnl_same_currency_swaps() {
        // USD cash -> USD Clasica with 2% fee
        let fee_loss = compute_fx_pnl_usd(
            dec("200.00"),
            CurrencyCode::Usd,
            dec("196.00"),
            CurrencyCode::Usd,
            dec("490.00"),
        )
        .unwrap();
        assert_eq!(fee_loss, dec("-4.00"));

        // 1:1 USD -> USD
        let even = compute_fx_pnl_usd(
            dec("200.00"),
            CurrencyCode::Usd,
            dec("200.00"),
            CurrencyCode::Usd,
            dec("490.00"),
        )
        .unwrap();
        assert_eq!(even, dec("0.00"));

        // CUP -> CUP with fee
        let cup_fee = compute_fx_pnl_usd(
            dec("50000.00"),
            CurrencyCode::Cup,
            dec("49000.00"),
            CurrencyCode::Cup,
            dec("490.00"),
        )
        .unwrap();
        assert_eq!(cup_fee, dec("-2.04"));
    }

    #[test]
    fn fx_pnl_rejects_non_positive_inputs() {
        assert!(compute_fx_pnl_usd(
            dec("0.00"),
            CurrencyCode::Usd,
            dec("100.00"),
            CurrencyCode::Cup,
            dec("490.00")
        )
        .is_err());
        assert!(compute_fx_pnl_usd(
            dec("100.00"),
            CurrencyCode::Usd,
            dec("49000.00"),
            CurrencyCode::Cup,
            dec("0.00")
        )
        .is_err());
    }
}
