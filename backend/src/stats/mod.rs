use axum::{
    extract::{Query, State},
    Json,
};
use chrono::{DateTime, Datelike, Duration, NaiveDate, TimeZone, Utc};
use rust_decimal::Decimal;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashSet};
use uuid::Uuid;

use crate::{
    auth::AuthUser,
    error::AppError,
    fx::amount_to_usd,
    operations::models::{BusinessUnit, LegKind, OpType},
    round_2dp, AppState, CurrencyCode,
};

const DEFAULT_RANGE_DAYS: i64 = 30;

#[derive(Debug, Clone, Default, Deserialize)]
pub struct StatsRangeQuery {
    pub from: Option<DateTime<Utc>>,
    pub to: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, Default, Deserialize)]
pub struct TimeseriesQuery {
    pub from: Option<DateTime<Utc>>,
    pub to: Option<DateTime<Utc>>,
    pub bucket: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum TimeBucket {
    Day,
    Week,
    Month,
}

impl TimeBucket {
    pub fn parse_opt(raw: Option<&str>) -> Result<Self, AppError> {
        match raw.map(str::trim).filter(|s| !s.is_empty()) {
            None | Some("day") => Ok(Self::Day),
            Some("week") => Ok(Self::Week),
            Some("month") => Ok(Self::Month),
            Some(other) => Err(AppError::Validation(format!(
                "El parámetro 'bucket' debe ser 'day', 'week' o 'month' (recibido: '{other}')."
            ))),
        }
    }

    fn truncate_utc(self, ts: DateTime<Utc>) -> DateTime<Utc> {
        let date = ts.date_naive();
        let start_date = match self {
            Self::Day => date,
            Self::Week => {
                let offset = i64::from(date.weekday().num_days_from_monday());
                date - Duration::days(offset)
            }
            Self::Month => NaiveDate::from_ymd_opt(date.year(), date.month(), 1).unwrap_or(date),
        };
        let naive_dt = start_date
            .and_hms_opt(0, 0, 0)
            .expect("midnight is always valid");
        Utc.from_utc_datetime(&naive_dt)
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BitrideOperatingStats {
    pub rentals_mn_cup: Decimal,
    pub rentals_mn_usd_equiv: Decimal,
    pub rentals_foreign_usd: Decimal,
    pub damage_charges_usd: Decimal,
    pub partner_commission_cup: Decimal,
    pub partner_commission_usd_equiv: Decimal,
    pub maintenance_usd_equiv: Decimal,
    pub generic_income_usd_equiv: Decimal,
    pub generic_expense_usd_equiv: Decimal,
    pub net_operating_usd: Decimal,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BitrideCapitalStats {
    pub moto_purchases_usd_equiv: Decimal,
    pub moto_sales_usd_equiv: Decimal,
    pub investments_usd_equiv: Decimal,
    pub net_capital_usd: Decimal,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ForteEnviosStats {
    pub delivered_usd: Decimal,
    pub delivered_cup: Decimal,
    pub delivered_total_usd_equiv: Decimal,
    pub delivery_fees_usd_equiv: Decimal,
    pub external_commission_usd: Decimal,
    pub remittances_count: i64,
    pub missing_proof_count: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TreasuryStats {
    pub funding_usd_equiv: Decimal,
    pub swaps_count: i64,
    pub swaps_volume_usd_equiv: Decimal,
    pub fx_pnl_usd: Decimal,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PartnerEarningsStats {
    pub bitride_commission_usd_equiv: Decimal,
    pub forte_delivery_fees_usd_equiv: Decimal,
    pub total_usd_equiv: Decimal,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct StatsSummaryResponse {
    pub from: DateTime<Utc>,
    pub to: DateTime<Utc>,
    pub reference_fx_rate: Decimal,
    pub bitride_operating: BitrideOperatingStats,
    pub bitride_capital: BitrideCapitalStats,
    pub forte_envios: ForteEnviosStats,
    pub treasury: TreasuryStats,
    pub partner_earnings: PartnerEarningsStats,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TimeseriesPoint {
    pub period_start: DateTime<Utc>,
    pub bitride_income_usd: Decimal,
    pub bitride_expense_usd: Decimal,
    pub forte_volume_usd: Decimal,
    pub funding_usd: Decimal,
    pub fx_pnl_usd: Decimal,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct StatsTimeseriesResponse {
    pub from: DateTime<Utc>,
    pub to: DateTime<Utc>,
    pub bucket: TimeBucket,
    pub points: Vec<TimeseriesPoint>,
}

#[derive(sqlx::FromRow)]
struct CompletedOpLegRow {
    operation_id: Uuid,
    effective_op_type: OpType,
    business_unit: BusinessUnit,
    effective_at: DateTime<Utc>,
    reference_fx_rate: Option<Decimal>,
    fx_pnl_usd: Option<Decimal>,
    external_commission_usd: Option<Decimal>,
    reversed_external_commission_usd: Option<Decimal>,
    reverses_operation_id: Option<Uuid>,
    is_reversed: bool,
    attachments_count: i64,
    leg_kind: LegKind,
    amount: Decimal,
    currency: CurrencyCode,
}

/// Resolve `[from, to]` defaulting to the last 30 days when omitted.
pub fn resolve_date_range(
    from: Option<DateTime<Utc>>,
    to: Option<DateTime<Utc>>,
) -> Result<(DateTime<Utc>, DateTime<Utc>), AppError> {
    let to_dt = to.unwrap_or_else(Utc::now);
    let from_dt = from.unwrap_or_else(|| to_dt - Duration::days(DEFAULT_RANGE_DAYS));
    if from_dt > to_dt {
        return Err(AppError::Validation(
            "La fecha inicial ('from') no puede ser posterior a la fecha final ('to').".into(),
        ));
    }
    Ok((from_dt, to_dt))
}

async fn fetch_completed_op_legs(
    state: &AppState,
    from: DateTime<Utc>,
    to: DateTime<Utc>,
) -> Result<Vec<CompletedOpLegRow>, AppError> {
    let rows = sqlx::query_as::<_, CompletedOpLegRow>(
        "SELECT
            o.id AS operation_id,
            COALESCE(orig.op_type, o.op_type) AS effective_op_type,
            o.business_unit,
            o.effective_at,
            o.reference_fx_rate,
            o.fx_pnl_usd,
            o.external_commission_usd,
            orig.external_commission_usd AS reversed_external_commission_usd,
            o.reverses_operation_id,
            EXISTS (
                SELECT 1
                FROM operations rev
                WHERE rev.reverses_operation_id = o.id
                  AND rev.status = 'completed'
            ) AS is_reversed,
            (
                SELECT COUNT(*)
                FROM attachments att
                WHERE att.operation_id = o.id
            ) AS attachments_count,
            l.leg_kind,
            l.amount,
            l.currency
         FROM operations o
         LEFT JOIN operations orig ON orig.id = o.reverses_operation_id
         JOIN operation_legs l ON l.operation_id = o.id
         WHERE o.status = 'completed'
           AND o.effective_at >= $1
           AND o.effective_at <= $2
         ORDER BY o.effective_at ASC, o.folio ASC",
    )
    .bind(from)
    .bind(to)
    .fetch_all(&state.pool)
    .await?;

    Ok(rows)
}

/// Compute period summary statistics across Bitride, Forte Envíos, Treasury, and Partner earnings.
/// Reusable from export handlers (`exports/mod.rs`).
pub async fn compute_summary(
    state: &AppState,
    from: DateTime<Utc>,
    to: DateTime<Utc>,
) -> Result<StatsSummaryResponse, AppError> {
    if from > to {
        return Err(AppError::Validation(
            "La fecha inicial ('from') no puede ser posterior a la fecha final ('to').".into(),
        ));
    }

    let latest_fx = state.fx.get_latest().await?;
    let fallback_rate = latest_fx.cup_per_usd;
    let rows = fetch_completed_op_legs(state, from, to).await?;

    Ok(aggregate_summary(from, to, fallback_rate, &rows))
}

fn aggregate_summary(
    from: DateTime<Utc>,
    to: DateTime<Utc>,
    fallback_rate: Decimal,
    rows: &[CompletedOpLegRow],
) -> StatsSummaryResponse {
    let mut rentals_mn_cup = Decimal::ZERO;
    let mut rentals_mn_usd_equiv = Decimal::ZERO;
    let mut rentals_foreign_usd = Decimal::ZERO;
    let mut damage_charges_usd = Decimal::ZERO;
    let mut partner_commission_cup = Decimal::ZERO;
    let mut partner_commission_usd_equiv = Decimal::ZERO;
    let mut maintenance_usd_equiv = Decimal::ZERO;
    let mut generic_income_usd_equiv = Decimal::ZERO;
    let mut generic_expense_usd_equiv = Decimal::ZERO;

    let mut moto_purchases_usd_equiv = Decimal::ZERO;
    let mut moto_sales_usd_equiv = Decimal::ZERO;
    let mut investments_usd_equiv = Decimal::ZERO;

    let mut delivered_usd = Decimal::ZERO;
    let mut delivered_cup = Decimal::ZERO;
    let mut delivered_total_usd_equiv = Decimal::ZERO;
    let mut delivery_fees_usd_equiv = Decimal::ZERO;
    let mut external_commission_usd = Decimal::ZERO;
    let mut remittances_count: i64 = 0;
    let mut missing_proof_count: i64 = 0;

    let mut funding_usd_equiv = Decimal::ZERO;
    let mut swaps_count: i64 = 0;
    let mut swaps_volume_usd_equiv = Decimal::ZERO;
    let mut fx_pnl_usd = Decimal::ZERO;

    let mut seen_ops = HashSet::new();

    for row in rows {
        let is_reversal = row.reverses_operation_id.is_some();
        let first_seen = seen_ops.insert(row.operation_id);

        if first_seen {
            match row.effective_op_type {
                OpType::Remittance => {
                    remittances_count += if is_reversal { -1 } else { 1 };
                    if is_reversal {
                        if let Some(ext) = row.reversed_external_commission_usd {
                            external_commission_usd -= ext;
                        }
                    } else {
                        if let Some(ext) = row.external_commission_usd {
                            external_commission_usd += ext;
                        }
                        if !row.is_reversed && row.attachments_count == 0 {
                            missing_proof_count += 1;
                        }
                    }
                }
                OpType::Swap => {
                    swaps_count += if is_reversal { -1 } else { 1 };
                    if let Some(pnl) = row.fx_pnl_usd {
                        fx_pnl_usd += pnl;
                    }
                }
                _ => {}
            }
        }

        let rate = row.reference_fx_rate.unwrap_or(fallback_rate);
        let usd = amount_to_usd(row.amount, row.currency, rate);

        match row.effective_op_type {
            OpType::MotoRentalMn => {
                if row.currency == CurrencyCode::Cup {
                    rentals_mn_cup += row.amount;
                }
                rentals_mn_usd_equiv += usd;
            }
            OpType::MotoRentalForeign => {
                rentals_foreign_usd += usd;
            }
            OpType::DamageCharge => {
                damage_charges_usd += usd;
            }
            OpType::PartnerCommission => {
                if row.currency == CurrencyCode::Cup {
                    partner_commission_cup += -row.amount;
                }
                partner_commission_usd_equiv += -usd;
            }
            OpType::Maintenance => {
                maintenance_usd_equiv += -usd;
            }
            OpType::MotoPurchase => {
                moto_purchases_usd_equiv += -usd;
            }
            OpType::MotoSale => {
                moto_sales_usd_equiv += usd;
            }
            OpType::Investment => {
                investments_usd_equiv += -usd;
            }
            OpType::Remittance => {
                match row.currency {
                    CurrencyCode::Usd => delivered_usd += -row.amount,
                    CurrencyCode::Cup => delivered_cup += -row.amount,
                }
                delivered_total_usd_equiv += -usd;
            }
            OpType::PartnerDeliveryFee => {
                delivery_fees_usd_equiv += -usd;
            }
            OpType::Funding => {
                funding_usd_equiv += usd;
            }
            OpType::Swap => {
                // Count swap volume from the outgoing leg (and subtract if reversed).
                if !is_reversal && row.leg_kind == LegKind::SwapOut {
                    swaps_volume_usd_equiv += -usd;
                } else if is_reversal && row.amount > Decimal::ZERO {
                    swaps_volume_usd_equiv -= usd;
                }
            }
            OpType::GenericIncome if row.business_unit == BusinessUnit::Bitride => {
                generic_income_usd_equiv += usd;
            }
            OpType::GenericExpense if row.business_unit == BusinessUnit::Bitride => {
                generic_expense_usd_equiv += -usd;
            }
            OpType::SecurityDeposit
            | OpType::DepositRefund
            | OpType::GenericIncome
            | OpType::GenericExpense
            | OpType::Adjustment => {}
        }
    }

    let net_operating_usd = rentals_mn_usd_equiv
        + rentals_foreign_usd
        + damage_charges_usd
        + generic_income_usd_equiv
        - partner_commission_usd_equiv
        - maintenance_usd_equiv
        - generic_expense_usd_equiv;

    let net_capital_usd =
        moto_sales_usd_equiv - moto_purchases_usd_equiv - investments_usd_equiv;

    let partner_total_usd = partner_commission_usd_equiv + delivery_fees_usd_equiv;

    StatsSummaryResponse {
        from,
        to,
        reference_fx_rate: round_2dp(fallback_rate),
        bitride_operating: BitrideOperatingStats {
            rentals_mn_cup: round_2dp(rentals_mn_cup),
            rentals_mn_usd_equiv: round_2dp(rentals_mn_usd_equiv),
            rentals_foreign_usd: round_2dp(rentals_foreign_usd),
            damage_charges_usd: round_2dp(damage_charges_usd),
            partner_commission_cup: round_2dp(partner_commission_cup),
            partner_commission_usd_equiv: round_2dp(partner_commission_usd_equiv),
            maintenance_usd_equiv: round_2dp(maintenance_usd_equiv),
            generic_income_usd_equiv: round_2dp(generic_income_usd_equiv),
            generic_expense_usd_equiv: round_2dp(generic_expense_usd_equiv),
            net_operating_usd: round_2dp(net_operating_usd),
        },
        bitride_capital: BitrideCapitalStats {
            moto_purchases_usd_equiv: round_2dp(moto_purchases_usd_equiv),
            moto_sales_usd_equiv: round_2dp(moto_sales_usd_equiv),
            investments_usd_equiv: round_2dp(investments_usd_equiv),
            net_capital_usd: round_2dp(net_capital_usd),
        },
        forte_envios: ForteEnviosStats {
            delivered_usd: round_2dp(delivered_usd),
            delivered_cup: round_2dp(delivered_cup),
            delivered_total_usd_equiv: round_2dp(delivered_total_usd_equiv),
            delivery_fees_usd_equiv: round_2dp(delivery_fees_usd_equiv),
            external_commission_usd: round_2dp(external_commission_usd),
            remittances_count,
            missing_proof_count,
        },
        treasury: TreasuryStats {
            funding_usd_equiv: round_2dp(funding_usd_equiv),
            swaps_count,
            swaps_volume_usd_equiv: round_2dp(swaps_volume_usd_equiv),
            fx_pnl_usd: round_2dp(fx_pnl_usd),
        },
        partner_earnings: PartnerEarningsStats {
            bitride_commission_usd_equiv: round_2dp(partner_commission_usd_equiv),
            forte_delivery_fees_usd_equiv: round_2dp(delivery_fees_usd_equiv),
            total_usd_equiv: round_2dp(partner_total_usd),
        },
    }
}

#[derive(Default)]
struct BucketAcc {
    bitride_income_usd: Decimal,
    bitride_expense_usd: Decimal,
    forte_volume_usd: Decimal,
    funding_usd: Decimal,
    fx_pnl_usd: Decimal,
}

fn aggregate_timeseries(
    bucket: TimeBucket,
    fallback_rate: Decimal,
    rows: &[CompletedOpLegRow],
) -> Vec<TimeseriesPoint> {
    let mut buckets: BTreeMap<DateTime<Utc>, BucketAcc> = BTreeMap::new();
    let mut seen_ops = HashSet::new();

    for row in rows {
        let period_start = bucket.truncate_utc(row.effective_at);
        let entry = buckets.entry(period_start).or_default();
        let first_seen = seen_ops.insert(row.operation_id);

        if first_seen && row.effective_op_type == OpType::Swap {
            if let Some(pnl) = row.fx_pnl_usd {
                entry.fx_pnl_usd += pnl;
            }
        }

        let rate = row.reference_fx_rate.unwrap_or(fallback_rate);
        let usd = amount_to_usd(row.amount, row.currency, rate);

        match row.effective_op_type {
            OpType::MotoRentalMn
            | OpType::MotoRentalForeign
            | OpType::DamageCharge
            | OpType::MotoSale => {
                entry.bitride_income_usd += usd;
            }
            OpType::GenericIncome if row.business_unit == BusinessUnit::Bitride => {
                entry.bitride_income_usd += usd;
            }
            OpType::PartnerCommission
            | OpType::Maintenance
            | OpType::Investment
            | OpType::MotoPurchase => {
                entry.bitride_expense_usd += -usd;
            }
            OpType::GenericExpense if row.business_unit == BusinessUnit::Bitride => {
                entry.bitride_expense_usd += -usd;
            }
            OpType::Remittance => {
                entry.forte_volume_usd += -usd;
            }
            OpType::Funding => {
                entry.funding_usd += usd;
            }
            _ => {}
        }
    }

    buckets
        .into_iter()
        .map(|(period_start, acc)| TimeseriesPoint {
            period_start,
            bitride_income_usd: round_2dp(acc.bitride_income_usd),
            bitride_expense_usd: round_2dp(acc.bitride_expense_usd),
            forte_volume_usd: round_2dp(acc.forte_volume_usd),
            funding_usd: round_2dp(acc.funding_usd),
            fx_pnl_usd: round_2dp(acc.fx_pnl_usd),
        })
        .collect()
}

/// `GET /api/stats/summary?from=ISO&to=ISO`
pub async fn get_summary(
    State(state): State<AppState>,
    _user: AuthUser,
    Query(query): Query<StatsRangeQuery>,
) -> Result<Json<StatsSummaryResponse>, AppError> {
    let (from, to) = resolve_date_range(query.from, query.to)?;
    let summary = compute_summary(&state, from, to).await?;
    Ok(Json(summary))
}

/// `GET /api/stats/timeseries?from=ISO&to=ISO&bucket=day|week|month`
pub async fn get_timeseries(
    State(state): State<AppState>,
    _user: AuthUser,
    Query(query): Query<TimeseriesQuery>,
) -> Result<Json<StatsTimeseriesResponse>, AppError> {
    let (from, to) = resolve_date_range(query.from, query.to)?;
    let bucket = TimeBucket::parse_opt(query.bucket.as_deref())?;

    let latest_fx = state.fx.get_latest().await?;
    let rows = fetch_completed_op_legs(&state, from, to).await?;
    let points = aggregate_timeseries(bucket, latest_fx.cup_per_usd, &rows);

    Ok(Json(StatsTimeseriesResponse {
        from,
        to,
        bucket,
        points,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::str::FromStr;

    fn dec(s: &str) -> Decimal {
        Decimal::from_str(s).unwrap()
    }

    fn make_row(
        op_id: Uuid,
        effective_op_type: OpType,
        business_unit: BusinessUnit,
        effective_at: DateTime<Utc>,
        leg_kind: LegKind,
        amount: &str,
        currency: CurrencyCode,
    ) -> CompletedOpLegRow {
        CompletedOpLegRow {
            operation_id: op_id,
            effective_op_type,
            business_unit,
            effective_at,
            reference_fx_rate: Some(dec("500.00")),
            fx_pnl_usd: None,
            external_commission_usd: None,
            reversed_external_commission_usd: None,
            reverses_operation_id: None,
            is_reversed: false,
            attachments_count: 0,
            leg_kind,
            amount: dec(amount),
            currency,
        }
    }

    #[test]
    fn summary_includes_damage_charge_and_nets_operating_and_capital() {
        let now = Utc.with_ymd_and_hms(2026, 12, 14, 12, 0, 0).unwrap();
        let from = now - Duration::days(30);
        let swap_id = Uuid::new_v4();
        let mut swap_out = make_row(
            swap_id,
            OpType::Swap,
            BusinessUnit::Treasury,
            now,
            LegKind::SwapOut,
            "-200.00",
            CurrencyCode::Usd,
        );
        swap_out.fx_pnl_usd = Some(dec("4.08"));
        let swap_in_row = CompletedOpLegRow {
            operation_id: swap_id,
            effective_op_type: OpType::Swap,
            business_unit: BusinessUnit::Treasury,
            effective_at: now,
            reference_fx_rate: Some(dec("500.00")),
            fx_pnl_usd: Some(dec("4.08")),
            external_commission_usd: None,
            reversed_external_commission_usd: None,
            reverses_operation_id: None,
            is_reversed: false,
            attachments_count: 0,
            leg_kind: LegKind::SwapIn,
            amount: dec("100000.00"),
            currency: CurrencyCode::Cup,
        };

        let mut rem = make_row(
            Uuid::new_v4(),
            OpType::Remittance,
            BusinessUnit::ForteEnvios,
            now,
            LegKind::Principal,
            "-100.00",
            CurrencyCode::Usd,
        );
        rem.external_commission_usd = Some(dec("10.00"));

        let rows = vec![
            make_row(
                Uuid::new_v4(),
                OpType::MotoRentalMn,
                BusinessUnit::Bitride,
                now,
                LegKind::Principal,
                "20000.00",
                CurrencyCode::Cup,
            ),
            make_row(
                Uuid::new_v4(),
                OpType::PartnerCommission,
                BusinessUnit::Bitride,
                now,
                LegKind::Principal,
                "-4000.00",
                CurrencyCode::Cup,
            ),
            make_row(
                Uuid::new_v4(),
                OpType::MotoRentalForeign,
                BusinessUnit::Bitride,
                now,
                LegKind::Principal,
                "120.00",
                CurrencyCode::Usd,
            ),
            make_row(
                Uuid::new_v4(),
                OpType::DamageCharge,
                BusinessUnit::Bitride,
                now,
                LegKind::RevenueRecognition,
                "30.00",
                CurrencyCode::Usd,
            ),
            make_row(
                Uuid::new_v4(),
                OpType::Maintenance,
                BusinessUnit::Bitride,
                now,
                LegKind::Principal,
                "-5000.00",
                CurrencyCode::Cup,
            ),
            make_row(
                Uuid::new_v4(),
                OpType::MotoPurchase,
                BusinessUnit::Bitride,
                now,
                LegKind::Principal,
                "-1500.00",
                CurrencyCode::Usd,
            ),
            make_row(
                Uuid::new_v4(),
                OpType::MotoSale,
                BusinessUnit::Bitride,
                now,
                LegKind::Principal,
                "2000.00",
                CurrencyCode::Usd,
            ),
            make_row(
                Uuid::new_v4(),
                OpType::Investment,
                BusinessUnit::Bitride,
                now,
                LegKind::Principal,
                "-100.00",
                CurrencyCode::Usd,
            ),
            rem,
            make_row(
                Uuid::new_v4(),
                OpType::PartnerDeliveryFee,
                BusinessUnit::ForteEnvios,
                now,
                LegKind::Principal,
                "-5.00",
                CurrencyCode::Usd,
            ),
            make_row(
                Uuid::new_v4(),
                OpType::Funding,
                BusinessUnit::Treasury,
                now,
                LegKind::Principal,
                "500.00",
                CurrencyCode::Usd,
            ),
            swap_out,
            swap_in_row,
        ];

        let summary = aggregate_summary(from, now, dec("500.00"), &rows);

        assert_eq!(summary.bitride_operating.rentals_mn_cup, dec("20000.00"));
        assert_eq!(summary.bitride_operating.rentals_mn_usd_equiv, dec("40.00"));
        assert_eq!(summary.bitride_operating.rentals_foreign_usd, dec("120.00"));
        assert_eq!(summary.bitride_operating.damage_charges_usd, dec("30.00"));
        assert_eq!(summary.bitride_operating.partner_commission_cup, dec("4000.00"));
        assert_eq!(summary.bitride_operating.partner_commission_usd_equiv, dec("8.00"));
        assert_eq!(summary.bitride_operating.maintenance_usd_equiv, dec("10.00"));
        // 40 + 120 + 30 - 8 - 10 = 172.00
        assert_eq!(summary.bitride_operating.net_operating_usd, dec("172.00"));

        assert_eq!(summary.bitride_capital.moto_purchases_usd_equiv, dec("1500.00"));
        assert_eq!(summary.bitride_capital.moto_sales_usd_equiv, dec("2000.00"));
        assert_eq!(summary.bitride_capital.investments_usd_equiv, dec("100.00"));
        assert_eq!(summary.bitride_capital.net_capital_usd, dec("400.00"));

        assert_eq!(summary.forte_envios.delivered_usd, dec("100.00"));
        assert_eq!(summary.forte_envios.remittances_count, 1);
        assert_eq!(summary.forte_envios.missing_proof_count, 1);
        assert_eq!(summary.forte_envios.external_commission_usd, dec("10.00"));
        assert_eq!(summary.forte_envios.delivery_fees_usd_equiv, dec("5.00"));

        assert_eq!(summary.treasury.funding_usd_equiv, dec("500.00"));
        assert_eq!(summary.treasury.swaps_count, 1);
        assert_eq!(summary.treasury.swaps_volume_usd_equiv, dec("200.00"));
        assert_eq!(summary.treasury.fx_pnl_usd, dec("4.08"));

        assert_eq!(summary.partner_earnings.bitride_commission_usd_equiv, dec("8.00"));
        assert_eq!(summary.partner_earnings.forte_delivery_fees_usd_equiv, dec("5.00"));
        assert_eq!(summary.partner_earnings.total_usd_equiv, dec("13.00"));
    }

    #[test]
    fn timeseries_truncates_utc_buckets() {
        let ts = Utc.with_ymd_and_hms(2026, 12, 16, 15, 30, 0).unwrap(); // Wednesday
        assert_eq!(
            TimeBucket::Day.truncate_utc(ts),
            Utc.with_ymd_and_hms(2026, 12, 16, 0, 0, 0).unwrap()
        );
        assert_eq!(
            TimeBucket::Week.truncate_utc(ts),
            Utc.with_ymd_and_hms(2026, 12, 14, 0, 0, 0).unwrap()
        );
        assert_eq!(
            TimeBucket::Month.truncate_utc(ts),
            Utc.with_ymd_and_hms(2026, 12, 1, 0, 0, 0).unwrap()
        );
    }
}
