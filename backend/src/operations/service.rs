use chrono::{DateTime, Utc};
use rust_decimal::{Decimal, RoundingStrategy};
use serde_json::{json, Map, Value};
use sqlx::{PgConnection, PgPool, Postgres, QueryBuilder};
use std::collections::HashMap;
use uuid::Uuid;

use crate::{
    auth::{AuthUser, UserRole},
    error::AppError,
    fx::compute_fx_pnl_usd,
    notifications::RealtimeEvent,
    round_2dp, AccountKind, AppState, CurrencyCode,
};

use super::models::{
    AttachmentDto, AuditEventDto, AuditEventType, BusinessUnit, CancelOperationRequest,
    ChildOperationSummary, CommentDto, ConfirmOperationRequest, CreateOperationRequest, LegKind,
    ListOperationsQuery, ManualAdjustmentRequest, OpStatus, OpType, OperationDetailDto,
    OperationDto, OperationLegDto, OperationListResponse, ReverseOperationRequest,
    SettleDepositRequest, UserRef,
};

pub fn round_4dp(value: Decimal) -> Decimal {
    let mut rounded = value.round_dp_with_strategy(4, RoundingStrategy::MidpointAwayFromZero);
    if rounded.scale() < 4 {
        rounded.rescale(4);
    }
    rounded
}

fn compute_effective_fx_rate(
    from_amount: Decimal,
    from_currency: CurrencyCode,
    to_amount: Decimal,
    to_currency: CurrencyCode,
) -> Option<Decimal> {
    match (from_currency, to_currency) {
        (CurrencyCode::Usd, CurrencyCode::Cup) if from_amount > Decimal::ZERO => {
            Some(round_4dp(to_amount / from_amount))
        }
        (CurrencyCode::Cup, CurrencyCode::Usd) if to_amount > Decimal::ZERO => {
            Some(round_4dp(from_amount / to_amount))
        }
        _ => None,
    }
}

fn clean_opt_str(s: Option<String>) -> Option<String> {
    s.map(|v| v.trim().to_string()).filter(|v| !v.is_empty())
}

fn ensure_positive(amount: Decimal, field: &str) -> Result<Decimal, AppError> {
    let rounded = round_2dp(amount);
    if rounded <= Decimal::ZERO {
        return Err(AppError::Validation(format!(
            "El campo '{field}' debe ser mayor a cero."
        )));
    }
    Ok(rounded)
}

fn ensure_pending_or_completed(status: Option<OpStatus>) -> Result<OpStatus, AppError> {
    let st = status.unwrap_or(OpStatus::Completed);
    match st {
        OpStatus::Pending | OpStatus::Completed => Ok(st),
        _ => Err(AppError::Validation(
            "El estado inicial debe ser 'pending' o 'completed'.".into(),
        )),
    }
}

#[derive(Debug, Clone, sqlx::FromRow)]
struct AccountInfo {
    id: Uuid,
    code: String,
    name: String,
    currency: CurrencyCode,
    kind: AccountKind,
    is_active: bool,
}

async fn fetch_active_account(conn: &mut PgConnection, code: &str) -> Result<AccountInfo, AppError> {
    let trimmed = code.trim();
    if trimmed.is_empty() {
        return Err(AppError::Validation("account_code es requerido.".into()));
    }

    let account = sqlx::query_as::<_, AccountInfo>(
        "SELECT id, code, name, currency, kind, is_active
         FROM accounts
         WHERE code = $1",
    )
    .bind(trimmed)
    .fetch_optional(conn)
    .await?
    .ok_or_else(|| AppError::Validation(format!("Caja '{trimmed}' no encontrada.")))?;

    if !account.is_active {
        return Err(AppError::Validation(format!(
            "La caja '{trimmed}' está desactivada."
        )));
    }

    Ok(account)
}

struct NewOperation {
    id: Uuid,
    remittance_number: Option<i64>,
    business_unit: BusinessUnit,
    op_type: OpType,
    status: OpStatus,
    effective_at: DateTime<Utc>,
    description: String,
    comment: Option<String>,
    parent_operation_id: Option<Uuid>,
    reverses_operation_id: Option<Uuid>,
    reference_fx_rate: Option<Decimal>,
    effective_fx_rate: Option<Decimal>,
    fx_pnl_usd: Option<Decimal>,
    external_commission_usd: Option<Decimal>,
    metadata: Value,
    idempotency_key: Option<Uuid>,
    created_by: Uuid,
    confirmed_by: Option<Uuid>,
    confirmed_at: Option<DateTime<Utc>>,
}

async fn insert_operation(conn: &mut PgConnection, op: &NewOperation) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO operations (
            id, remittance_number, business_unit, op_type, status, effective_at,
            description, comment, parent_operation_id, reverses_operation_id,
            reference_fx_rate, effective_fx_rate, fx_pnl_usd, external_commission_usd,
            metadata, idempotency_key, created_by, confirmed_by, confirmed_at
         ) VALUES (
            $1, $2, $3, $4, $5, $6,
            $7, $8, $9, $10,
            $11, $12, $13, $14,
            $15, $16, $17, $18, $19
         )",
    )
    .bind(op.id)
    .bind(op.remittance_number)
    .bind(op.business_unit)
    .bind(op.op_type)
    .bind(op.status)
    .bind(op.effective_at)
    .bind(&op.description)
    .bind(&op.comment)
    .bind(op.parent_operation_id)
    .bind(op.reverses_operation_id)
    .bind(op.reference_fx_rate)
    .bind(op.effective_fx_rate)
    .bind(op.fx_pnl_usd)
    .bind(op.external_commission_usd)
    .bind(&op.metadata)
    .bind(op.idempotency_key)
    .bind(op.created_by)
    .bind(op.confirmed_by)
    .bind(op.confirmed_at)
    .execute(conn)
    .await?;
    Ok(())
}

struct NewLeg<'a> {
    operation_id: Uuid,
    account_id: Uuid,
    leg_kind: LegKind,
    amount: Decimal,
    currency: CurrencyCode,
    affects_balance: bool,
    note: Option<&'a str>,
}

async fn insert_leg(conn: &mut PgConnection, leg: &NewLeg<'_>) -> Result<(), AppError> {
    if leg.amount == Decimal::ZERO {
        return Err(AppError::Validation(
            "El monto de la pata contable no puede ser cero.".into(),
        ));
    }

    sqlx::query(
        "INSERT INTO operation_legs (
            operation_id, account_id, leg_kind, amount, currency, affects_balance, note
         ) VALUES ($1, $2, $3, $4, $5, $6, $7)",
    )
    .bind(leg.operation_id)
    .bind(leg.account_id)
    .bind(leg.leg_kind)
    .bind(round_2dp(leg.amount))
    .bind(leg.currency)
    .bind(leg.affects_balance)
    .bind(leg.note)
    .execute(conn)
    .await?;

    Ok(())
}

async fn insert_audit_event(
    conn: &mut PgConnection,
    operation_id: Uuid,
    actor_id: Uuid,
    event_type: AuditEventType,
    payload: Value,
) -> Result<(), AppError> {
    sqlx::query(
        "INSERT INTO audit_events (operation_id, actor_id, event_type, payload)
         VALUES ($1, $2, $3, $4)",
    )
    .bind(operation_id)
    .bind(actor_id)
    .bind(event_type)
    .bind(payload)
    .execute(conn)
    .await?;

    Ok(())
}

fn is_unique_violation(err: &sqlx::Error, constraint_name: &str) -> bool {
    match err {
        sqlx::Error::Database(db_err) => {
            db_err.code().as_deref() == Some("23505")
                && db_err.constraint() == Some(constraint_name)
        }
        _ => false,
    }
}

fn extract_idempotency_key(req: &CreateOperationRequest) -> Option<Uuid> {
    match req {
        CreateOperationRequest::Remittance { idempotency_key, .. }
        | CreateOperationRequest::Funding { idempotency_key, .. }
        | CreateOperationRequest::MotoRentalMn { idempotency_key, .. }
        | CreateOperationRequest::MotoRentalForeign { idempotency_key, .. }
        | CreateOperationRequest::Swap { idempotency_key, .. }
        | CreateOperationRequest::Maintenance { idempotency_key, .. }
        | CreateOperationRequest::Investment { idempotency_key, .. }
        | CreateOperationRequest::MotoPurchase { idempotency_key, .. }
        | CreateOperationRequest::MotoSale { idempotency_key, .. }
        | CreateOperationRequest::GenericIncome { idempotency_key, .. }
        | CreateOperationRequest::GenericExpense { idempotency_key, .. }
        | CreateOperationRequest::PartnerDeliveryFee { idempotency_key, .. }
        | CreateOperationRequest::PartnerCommission { idempotency_key, .. }
        | CreateOperationRequest::SecurityDeposit { idempotency_key, .. } => *idempotency_key,
    }
}

async fn find_by_idempotency_key(
    pool: &PgPool,
    key: Uuid,
) -> Result<Option<OperationDto>, AppError> {
    let existing_id = sqlx::query_scalar::<_, Uuid>(
        "SELECT id FROM operations WHERE idempotency_key = $1",
    )
    .bind(key)
    .fetch_optional(pool)
    .await?;

    match existing_id {
        Some(id) => Ok(Some(fetch_operation_dto(pool, id).await?)),
        None => Ok(None),
    }
}

/// Create a new operation atomically. Returns `(idempotent_replay, OperationDto)`.
pub async fn create_operation(
    state: &AppState,
    user: &AuthUser,
    req: CreateOperationRequest,
) -> Result<(bool, OperationDto), AppError> {
    let idempotency_key = extract_idempotency_key(&req);
    if let Some(key) = idempotency_key {
        if let Some(existing) = find_by_idempotency_key(&state.pool, key).await? {
            return Ok((true, existing));
        }
    }

    match &req {
        CreateOperationRequest::Remittance { .. } | CreateOperationRequest::Funding { .. } => {
            if user.role != UserRole::Admin {
                return Err(AppError::Forbidden(
                    "Solo el administrador puede crear remesas o fondeos.".into(),
                ));
            }
        }
        _ => {}
    }

    // For swaps we always require the latest reference FX rate; for remittances we snapshot if available.
    let fx_rate_snapshot = match &req {
        CreateOperationRequest::Swap { .. } => Some(round_4dp(state.fx.get_latest().await?.cup_per_usd)),
        CreateOperationRequest::Remittance { .. } => state
            .fx
            .get_latest()
            .await
            .ok()
            .map(|r| round_4dp(r.cup_per_usd)),
        _ => None,
    };

    let now = Utc::now();
    let mut tx = state.pool.begin().await?;

    if let Some(key) = idempotency_key {
        let existing_id = sqlx::query_scalar::<_, Uuid>(
            "SELECT id FROM operations WHERE idempotency_key = $1",
        )
        .bind(key)
        .fetch_optional(&mut *tx)
        .await?;

        if let Some(id) = existing_id {
            tx.rollback().await?;
            return Ok((true, fetch_operation_dto(&state.pool, id).await?));
        }
    }

    let parent_id = Uuid::new_v4();
    let res = create_operation_inner(
        &mut tx,
        user,
        parent_id,
        req,
        fx_rate_snapshot,
        now,
    )
    .await;

    match res {
        Ok(()) => {
            tx.commit().await?;
            let dto = fetch_operation_dto(&state.pool, parent_id).await?;
            state
                .notifications
                .emit(RealtimeEvent::operation_created(dto.id));
            state
                .notifications
                .emit(RealtimeEvent::balance_changed(Some(dto.id)));
            notify_operation_created(state, user, &dto).await;
            Ok((false, dto))
        }
        Err(AppError::Database(ref err))
            if idempotency_key.is_some()
                && is_unique_violation(err, "operations_idempotency_key_key") =>
        {
            let _ = tx.rollback().await;
            if let Some(dto) = find_by_idempotency_key(&state.pool, idempotency_key.unwrap()).await? {
                return Ok((true, dto));
            }
            Err(res.unwrap_err())
        }
        Err(e) => Err(e),
    }
}

async fn create_operation_inner(
    tx: &mut sqlx::Transaction<'_, Postgres>,
    user: &AuthUser,
    parent_id: Uuid,
    req: CreateOperationRequest,
    fx_rate_snapshot: Option<Decimal>,
    now: DateTime<Utc>,
) -> Result<(), AppError> {
    match req {
        CreateOperationRequest::Remittance {
            idempotency_key,
            account_code,
            amount,
            municipality,
            recipient,
            recipient_phone,
            client_id,
            client_name,
            client_phone,
            recipient_id,
            delivery_address,
            delivery_notes,
            delivery_mode,
            external_commission_usd,
            comment,
            effective_at,
            delivery_fee,
            second_payout,
        } => {
            let amount = ensure_positive(amount, "amount")?;
            let ext_comm = match external_commission_usd {
                Some(v) if v < Decimal::ZERO => {
                    return Err(AppError::Validation(
                        "external_commission_usd no puede ser negativo.".into(),
                    ));
                }
                Some(v) => Some(round_2dp(v)),
                None => None,
            };

            let account = fetch_active_account(tx, &account_code).await?;

            let validated_second_payout = match second_payout {
                Some(sp) => {
                    let sp_amount = ensure_positive(sp.amount, "second_payout.amount")?;
                    let sp_account = fetch_active_account(tx, &sp.account_code).await?;
                    if sp_account.code == account.code {
                        return Err(AppError::Validation(
                            "La segunda caja del pago mixto debe ser distinta a la caja principal."
                                .into(),
                        ));
                    }
                    Some((sp_account, sp_amount))
                }
                None => None,
            };

            let validated_delivery_fee = match delivery_fee {
                Some(df) if df.enabled => {
                    let df_code = df
                        .account_code
                        .as_deref()
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                        .ok_or_else(|| {
                            AppError::Validation(
                                "delivery_fee.account_code es requerido cuando enabled = true."
                                    .into(),
                            )
                        })?;

                    if df_code != "usd_cash" && df_code != "cup_cash" {
                        return Err(AppError::Validation(
                            "La mensajería solo puede pagarse desde 'usd_cash' o 'cup_cash'."
                                .into(),
                        ));
                    }

                    let df_amount_raw = df.amount.ok_or_else(|| {
                        AppError::Validation(
                            "delivery_fee.amount es requerido cuando enabled = true.".into(),
                        )
                    })?;
                    let df_amount = ensure_positive(df_amount_raw, "delivery_fee.amount")?;
                    let df_account = fetch_active_account(tx, df_code).await?;
                    Some((df_account, df_amount))
                }
                _ => None,
            };

            let eff_at = effective_at.unwrap_or(now);
            let mun = clean_opt_str(municipality);
            let rec = clean_opt_str(recipient);
            let r_phone = clean_opt_str(recipient_phone);
            let c_name = clean_opt_str(client_name);
            let c_phone = clean_opt_str(client_phone);
            let d_addr = clean_opt_str(delivery_address);
            let d_notes = clean_opt_str(delivery_notes);
            let mode = clean_opt_str(delivery_mode).unwrap_or_else(|| match account.kind {
                AccountKind::Cash => "efectivo".to_string(),
                AccountKind::Card => "tarjeta".to_string(),
            });

            let mut meta = Map::new();
            if let Some(ref m) = mun {
                meta.insert("municipality".into(), Value::String(m.clone()));
            }
            if let Some(ref r) = rec {
                meta.insert("recipient".into(), Value::String(r.clone()));
            }
            if let Some(ref rphone) = r_phone {
                meta.insert("recipient_phone".into(), Value::String(rphone.clone()));
            }
            if let Some(cid) = client_id {
                meta.insert("client_id".into(), Value::String(cid.to_string()));
            }
            if let Some(ref cname) = c_name {
                meta.insert("client_name".into(), Value::String(cname.clone()));
            }
            if let Some(ref cphone) = c_phone {
                meta.insert("client_phone".into(), Value::String(cphone.clone()));
            }
            if let Some(rid) = recipient_id {
                meta.insert("recipient_id".into(), Value::String(rid.to_string()));
            }
            if let Some(ref addr) = d_addr {
                meta.insert("delivery_address".into(), Value::String(addr.clone()));
            }
            if let Some(ref notes) = d_notes {
                meta.insert("delivery_notes".into(), Value::String(notes.clone()));
            }
            meta.insert("delivery_mode".into(), Value::String(mode));

            let base_desc = match validated_second_payout {
                Some((ref sp_acc, _)) => format!("Remesa {} + {}", account.name, sp_acc.name),
                None => format!("Remesa {}", account.name),
            };
            let description = match mun.as_deref() {
                Some(m) => format!("{base_desc} · {m}"),
                None => base_desc,
            };

            let rem_num: i64 = sqlx::query_scalar("SELECT nextval('remittance_number_seq')")
                .fetch_one(&mut **tx)
                .await?;

            let op = NewOperation {
                id: parent_id,
                remittance_number: Some(rem_num),
                business_unit: BusinessUnit::ForteEnvios,
                op_type: OpType::Remittance,
                status: OpStatus::Pending,
                effective_at: eff_at,
                description,
                comment: clean_opt_str(comment),
                parent_operation_id: None,
                reverses_operation_id: None,
                reference_fx_rate: fx_rate_snapshot,
                effective_fx_rate: None,
                fx_pnl_usd: None,
                external_commission_usd: ext_comm,
                metadata: Value::Object(meta),
                idempotency_key,
                created_by: user.id,
                confirmed_by: None,
                confirmed_at: None,
            };

            insert_operation(tx, &op).await?;
            insert_leg(
                tx,
                &NewLeg {
                    operation_id: parent_id,
                    account_id: account.id,
                    leg_kind: LegKind::Principal,
                    amount: -amount,
                    currency: account.currency,
                    affects_balance: true,
                    note: None,
                },
            )
            .await?;

            if let Some((ref sp_account, sp_amount)) = validated_second_payout {
                insert_leg(
                    tx,
                    &NewLeg {
                        operation_id: parent_id,
                        account_id: sp_account.id,
                        leg_kind: LegKind::Principal,
                        amount: -sp_amount,
                        currency: sp_account.currency,
                        affects_balance: true,
                        note: None,
                    },
                )
                .await?;
            }

            let mut audit_payload = json!({
                "op_type": "remittance",
                "remittance_number": rem_num,
                "amount": amount.to_string(),
                "account_code": account.code
            });
            if let Some((ref sp_account, sp_amount)) = validated_second_payout {
                if let Some(obj) = audit_payload.as_object_mut() {
                    obj.insert(
                        "second_payout".into(),
                        json!({
                            "account_code": sp_account.code,
                            "amount": sp_amount.to_string()
                        }),
                    );
                }
            }
            insert_audit_event(tx, parent_id, user.id, AuditEventType::Created, audit_payload)
                .await?;

            if let Some((df_account, df_amount)) = validated_delivery_fee {
                let mut df_meta = Map::new();
                if let Some(ref m) = mun {
                    df_meta.insert("municipality".into(), Value::String(m.clone()));
                }

                let child_id = Uuid::new_v4();
                let child_desc = match mun.as_deref() {
                    Some(m) => format!("Mensajería · {m}"),
                    None => format!("Mensajería · {}", df_account.name),
                };

                let child_op = NewOperation {
                    id: child_id,
                    remittance_number: None,
                    business_unit: BusinessUnit::ForteEnvios,
                    op_type: OpType::PartnerDeliveryFee,
                    status: OpStatus::Pending,
                    effective_at: eff_at,
                    description: child_desc,
                    comment: None,
                    parent_operation_id: Some(parent_id),
                    reverses_operation_id: None,
                    reference_fx_rate: fx_rate_snapshot,
                    effective_fx_rate: None,
                    fx_pnl_usd: None,
                    external_commission_usd: None,
                    metadata: Value::Object(df_meta),
                    idempotency_key: None,
                    created_by: user.id,
                    confirmed_by: None,
                    confirmed_at: None,
                };

                insert_operation(tx, &child_op).await?;
                insert_leg(
                    tx,
                    &NewLeg {
                        operation_id: child_id,
                        account_id: df_account.id,
                        leg_kind: LegKind::Principal,
                        amount: -df_amount,
                        currency: df_account.currency,
                        affects_balance: true,
                        note: None,
                    },
                )
                .await?;
                insert_audit_event(
                    tx,
                    child_id,
                    user.id,
                    AuditEventType::Created,
                    json!({
                        "op_type": "partner_delivery_fee",
                        "parent_operation_id": parent_id,
                        "amount": df_amount.to_string(),
                        "account_code": df_account.code
                    }),
                )
                .await?;
            }
        }
        CreateOperationRequest::Funding {
            idempotency_key,
            account_code,
            amount,
            comment,
            effective_at,
        } => {
            let amount = ensure_positive(amount, "amount")?;
            let account = fetch_active_account(tx, &account_code).await?;

            let op = NewOperation {
                id: parent_id,
                remittance_number: None,
                business_unit: BusinessUnit::Treasury,
                op_type: OpType::Funding,
                status: OpStatus::Pending,
                effective_at: effective_at.unwrap_or(now),
                description: format!("Fondeo {}", account.name),
                comment: clean_opt_str(comment),
                parent_operation_id: None,
                reverses_operation_id: None,
                reference_fx_rate: None,
                effective_fx_rate: None,
                fx_pnl_usd: None,
                external_commission_usd: None,
                metadata: json!({}),
                idempotency_key,
                created_by: user.id,
                confirmed_by: None,
                confirmed_at: None,
            };

            insert_operation(tx, &op).await?;
            insert_leg(
                tx,
                &NewLeg {
                    operation_id: parent_id,
                    account_id: account.id,
                    leg_kind: LegKind::Principal,
                    amount,
                    currency: account.currency,
                    affects_balance: true,
                    note: None,
                },
            )
            .await?;
            insert_audit_event(
                tx,
                parent_id,
                user.id,
                AuditEventType::Created,
                json!({ "op_type": "funding", "amount": amount.to_string(), "account_code": account.code }),
            )
            .await?;
        }
        CreateOperationRequest::MotoRentalMn {
            idempotency_key,
            account_code,
            amount,
            status,
            comment,
            effective_at,
            partner_commission,
        } => {
            let amount = ensure_positive(amount, "amount")?;
            let status = ensure_pending_or_completed(status)?;
            let account = fetch_active_account(tx, &account_code).await?;

            let eff_at = effective_at.unwrap_or(now);
            let (confirmed_by, confirmed_at) = if status == OpStatus::Completed {
                (Some(user.id), Some(now))
            } else {
                (None, None)
            };

            let op = NewOperation {
                id: parent_id,
                remittance_number: None,
                business_unit: BusinessUnit::Bitride,
                op_type: OpType::MotoRentalMn,
                status,
                effective_at: eff_at,
                description: format!("Renta Semanal MN · {}", account.name),
                comment: clean_opt_str(comment),
                parent_operation_id: None,
                reverses_operation_id: None,
                reference_fx_rate: None,
                effective_fx_rate: None,
                fx_pnl_usd: None,
                external_commission_usd: None,
                metadata: json!({}),
                idempotency_key,
                created_by: user.id,
                confirmed_by,
                confirmed_at,
            };

            insert_operation(tx, &op).await?;
            insert_leg(
                tx,
                &NewLeg {
                    operation_id: parent_id,
                    account_id: account.id,
                    leg_kind: LegKind::Principal,
                    amount,
                    currency: account.currency,
                    affects_balance: true,
                    note: None,
                },
            )
            .await?;
            insert_audit_event(
                tx,
                parent_id,
                user.id,
                AuditEventType::Created,
                json!({ "op_type": "moto_rental_mn", "amount": amount.to_string(), "status": status }),
            )
            .await?;

            if let Some(pc) = partner_commission {
                if pc.enabled {
                    let pc_code = pc
                        .account_code
                        .as_deref()
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                        .unwrap_or(&account.code);
                    let pc_account = fetch_active_account(tx, pc_code).await?;

                    let comm_amount = match (pc.amount, pc.pct) {
                        (Some(a), _) => ensure_positive(a, "partner_commission.amount")?,
                        (None, Some(pct)) => {
                            if pct <= Decimal::ZERO || pct > Decimal::from(100) {
                                return Err(AppError::Validation(
                                    "partner_commission.pct debe estar entre 0 y 100.".into(),
                                ));
                            }
                            ensure_positive(
                                amount * pct / Decimal::from(100),
                                "partner_commission.amount",
                            )?
                        }
                        (None, None) => {
                            return Err(AppError::Validation(
                                "Debe especificar partner_commission.amount o partner_commission.pct."
                                    .into(),
                            ));
                        }
                    };

                    let mut pc_meta = Map::new();
                    if let Some(pct) = pc.pct {
                        pc_meta.insert("pct".into(), Value::String(round_2dp(pct).to_string()));
                    }

                    let child_id = Uuid::new_v4();
                    let child_op = NewOperation {
                        id: child_id,
                        remittance_number: None,
                        business_unit: BusinessUnit::Bitride,
                        op_type: OpType::PartnerCommission,
                        status,
                        effective_at: eff_at,
                        description: format!("Pago % Admin. de negocio · {}", pc_account.name),
                        comment: None,
                        parent_operation_id: Some(parent_id),
                        reverses_operation_id: None,
                        reference_fx_rate: None,
                        effective_fx_rate: None,
                        fx_pnl_usd: None,
                        external_commission_usd: None,
                        metadata: Value::Object(pc_meta),
                        idempotency_key: None,
                        created_by: user.id,
                        confirmed_by,
                        confirmed_at,
                    };

                    insert_operation(tx, &child_op).await?;
                    insert_leg(
                        tx,
                        &NewLeg {
                            operation_id: child_id,
                            account_id: pc_account.id,
                            leg_kind: LegKind::Principal,
                            amount: -comm_amount,
                            currency: pc_account.currency,
                            affects_balance: true,
                            note: None,
                        },
                    )
                    .await?;
                    insert_audit_event(
                        tx,
                        child_id,
                        user.id,
                        AuditEventType::Created,
                        json!({
                            "op_type": "partner_commission",
                            "parent_operation_id": parent_id,
                            "amount": comm_amount.to_string(),
                            "account_code": pc_account.code
                        }),
                    )
                    .await?;
                }
            }
        }
        CreateOperationRequest::MotoRentalForeign {
            idempotency_key,
            account_code,
            amount,
            status,
            comment,
            effective_at,
            security_deposit,
        } => {
            let amount = ensure_positive(amount, "amount")?;
            let status = match status.unwrap_or(OpStatus::Held) {
                st @ (OpStatus::Pending | OpStatus::Held) => st,
                _ => {
                    return Err(AppError::Validation(
                        "El alquiler a extranjeros debe iniciar en 'pending' o 'held'.".into(),
                    ));
                }
            };

            let account = fetch_active_account(tx, &account_code).await?;
            let eff_at = effective_at.unwrap_or(now);

            let op = NewOperation {
                id: parent_id,
                remittance_number: None,
                business_unit: BusinessUnit::Bitride,
                op_type: OpType::MotoRentalForeign,
                status,
                effective_at: eff_at,
                description: format!("Alquiler Extranjeros · {}", account.name),
                comment: clean_opt_str(comment),
                parent_operation_id: None,
                reverses_operation_id: None,
                reference_fx_rate: None,
                effective_fx_rate: None,
                fx_pnl_usd: None,
                external_commission_usd: None,
                metadata: json!({}),
                idempotency_key,
                created_by: user.id,
                confirmed_by: None,
                confirmed_at: None,
            };

            insert_operation(tx, &op).await?;
            insert_leg(
                tx,
                &NewLeg {
                    operation_id: parent_id,
                    account_id: account.id,
                    leg_kind: LegKind::Principal,
                    amount,
                    currency: account.currency,
                    affects_balance: true,
                    note: None,
                },
            )
            .await?;
            insert_audit_event(
                tx,
                parent_id,
                user.id,
                AuditEventType::Created,
                json!({ "op_type": "moto_rental_foreign", "amount": amount.to_string(), "status": status }),
            )
            .await?;

            if let Some(sd) = security_deposit {
                if sd.enabled {
                    let sd_code = sd
                        .account_code
                        .as_deref()
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                        .unwrap_or(&account.code);
                    let sd_account = fetch_active_account(tx, sd_code).await?;
                    let sd_amount_raw = sd.amount.ok_or_else(|| {
                        AppError::Validation(
                            "security_deposit.amount es requerido cuando enabled = true.".into(),
                        )
                    })?;
                    let sd_amount = ensure_positive(sd_amount_raw, "security_deposit.amount")?;

                    let child_id = Uuid::new_v4();
                    let child_op = NewOperation {
                        id: child_id,
                        remittance_number: None,
                        business_unit: BusinessUnit::Bitride,
                        op_type: OpType::SecurityDeposit,
                        status,
                        effective_at: eff_at,
                        description: format!("Depósito de Garantía · {}", sd_account.name),
                        comment: None,
                        parent_operation_id: Some(parent_id),
                        reverses_operation_id: None,
                        reference_fx_rate: None,
                        effective_fx_rate: None,
                        fx_pnl_usd: None,
                        external_commission_usd: None,
                        metadata: json!({}),
                        idempotency_key: None,
                        created_by: user.id,
                        confirmed_by: None,
                        confirmed_at: None,
                    };

                    insert_operation(tx, &child_op).await?;
                    insert_leg(
                        tx,
                        &NewLeg {
                            operation_id: child_id,
                            account_id: sd_account.id,
                            leg_kind: LegKind::Custody,
                            amount: sd_amount,
                            currency: sd_account.currency,
                            affects_balance: true,
                            note: None,
                        },
                    )
                    .await?;
                    insert_audit_event(
                        tx,
                        child_id,
                        user.id,
                        AuditEventType::Created,
                        json!({
                            "op_type": "security_deposit",
                            "parent_operation_id": parent_id,
                            "amount": sd_amount.to_string(),
                            "status": status
                        }),
                    )
                    .await?;
                }
            }
        }
        CreateOperationRequest::Swap {
            idempotency_key,
            from_account_code,
            from_amount,
            to_account_code,
            to_amount,
            status,
            comment,
            effective_at,
        } => {
            if from_account_code.trim() == to_account_code.trim() {
                return Err(AppError::Validation(
                    "Las cajas de origen y destino en un swap deben ser distintas.".into(),
                ));
            }

            let from_amount = ensure_positive(from_amount, "from_amount")?;
            let to_amount = ensure_positive(to_amount, "to_amount")?;
            let status = ensure_pending_or_completed(status)?;

            let from_account = fetch_active_account(tx, &from_account_code).await?;
            let to_account = fetch_active_account(tx, &to_account_code).await?;

            let ref_rate = fx_rate_snapshot.ok_or_else(|| {
                AppError::Internal("Falta tasa de referencia FX para calcular el swap.".into())
            })?;
            let effective_fx_rate = compute_effective_fx_rate(
                from_amount,
                from_account.currency,
                to_amount,
                to_account.currency,
            );
            let fx_pnl_usd = compute_fx_pnl_usd(
                from_amount,
                from_account.currency,
                to_amount,
                to_account.currency,
                ref_rate,
            )?;

            let (confirmed_by, confirmed_at) = if status == OpStatus::Completed {
                (Some(user.id), Some(now))
            } else {
                (None, None)
            };

            let op = NewOperation {
                id: parent_id,
                remittance_number: None,
                business_unit: BusinessUnit::Treasury,
                op_type: OpType::Swap,
                status,
                effective_at: effective_at.unwrap_or(now),
                description: format!("Swap {} → {}", from_account.name, to_account.name),
                comment: clean_opt_str(comment),
                parent_operation_id: None,
                reverses_operation_id: None,
                reference_fx_rate: Some(ref_rate),
                effective_fx_rate,
                fx_pnl_usd: Some(fx_pnl_usd),
                external_commission_usd: None,
                metadata: json!({}),
                idempotency_key,
                created_by: user.id,
                confirmed_by,
                confirmed_at,
            };

            insert_operation(tx, &op).await?;
            insert_leg(
                tx,
                &NewLeg {
                    operation_id: parent_id,
                    account_id: from_account.id,
                    leg_kind: LegKind::SwapOut,
                    amount: -from_amount,
                    currency: from_account.currency,
                    affects_balance: true,
                    note: None,
                },
            )
            .await?;
            insert_leg(
                tx,
                &NewLeg {
                    operation_id: parent_id,
                    account_id: to_account.id,
                    leg_kind: LegKind::SwapIn,
                    amount: to_amount,
                    currency: to_account.currency,
                    affects_balance: true,
                    note: None,
                },
            )
            .await?;
            insert_audit_event(
                tx,
                parent_id,
                user.id,
                AuditEventType::Created,
                json!({
                    "op_type": "swap",
                    "from_account_code": from_account.code,
                    "from_amount": from_amount.to_string(),
                    "to_account_code": to_account.code,
                    "to_amount": to_amount.to_string(),
                    "fx_pnl_usd": fx_pnl_usd.to_string()
                }),
            )
            .await?;
        }
        CreateOperationRequest::Maintenance {
            idempotency_key,
            account_code,
            amount,
            status,
            comment,
            effective_at,
        } => {
            create_simple_single_leg_op(
                tx,
                user,
                parent_id,
                idempotency_key,
                BusinessUnit::Bitride,
                OpType::Maintenance,
                "Mantenimiento",
                &account_code,
                amount,
                false,
                status,
                None,
                json!({}),
                comment,
                effective_at,
                now,
            )
            .await?;
        }
        CreateOperationRequest::Investment {
            idempotency_key,
            account_code,
            amount,
            status,
            comment,
            effective_at,
        } => {
            create_simple_single_leg_op(
                tx,
                user,
                parent_id,
                idempotency_key,
                BusinessUnit::Bitride,
                OpType::Investment,
                "Inversión",
                &account_code,
                amount,
                false,
                status,
                None,
                json!({}),
                comment,
                effective_at,
                now,
            )
            .await?;
        }
        CreateOperationRequest::MotoPurchase {
            idempotency_key,
            account_code,
            amount,
            status,
            comment,
            effective_at,
        } => {
            create_simple_single_leg_op(
                tx,
                user,
                parent_id,
                idempotency_key,
                BusinessUnit::Bitride,
                OpType::MotoPurchase,
                "Compra de Moto",
                &account_code,
                amount,
                false,
                status,
                None,
                json!({}),
                comment,
                effective_at,
                now,
            )
            .await?;
        }
        CreateOperationRequest::MotoSale {
            idempotency_key,
            account_code,
            amount,
            status,
            comment,
            effective_at,
        } => {
            create_simple_single_leg_op(
                tx,
                user,
                parent_id,
                idempotency_key,
                BusinessUnit::Bitride,
                OpType::MotoSale,
                "Venta de Moto",
                &account_code,
                amount,
                true,
                status,
                None,
                json!({}),
                comment,
                effective_at,
                now,
            )
            .await?;
        }
        CreateOperationRequest::GenericIncome {
            idempotency_key,
            business_unit,
            account_code,
            amount,
            status,
            label,
            comment,
            effective_at,
        } => {
            let clean_label = clean_opt_str(label);
            let mut meta = Map::new();
            if let Some(ref lbl) = clean_label {
                meta.insert("label".into(), Value::String(lbl.clone()));
            }
            let title = match clean_label {
                Some(l) => format!("Ingreso · {l}"),
                None => "Ingreso Genérico".to_string(),
            };
            create_simple_single_leg_op(
                tx,
                user,
                parent_id,
                idempotency_key,
                business_unit,
                OpType::GenericIncome,
                &title,
                &account_code,
                amount,
                true,
                status,
                None,
                Value::Object(meta),
                comment,
                effective_at,
                now,
            )
            .await?;
        }
        CreateOperationRequest::GenericExpense {
            idempotency_key,
            business_unit,
            account_code,
            amount,
            status,
            label,
            comment,
            effective_at,
        } => {
            let clean_label = clean_opt_str(label);
            let mut meta = Map::new();
            if let Some(ref lbl) = clean_label {
                meta.insert("label".into(), Value::String(lbl.clone()));
            }
            let title = match clean_label {
                Some(l) => format!("Egreso · {l}"),
                None => "Egreso Genérico".to_string(),
            };
            create_simple_single_leg_op(
                tx,
                user,
                parent_id,
                idempotency_key,
                business_unit,
                OpType::GenericExpense,
                &title,
                &account_code,
                amount,
                false,
                status,
                None,
                Value::Object(meta),
                comment,
                effective_at,
                now,
            )
            .await?;
        }
        CreateOperationRequest::PartnerDeliveryFee {
            idempotency_key,
            account_code,
            amount,
            status,
            parent_operation_id,
            municipality,
            comment,
            effective_at,
        } => {
            if account_code.trim() != "usd_cash" && account_code.trim() != "cup_cash" {
                return Err(AppError::Validation(
                    "La mensajería solo puede pagarse desde 'usd_cash' o 'cup_cash'.".into(),
                ));
            }
            if let Some(pid) = parent_operation_id {
                ensure_operation_exists(tx, pid).await?;
            }
            let mun = clean_opt_str(municipality);
            let mut meta = Map::new();
            if let Some(ref m) = mun {
                meta.insert("municipality".into(), Value::String(m.clone()));
            }
            let title = match mun {
                Some(m) => format!("Mensajería · {m}"),
                None => "Mensajería".to_string(),
            };
            create_simple_single_leg_op(
                tx,
                user,
                parent_id,
                idempotency_key,
                BusinessUnit::ForteEnvios,
                OpType::PartnerDeliveryFee,
                &title,
                &account_code,
                amount,
                false,
                status,
                parent_operation_id,
                Value::Object(meta),
                comment,
                effective_at,
                now,
            )
            .await?;
        }
        CreateOperationRequest::PartnerCommission {
            idempotency_key,
            account_code,
            amount,
            status,
            parent_operation_id,
            pct,
            comment,
            effective_at,
        } => {
            if let Some(pid) = parent_operation_id {
                ensure_operation_exists(tx, pid).await?;
            }
            let mut meta = Map::new();
            if let Some(p) = pct {
                meta.insert("pct".into(), Value::String(round_2dp(p).to_string()));
            }
            create_simple_single_leg_op(
                tx,
                user,
                parent_id,
                idempotency_key,
                BusinessUnit::Bitride,
                OpType::PartnerCommission,
                "Pago % Admin. de negocio",
                &account_code,
                amount,
                false,
                status,
                parent_operation_id,
                Value::Object(meta),
                comment,
                effective_at,
                now,
            )
            .await?;
        }
        CreateOperationRequest::SecurityDeposit {
            idempotency_key,
            account_code,
            amount,
            status,
            parent_operation_id,
            comment,
            effective_at,
        } => {
            let amount = ensure_positive(amount, "amount")?;
            let status = match status.unwrap_or(OpStatus::Held) {
                st @ (OpStatus::Pending | OpStatus::Held) => st,
                _ => {
                    return Err(AppError::Validation(
                        "Un depósito de garantía debe iniciar en 'pending' o 'held'.".into(),
                    ));
                }
            };
            if let Some(pid) = parent_operation_id {
                ensure_operation_exists(tx, pid).await?;
            }
            let account = fetch_active_account(tx, &account_code).await?;

            let op = NewOperation {
                id: parent_id,
                remittance_number: None,
                business_unit: BusinessUnit::Bitride,
                op_type: OpType::SecurityDeposit,
                status,
                effective_at: effective_at.unwrap_or(now),
                description: format!("Depósito de Garantía · {}", account.name),
                comment: clean_opt_str(comment),
                parent_operation_id,
                reverses_operation_id: None,
                reference_fx_rate: None,
                effective_fx_rate: None,
                fx_pnl_usd: None,
                external_commission_usd: None,
                metadata: json!({}),
                idempotency_key,
                created_by: user.id,
                confirmed_by: None,
                confirmed_at: None,
            };

            insert_operation(tx, &op).await?;
            insert_leg(
                tx,
                &NewLeg {
                    operation_id: parent_id,
                    account_id: account.id,
                    leg_kind: LegKind::Custody,
                    amount,
                    currency: account.currency,
                    affects_balance: true,
                    note: None,
                },
            )
            .await?;
            insert_audit_event(
                tx,
                parent_id,
                user.id,
                AuditEventType::Created,
                json!({ "op_type": "security_deposit", "amount": amount.to_string(), "account_code": account.code }),
            )
            .await?;
        }
    }

    Ok(())
}

#[allow(clippy::too_many_arguments)]
async fn create_simple_single_leg_op(
    tx: &mut sqlx::Transaction<'_, Postgres>,
    user: &AuthUser,
    op_id: Uuid,
    idempotency_key: Option<Uuid>,
    business_unit: BusinessUnit,
    op_type: OpType,
    label: &str,
    account_code: &str,
    amount: Decimal,
    is_inflow: bool,
    status: Option<OpStatus>,
    parent_operation_id: Option<Uuid>,
    metadata: Value,
    comment: Option<String>,
    effective_at: Option<DateTime<Utc>>,
    now: DateTime<Utc>,
) -> Result<(), AppError> {
    let amount = ensure_positive(amount, "amount")?;
    let status = ensure_pending_or_completed(status)?;
    let account = fetch_active_account(tx, account_code).await?;
    let (confirmed_by, confirmed_at) = if status == OpStatus::Completed {
        (Some(user.id), Some(now))
    } else {
        (None, None)
    };

    let signed_amount = if is_inflow { amount } else { -amount };
    let op = NewOperation {
        id: op_id,
        remittance_number: None,
        business_unit,
        op_type,
        status,
        effective_at: effective_at.unwrap_or(now),
        description: format!("{label} · {}", account.name),
        comment: clean_opt_str(comment),
        parent_operation_id,
        reverses_operation_id: None,
        reference_fx_rate: None,
        effective_fx_rate: None,
        fx_pnl_usd: None,
        external_commission_usd: None,
        metadata,
        idempotency_key,
        created_by: user.id,
        confirmed_by,
        confirmed_at,
    };

    insert_operation(tx, &op).await?;
    insert_leg(
        tx,
        &NewLeg {
            operation_id: op_id,
            account_id: account.id,
            leg_kind: LegKind::Principal,
            amount: signed_amount,
            currency: account.currency,
            affects_balance: true,
            note: None,
        },
    )
    .await?;

    insert_audit_event(
        tx,
        op_id,
        user.id,
        AuditEventType::Created,
        json!({ "op_type": op_type, "amount": amount.to_string(), "account_code": account.code }),
    )
    .await?;

    Ok(())
}

async fn ensure_operation_exists(conn: &mut PgConnection, id: Uuid) -> Result<(), AppError> {
    let exists = sqlx::query_scalar::<_, bool>("SELECT EXISTS(SELECT 1 FROM operations WHERE id = $1)")
        .bind(id)
        .fetch_one(conn)
        .await?;
    if !exists {
        return Err(AppError::NotFound("Operación padre no encontrada.".into()));
    }
    Ok(())
}

#[derive(sqlx::FromRow)]
struct LockedOperationRow {
    id: Uuid,
    folio: i64,
    business_unit: BusinessUnit,
    op_type: OpType,
    status: OpStatus,
    parent_operation_id: Option<Uuid>,
    reference_fx_rate: Option<Decimal>,
    fx_pnl_usd: Option<Decimal>,
    created_by: Uuid,
    reviewed_by: Option<Uuid>,
}

async fn lock_operation(conn: &mut PgConnection, id: Uuid) -> Result<LockedOperationRow, AppError> {
    sqlx::query_as::<_, LockedOperationRow>(
        "SELECT id, folio, business_unit, op_type, status, parent_operation_id,
                reference_fx_rate, fx_pnl_usd, created_by, reviewed_by
         FROM operations
         WHERE id = $1
         FOR UPDATE",
    )
    .bind(id)
    .fetch_optional(conn)
    .await?
    .ok_or_else(|| AppError::NotFound("Operación no encontrada.".into()))
}

/// `POST /api/operations/{id}/hold`
pub async fn hold_operation(
    state: &AppState,
    user: &AuthUser,
    id: Uuid,
) -> Result<OperationDto, AppError> {
    let mut tx = state.pool.begin().await?;
    let op = lock_operation(&mut tx, id).await?;

    if op.status != OpStatus::Pending {
        return Err(AppError::InvalidTransition(
            "Solo se pueden pasar a 'held' operaciones en estado 'pending'.".into(),
        ));
    }
    if op.op_type != OpType::MotoRentalForeign && op.op_type != OpType::SecurityDeposit {
        return Err(AppError::InvalidTransition(
            "Solo reservas de extranjeros o depósitos de garantía pueden pasar a 'held'.".into(),
        ));
    }

    sqlx::query("UPDATE operations SET status = 'held' WHERE id = $1")
        .bind(id)
        .execute(&mut *tx)
        .await?;

    insert_audit_event(
        &mut tx,
        id,
        user.id,
        AuditEventType::MovedToHeld,
        json!({}),
    )
    .await?;

    let child_ids = sqlx::query_scalar::<_, Uuid>(
        "SELECT id FROM operations
         WHERE parent_operation_id = $1 AND op_type = 'security_deposit' AND status = 'pending'
         FOR UPDATE",
    )
    .bind(id)
    .fetch_all(&mut *tx)
    .await?;

    for child_id in child_ids {
        sqlx::query("UPDATE operations SET status = 'held' WHERE id = $1")
            .bind(child_id)
            .execute(&mut *tx)
            .await?;

        insert_audit_event(
            &mut tx,
            child_id,
            user.id,
            AuditEventType::MovedToHeld,
            json!({ "parent_operation_id": id }),
        )
        .await?;
    }

    tx.commit().await?;
    fetch_operation_dto(&state.pool, id).await
}

#[derive(sqlx::FromRow)]
struct LockedLegRow {
    id: Uuid,
    account_id: Uuid,
    leg_kind: LegKind,
    amount: Decimal,
    currency: CurrencyCode,
    affects_balance: bool,
    note: Option<String>,
}

/// `POST /api/operations/{id}/confirm`
pub async fn confirm_operation(
    state: &AppState,
    user: &AuthUser,
    id: Uuid,
    req: ConfirmOperationRequest,
) -> Result<OperationDto, AppError> {
    let mut tx = state.pool.begin().await?;
    let op = lock_operation(&mut tx, id).await?;

    if op.status != OpStatus::Pending && op.status != OpStatus::Held {
        return Err(AppError::InvalidTransition(
            "Solo se pueden confirmar operaciones en estado 'pending' o 'held'.".into(),
        ));
    }

    if op.op_type == OpType::SecurityDeposit && op.status == OpStatus::Held {
        return Err(AppError::InvalidTransition(
            "Un depósito en custodia ('held') debe liquidarse mediante /settle-deposit.".into(),
        ));
    }

    if op.op_type == OpType::PartnerDeliveryFee {
        if let Some(parent_id) = op.parent_operation_id {
            let parent_status = sqlx::query_scalar::<_, OpStatus>(
                "SELECT status FROM operations WHERE id = $1 FOR SHARE",
            )
            .bind(parent_id)
            .fetch_optional(&mut *tx)
            .await?;
            if parent_status == Some(OpStatus::Pending) {
                return Err(AppError::Conflict(
                    "Debes confirmar la remesa principal primero.".into(),
                ));
            }
        }
    }

    if let Some(new_to_amount_raw) = req.to_amount_override {
        if op.op_type != OpType::Swap {
            return Err(AppError::Validation(
                "to_amount_override solo aplica a operaciones de tipo 'swap'.".into(),
            ));
        }
        if op.status != OpStatus::Pending {
            return Err(AppError::InvalidTransition(
                "Solo se puede ajustar el monto de un swap pendiente.".into(),
            ));
        }
        let new_to_amount = ensure_positive(new_to_amount_raw, "to_amount_override")?;

        let legs = sqlx::query_as::<_, LockedLegRow>(
            "SELECT id, account_id, leg_kind, amount, currency, affects_balance, note
             FROM operation_legs
             WHERE operation_id = $1
             FOR UPDATE",
        )
        .bind(id)
        .fetch_all(&mut *tx)
        .await?;

        let swap_out = legs
            .iter()
            .find(|l| l.leg_kind == LegKind::SwapOut)
            .ok_or_else(|| AppError::Internal("Swap sin pata swap_out.".into()))?;
        let swap_in = legs
            .iter()
            .find(|l| l.leg_kind == LegKind::SwapIn)
            .ok_or_else(|| AppError::Internal("Swap sin pata swap_in.".into()))?;

        let from_amount = swap_out.amount.abs();
        let ref_rate = match op.reference_fx_rate {
            Some(r) => r,
            None => round_4dp(state.fx.get_latest().await?.cup_per_usd),
        };
        let eff_rate = compute_effective_fx_rate(
            from_amount,
            swap_out.currency,
            new_to_amount,
            swap_in.currency,
        );
        let new_pnl = compute_fx_pnl_usd(
            from_amount,
            swap_out.currency,
            new_to_amount,
            swap_in.currency,
            ref_rate,
        )?;

        sqlx::query("UPDATE operation_legs SET amount = $2 WHERE id = $1")
            .bind(swap_in.id)
            .bind(new_to_amount)
            .execute(&mut *tx)
            .await?;

        sqlx::query(
            "UPDATE operations
             SET reference_fx_rate = $2,
                 effective_fx_rate = $3,
                 fx_pnl_usd = $4
             WHERE id = $1",
        )
        .bind(id)
        .bind(ref_rate)
        .bind(eff_rate)
        .bind(new_pnl)
        .execute(&mut *tx)
        .await?;
    }

    sqlx::query(
        "UPDATE operations
         SET status = 'completed',
             confirmed_by = $2,
             confirmed_at = now()
         WHERE id = $1",
    )
    .bind(id)
    .bind(user.id)
    .execute(&mut *tx)
    .await?;

    let clean_comment = clean_opt_str(req.comment);
    if let Some(ref body) = clean_comment {
        sqlx::query(
            "INSERT INTO operation_comments (operation_id, author_id, body)
             VALUES ($1, $2, $3)",
        )
        .bind(id)
        .bind(user.id)
        .bind(body)
        .execute(&mut *tx)
        .await?;
    }

    insert_audit_event(
        &mut tx,
        id,
        user.id,
        AuditEventType::Confirmed,
        json!({
            "confirm_children": req.confirm_children,
            "to_amount_override": req.to_amount_override.map(|v| round_2dp(v).to_string()),
            "comment": clean_comment
        }),
    )
    .await?;

    if req.confirm_children {
        let child_ids = sqlx::query_scalar::<_, Uuid>(
            "SELECT id FROM operations
             WHERE parent_operation_id = $1
               AND status = 'pending'
               AND op_type <> 'security_deposit'
             FOR UPDATE",
        )
        .bind(id)
        .fetch_all(&mut *tx)
        .await?;

        for child_id in child_ids {
            sqlx::query(
                "UPDATE operations
                 SET status = 'completed',
                     confirmed_by = $2,
                     confirmed_at = now()
                 WHERE id = $1",
            )
            .bind(child_id)
            .bind(user.id)
            .execute(&mut *tx)
            .await?;

            insert_audit_event(
                &mut tx,
                child_id,
                user.id,
                AuditEventType::Confirmed,
                json!({ "parent_operation_id": id }),
            )
            .await?;
        }
    }

    tx.commit().await?;
    let dto = fetch_operation_dto(&state.pool, id).await?;
    state
        .notifications
        .emit(RealtimeEvent::operation_updated(dto.id));
    state
        .notifications
        .emit(RealtimeEvent::balance_changed(Some(dto.id)));
    let title = format!("Operación #{} confirmada", dto.folio);
    let body = format!(
        "{} ({}) confirmada por {}.",
        op_type_label_es(dto.op_type),
        format_legs_summary_es(&dto),
        user.display_name
    );
    notify_best_effort(state, user.id, dto.id, "op_confirmed", &title, &body).await;
    Ok(dto)
}

/// `POST /api/operations/{id}/settle-deposit`
pub async fn settle_deposit(
    state: &AppState,
    user: &AuthUser,
    id: Uuid,
    req: SettleDepositRequest,
) -> Result<OperationDto, AppError> {
    let mut tx = state.pool.begin().await?;
    let op = lock_operation(&mut tx, id).await?;

    if op.op_type != OpType::SecurityDeposit {
        return Err(AppError::Validation(
            "Solo las operaciones 'security_deposit' pueden liquidarse con /settle-deposit."
                .into(),
        ));
    }
    if op.status != OpStatus::Held {
        return Err(AppError::InvalidTransition(
            "El depósito debe estar en estado 'held' para liquidarse.".into(),
        ));
    }

    let custody_leg = sqlx::query_as::<_, LockedLegRow>(
        "SELECT id, account_id, leg_kind, amount, currency, affects_balance, note
         FROM operation_legs
         WHERE operation_id = $1
         LIMIT 1",
    )
    .bind(id)
    .fetch_optional(&mut *tx)
    .await?
    .ok_or_else(|| AppError::Internal("Depósito de garantía sin pata contable.".into()))?;

    let deposit_amount = round_2dp(custody_leg.amount);
    if deposit_amount <= Decimal::ZERO {
        return Err(AppError::Internal(
            "El depósito de garantía debe tener un monto positivo.".into(),
        ));
    }

    let damage_amount = round_2dp(req.damage_amount);
    if damage_amount < Decimal::ZERO || damage_amount > deposit_amount {
        return Err(AppError::Validation(format!(
            "damage_amount debe estar entre 0.00 y {}.",
            deposit_amount
        )));
    }
    let refund_amount = round_2dp(deposit_amount - damage_amount);

    let refund_account_id = match clean_opt_str(req.refund_account_code) {
        Some(code) => {
            let acc = fetch_active_account(&mut tx, &code).await?;
            if acc.currency != custody_leg.currency {
                return Err(AppError::Validation(
                    "La caja de devolución debe coincidir con la moneda del depósito.".into(),
                ));
            }
            acc.id
        }
        None => custody_leg.account_id,
    };

    let damage_reason = clean_opt_str(req.damage_reason);
    let mut meta_patch = Map::new();
    if let Some(ref reason) = damage_reason {
        meta_patch.insert("damage_reason".into(), Value::String(reason.clone()));
    }
    meta_patch.insert(
        "damage_amount".into(),
        Value::String(damage_amount.to_string()),
    );
    meta_patch.insert(
        "refund_amount".into(),
        Value::String(refund_amount.to_string()),
    );

    sqlx::query(
        "UPDATE operations
         SET status = 'completed',
             confirmed_by = $2,
             confirmed_at = now(),
             metadata = metadata || $3
         WHERE id = $1",
    )
    .bind(id)
    .bind(user.id)
    .bind(Value::Object(meta_patch))
    .execute(&mut *tx)
    .await?;

    let now = Utc::now();

    if refund_amount > Decimal::ZERO {
        let refund_id = Uuid::new_v4();
        let refund_op = NewOperation {
            id: refund_id,
            remittance_number: None,
            business_unit: BusinessUnit::Bitride,
            op_type: OpType::DepositRefund,
            status: OpStatus::Completed,
            effective_at: now,
            description: "Devolución de Depósito de Garantía".to_string(),
            comment: None,
            parent_operation_id: Some(id),
            reverses_operation_id: None,
            reference_fx_rate: None,
            effective_fx_rate: None,
            fx_pnl_usd: None,
            external_commission_usd: None,
            metadata: json!({}),
            idempotency_key: None,
            created_by: user.id,
            confirmed_by: Some(user.id),
            confirmed_at: Some(now),
        };

        insert_operation(&mut tx, &refund_op).await?;
        insert_leg(
            &mut tx,
            &NewLeg {
                operation_id: refund_id,
                account_id: refund_account_id,
                leg_kind: LegKind::Principal,
                amount: -refund_amount,
                currency: custody_leg.currency,
                affects_balance: true,
                note: None,
            },
        )
        .await?;
        insert_audit_event(
            &mut tx,
            refund_id,
            user.id,
            AuditEventType::Created,
            json!({
                "op_type": "deposit_refund",
                "parent_operation_id": id,
                "refund_amount": refund_amount.to_string()
            }),
        )
        .await?;
    }

    if damage_amount > Decimal::ZERO {
        let damage_id = Uuid::new_v4();
        let mut dmg_meta = Map::new();
        if let Some(ref reason) = damage_reason {
            dmg_meta.insert("damage_reason".into(), Value::String(reason.clone()));
        }

        let damage_op = NewOperation {
            id: damage_id,
            remittance_number: None,
            business_unit: BusinessUnit::Bitride,
            op_type: OpType::DamageCharge,
            status: OpStatus::Completed,
            effective_at: now,
            description: "Cobro de Seguro / Daños".to_string(),
            comment: damage_reason.clone(),
            parent_operation_id: Some(id),
            reverses_operation_id: None,
            reference_fx_rate: None,
            effective_fx_rate: None,
            fx_pnl_usd: None,
            external_commission_usd: None,
            metadata: Value::Object(dmg_meta),
            idempotency_key: None,
            created_by: user.id,
            confirmed_by: Some(user.id),
            confirmed_at: Some(now),
        };

        insert_operation(&mut tx, &damage_op).await?;
        insert_leg(
            &mut tx,
            &NewLeg {
                operation_id: damage_id,
                account_id: custody_leg.account_id,
                leg_kind: LegKind::RevenueRecognition,
                amount: damage_amount,
                currency: custody_leg.currency,
                affects_balance: false,
                note: damage_reason.as_deref(),
            },
        )
        .await?;
        insert_audit_event(
            &mut tx,
            damage_id,
            user.id,
            AuditEventType::Created,
            json!({
                "op_type": "damage_charge",
                "parent_operation_id": id,
                "damage_amount": damage_amount.to_string(),
                "damage_reason": damage_reason
            }),
        )
        .await?;
    }

    insert_audit_event(
        &mut tx,
        id,
        user.id,
        AuditEventType::Settled,
        json!({
            "deposit_amount": deposit_amount.to_string(),
            "damage_amount": damage_amount.to_string(),
            "refund_amount": refund_amount.to_string(),
            "damage_reason": damage_reason
        }),
    )
    .await?;

    tx.commit().await?;
    let dto = fetch_operation_dto(&state.pool, id).await?;
    state
        .notifications
        .emit(RealtimeEvent::operation_updated(dto.id));
    state
        .notifications
        .emit(RealtimeEvent::balance_changed(Some(dto.id)));
    let title = format!("Depósito #{} liquidado", dto.folio);
    let body = format!(
        "Depósito de garantía #{} liquidado por {} (daños: {} {}, devolución: {} {}).",
        dto.folio,
        user.display_name,
        damage_amount,
        currency_label_es(custody_leg.currency),
        refund_amount,
        currency_label_es(custody_leg.currency),
    );
    notify_best_effort(state, user.id, dto.id, "deposit_settled", &title, &body).await;
    Ok(dto)
}

/// `POST /api/operations/{id}/review`
pub async fn review_operation(
    state: &AppState,
    user: &AuthUser,
    id: Uuid,
) -> Result<OperationDto, AppError> {
    let mut tx = state.pool.begin().await?;
    let op = lock_operation(&mut tx, id).await?;

    if op.status != OpStatus::Completed {
        return Err(AppError::InvalidTransition(
            "Solo se pueden revisar operaciones en estado 'completed'.".into(),
        ));
    }
    if op.created_by == user.id {
        return Err(AppError::Validation(
            "No puedes auto-revisar una operación creada por ti.".into(),
        ));
    }
    if op.reviewed_by.is_some() {
        return Err(AppError::Conflict(
            "Esta operación ya fue marcada como revisada.".into(),
        ));
    }

    sqlx::query(
        "UPDATE operations
         SET reviewed_by = $2,
             reviewed_at = now()
         WHERE id = $1",
    )
    .bind(id)
    .bind(user.id)
    .execute(&mut *tx)
    .await?;

    insert_audit_event(
        &mut tx,
        id,
        user.id,
        AuditEventType::Reviewed,
        json!({}),
    )
    .await?;

    tx.commit().await?;
    fetch_operation_dto(&state.pool, id).await
}

/// `POST /api/operations/{id}/cancel`
pub async fn cancel_operation(
    state: &AppState,
    user: &AuthUser,
    id: Uuid,
    req: CancelOperationRequest,
) -> Result<OperationDto, AppError> {
    let reason = req.reason.trim().to_string();
    if reason.is_empty() {
        return Err(AppError::Validation(
            "El motivo de cancelación ('reason') es obligatorio.".into(),
        ));
    }

    let mut tx = state.pool.begin().await?;
    let op = lock_operation(&mut tx, id).await?;

    if user.role != UserRole::Admin && op.created_by != user.id {
        return Err(AppError::Forbidden(
            "Solo puedes cancelar operaciones creadas por ti.".into(),
        ));
    }

    if op.status != OpStatus::Pending && op.status != OpStatus::Held {
        return Err(AppError::InvalidTransition(
            "Solo se pueden cancelar operaciones en estado 'pending' o 'held'.".into(),
        ));
    }

    sqlx::query(
        "UPDATE operations
         SET status = 'cancelled',
             cancelled_by = $2,
             cancelled_at = now(),
             cancel_reason = $3
         WHERE id = $1",
    )
    .bind(id)
    .bind(user.id)
    .bind(&reason)
    .execute(&mut *tx)
    .await?;

    insert_audit_event(
        &mut tx,
        id,
        user.id,
        AuditEventType::Cancelled,
        json!({ "reason": reason }),
    )
    .await?;

    let child_ids = sqlx::query_scalar::<_, Uuid>(
        "SELECT id FROM operations
         WHERE parent_operation_id = $1 AND status = 'pending'
         FOR UPDATE",
    )
    .bind(id)
    .fetch_all(&mut *tx)
    .await?;

    for child_id in child_ids {
        sqlx::query(
            "UPDATE operations
             SET status = 'cancelled',
                 cancelled_by = $2,
                 cancelled_at = now(),
                 cancel_reason = $3
             WHERE id = $1",
        )
        .bind(child_id)
        .bind(user.id)
        .bind(&reason)
        .execute(&mut *tx)
        .await?;

        insert_audit_event(
            &mut tx,
            child_id,
            user.id,
            AuditEventType::Cancelled,
            json!({ "reason": reason, "parent_operation_id": id }),
        )
        .await?;
    }

    tx.commit().await?;
    let dto = fetch_operation_dto(&state.pool, id).await?;
    state
        .notifications
        .emit(RealtimeEvent::operation_updated(dto.id));
    state
        .notifications
        .emit(RealtimeEvent::balance_changed(Some(dto.id)));
    let title = format!("Operación #{} cancelada", dto.folio);
    let body = format!(
        "{} ({}) cancelada por {}. Motivo: {}",
        op_type_label_es(dto.op_type),
        format_legs_summary_es(&dto),
        user.display_name,
        reason
    );
    notify_best_effort(state, user.id, dto.id, "op_cancelled", &title, &body).await;
    Ok(dto)
}

/// `POST /api/operations/{id}/reverse` (admin only)
pub async fn reverse_operation(
    state: &AppState,
    user: &AuthUser,
    id: Uuid,
    req: ReverseOperationRequest,
) -> Result<OperationDto, AppError> {
    if user.role != UserRole::Admin {
        return Err(AppError::Forbidden(
            "Solo el administrador puede reversar operaciones.".into(),
        ));
    }

    let reason = req.reason.trim().to_string();
    if reason.is_empty() {
        return Err(AppError::Validation(
            "El motivo del reverso ('reason') es obligatorio.".into(),
        ));
    }

    let mut tx = state.pool.begin().await?;
    let orig = lock_operation(&mut tx, id).await?;

    if orig.status != OpStatus::Completed {
        return Err(AppError::InvalidTransition(
            "Solo se pueden reversar operaciones en estado 'completed'.".into(),
        ));
    }

    let already_reversed = sqlx::query_scalar::<_, bool>(
        "SELECT EXISTS(SELECT 1 FROM operations WHERE reverses_operation_id = $1)",
    )
    .bind(id)
    .fetch_one(&mut *tx)
    .await?;

    if already_reversed {
        return Err(AppError::Conflict(
            "Esta operación ya fue reversada anteriormente.".into(),
        ));
    }

    let orig_legs = sqlx::query_as::<_, LockedLegRow>(
        "SELECT id, account_id, leg_kind, amount, currency, affects_balance, note
         FROM operation_legs
         WHERE operation_id = $1
         ORDER BY id ASC",
    )
    .bind(id)
    .fetch_all(&mut *tx)
    .await?;

    if orig_legs.is_empty() {
        return Err(AppError::Internal(
            "La operación original no tiene patas contables para reversar.".into(),
        ));
    }

    let now = Utc::now();
    let reversal_id = Uuid::new_v4();
    let reversal_op = NewOperation {
        id: reversal_id,
        remittance_number: None,
        business_unit: orig.business_unit,
        op_type: OpType::Adjustment,
        status: OpStatus::Completed,
        effective_at: now,
        description: format!("Reverso folio #{} · {}", orig.folio, reason),
        comment: Some(reason.clone()),
        parent_operation_id: None,
        reverses_operation_id: Some(orig.id),
        reference_fx_rate: orig.reference_fx_rate,
        effective_fx_rate: None,
        fx_pnl_usd: orig.fx_pnl_usd.map(|v| -round_2dp(v)),
        external_commission_usd: None,
        metadata: json!({ "reason": reason, "reversed_folio": orig.folio }),
        idempotency_key: None,
        created_by: user.id,
        confirmed_by: Some(user.id),
        confirmed_at: Some(now),
    };

    if let Err(err) = insert_operation(&mut tx, &reversal_op).await {
        if is_unique_violation(&err, "idx_operations_unique_reversal") {
            return Err(AppError::Conflict(
                "Esta operación ya fue reversada anteriormente.".into(),
            ));
        }
        return Err(err.into());
    }

    for leg in orig_legs {
        insert_leg(
            &mut tx,
            &NewLeg {
                operation_id: reversal_id,
                account_id: leg.account_id,
                leg_kind: LegKind::Adjustment,
                amount: -leg.amount,
                currency: leg.currency,
                affects_balance: leg.affects_balance,
                note: leg.note.as_deref(),
            },
        )
        .await?;
    }

    insert_audit_event(
        &mut tx,
        reversal_id,
        user.id,
        AuditEventType::Created,
        json!({
            "op_type": "adjustment",
            "reverses_operation_id": orig.id,
            "reason": reason
        }),
    )
    .await?;

    insert_audit_event(
        &mut tx,
        orig.id,
        user.id,
        AuditEventType::Reversed,
        json!({
            "reversal_operation_id": reversal_id,
            "reason": reason
        }),
    )
    .await?;

    tx.commit().await?;
    let dto = fetch_operation_dto(&state.pool, reversal_id).await?;
    state
        .notifications
        .emit(RealtimeEvent::operation_created(dto.id));
    state
        .notifications
        .emit(RealtimeEvent::operation_updated(orig.id));
    state
        .notifications
        .emit(RealtimeEvent::balance_changed(Some(dto.id)));
    let title = format!("Operación #{} reversada", orig.folio);
    let body = format!(
        "Operación #{} reversada por {} mediante ajuste #{}. Motivo: {}",
        orig.folio, user.display_name, dto.folio, reason
    );
    notify_best_effort(state, user.id, orig.id, "op_reversed", &title, &body).await;
    Ok(dto)
}

/// `POST /api/operations/adjustment` (admin only)
pub async fn create_manual_adjustment(
    state: &AppState,
    user: &AuthUser,
    req: ManualAdjustmentRequest,
) -> Result<(bool, OperationDto), AppError> {
    if user.role != UserRole::Admin {
        return Err(AppError::Forbidden(
            "Solo el administrador puede registrar ajustes manuales.".into(),
        ));
    }

    if let Some(key) = req.idempotency_key {
        if let Some(existing) = find_by_idempotency_key(&state.pool, key).await? {
            return Ok((true, existing));
        }
    }

    let signed_amount = round_2dp(req.signed_amount);
    if signed_amount == Decimal::ZERO {
        return Err(AppError::Validation(
            "signed_amount debe ser distinto de cero.".into(),
        ));
    }

    let reason = req.reason.trim().to_string();
    if reason.is_empty() {
        return Err(AppError::Validation(
            "El motivo del ajuste ('reason') es obligatorio.".into(),
        ));
    }

    let mut tx = state.pool.begin().await?;

    if let Some(key) = req.idempotency_key {
        if let Some(existing_id) = sqlx::query_scalar::<_, Uuid>(
            "SELECT id FROM operations WHERE idempotency_key = $1",
        )
        .bind(key)
        .fetch_optional(&mut *tx)
        .await?
        {
            tx.rollback().await?;
            return Ok((true, fetch_operation_dto(&state.pool, existing_id).await?));
        }
    }

    let account = fetch_active_account(&mut tx, &req.account_code).await?;
    let now = Utc::now();
    let op_id = Uuid::new_v4();
    let comment = clean_opt_str(req.comment).or_else(|| Some(reason.clone()));

    let op = NewOperation {
        id: op_id,
        remittance_number: None,
        business_unit: req.business_unit,
        op_type: OpType::Adjustment,
        status: OpStatus::Completed,
        effective_at: req.effective_at.unwrap_or(now),
        description: format!("Ajuste manual · {} · {}", account.name, reason),
        comment,
        parent_operation_id: None,
        reverses_operation_id: None,
        reference_fx_rate: None,
        effective_fx_rate: None,
        fx_pnl_usd: None,
        external_commission_usd: None,
        metadata: json!({ "reason": reason }),
        idempotency_key: req.idempotency_key,
        created_by: user.id,
        confirmed_by: Some(user.id),
        confirmed_at: Some(now),
    };

    if let Err(err) = insert_operation(&mut tx, &op).await {
        if let Some(key) = req.idempotency_key {
            if is_unique_violation(&err, "operations_idempotency_key_key") {
                tx.rollback().await?;
                if let Some(dto) = find_by_idempotency_key(&state.pool, key).await? {
                    return Ok((true, dto));
                }
            }
        }
        return Err(err.into());
    }

    insert_leg(
        &mut tx,
        &NewLeg {
            operation_id: op_id,
            account_id: account.id,
            leg_kind: LegKind::Adjustment,
            amount: signed_amount,
            currency: account.currency,
            affects_balance: true,
            note: Some(&reason),
        },
    )
    .await?;

    insert_audit_event(
        &mut tx,
        op_id,
        user.id,
        AuditEventType::Created,
        json!({
            "op_type": "adjustment",
            "account_code": account.code,
            "signed_amount": signed_amount.to_string(),
            "reason": reason
        }),
    )
    .await?;

    tx.commit().await?;
    Ok((false, fetch_operation_dto(&state.pool, op_id).await?))
}

#[derive(sqlx::FromRow)]
struct OperationRow {
    id: Uuid,
    folio: i64,
    remittance_number: Option<i64>,
    business_unit: BusinessUnit,
    op_type: OpType,
    status: OpStatus,
    effective_at: DateTime<Utc>,
    description: String,
    comment: Option<String>,
    parent_operation_id: Option<Uuid>,
    reverses_operation_id: Option<Uuid>,
    reference_fx_rate: Option<Decimal>,
    effective_fx_rate: Option<Decimal>,
    fx_pnl_usd: Option<Decimal>,
    external_commission_usd: Option<Decimal>,
    metadata: Value,
    idempotency_key: Option<Uuid>,
    created_at: DateTime<Utc>,
    confirmed_at: Option<DateTime<Utc>>,
    reviewed_at: Option<DateTime<Utc>>,
    cancelled_at: Option<DateTime<Utc>>,
    cancel_reason: Option<String>,
    created_by_id: Uuid,
    created_by_name: String,
    created_by_role: UserRole,
    confirmed_by_id: Option<Uuid>,
    confirmed_by_name: Option<String>,
    confirmed_by_role: Option<UserRole>,
    reviewed_by_id: Option<Uuid>,
    reviewed_by_name: Option<String>,
    reviewed_by_role: Option<UserRole>,
    cancelled_by_id: Option<Uuid>,
    cancelled_by_name: Option<String>,
    cancelled_by_role: Option<UserRole>,
    attachments_count: i64,
    comments_count: i64,
}

#[derive(sqlx::FromRow)]
struct LegRow {
    id: Uuid,
    operation_id: Uuid,
    account_code: String,
    account_name: String,
    leg_kind: LegKind,
    amount: Decimal,
    currency: CurrencyCode,
    affects_balance: bool,
    note: Option<String>,
}

#[derive(sqlx::FromRow)]
struct ChildSummaryRow {
    parent_operation_id: Uuid,
    id: Uuid,
    folio: i64,
    op_type: OpType,
    status: OpStatus,
    amount: Decimal,
    currency: CurrencyCode,
    account_code: String,
}

const OPERATION_SELECT_SQL: &str = "
SELECT o.id, o.folio, o.remittance_number, o.business_unit, o.op_type, o.status, o.effective_at,
       o.description, o.comment, o.parent_operation_id, o.reverses_operation_id,
       o.reference_fx_rate, o.effective_fx_rate, o.fx_pnl_usd, o.external_commission_usd,
       o.metadata, o.idempotency_key, o.created_at, o.confirmed_at, o.reviewed_at,
       o.cancelled_at, o.cancel_reason,
       uc.id AS created_by_id, uc.display_name AS created_by_name, uc.role AS created_by_role,
       uconf.id AS confirmed_by_id, uconf.display_name AS confirmed_by_name, uconf.role AS confirmed_by_role,
       urev.id AS reviewed_by_id, urev.display_name AS reviewed_by_name, urev.role AS reviewed_by_role,
       ucan.id AS cancelled_by_id, ucan.display_name AS cancelled_by_name, ucan.role AS cancelled_by_role,
       (SELECT COUNT(*) FROM attachments att WHERE att.operation_id = o.id) AS attachments_count,
       (SELECT COUNT(*) FROM operation_comments cm WHERE cm.operation_id = o.id) AS comments_count
FROM operations o
JOIN users uc ON uc.id = o.created_by
LEFT JOIN users uconf ON uconf.id = o.confirmed_by
LEFT JOIN users urev ON urev.id = o.reviewed_by
LEFT JOIN users ucan ON ucan.id = o.cancelled_by
";

fn opt_user_ref(
    id: Option<Uuid>,
    display_name: Option<String>,
    role: Option<UserRole>,
) -> Option<UserRef> {
    match (id, display_name, role) {
        (Some(id), Some(display_name), Some(role)) => Some(UserRef {
            id,
            display_name,
            role,
        }),
        _ => None,
    }
}

async fn hydrate_operations(
    pool: &PgPool,
    rows: Vec<OperationRow>,
) -> Result<Vec<OperationDto>, AppError> {
    if rows.is_empty() {
        return Ok(Vec::new());
    }

    let op_ids: Vec<Uuid> = rows.iter().map(|r| r.id).collect();

    let leg_rows = sqlx::query_as::<_, LegRow>(
        "SELECT l.id, l.operation_id, a.code AS account_code, a.name AS account_name,
                l.leg_kind, l.amount, l.currency, l.affects_balance, l.note
         FROM operation_legs l
         JOIN accounts a ON a.id = l.account_id
         WHERE l.operation_id = ANY($1)
         ORDER BY CASE l.leg_kind
                      WHEN 'swap_out' THEN 0
                      WHEN 'swap_in' THEN 1
                      ELSE 2
                  END,
                  l.id ASC",
    )
    .bind(&op_ids)
    .fetch_all(pool)
    .await?;

    let mut legs_map: HashMap<Uuid, Vec<OperationLegDto>> = HashMap::new();
    for lr in leg_rows {
        legs_map
            .entry(lr.operation_id)
            .or_default()
            .push(OperationLegDto {
                id: lr.id,
                account_code: lr.account_code,
                account_name: lr.account_name,
                leg_kind: lr.leg_kind,
                amount: round_2dp(lr.amount),
                currency: lr.currency,
                affects_balance: lr.affects_balance,
                note: lr.note,
            });
    }

    let child_rows = sqlx::query_as::<_, ChildSummaryRow>(
        "SELECT c.parent_operation_id,
                c.id,
                c.folio,
                c.op_type,
                c.status,
                COALESCE(l.amount, 0)::NUMERIC(14,2) AS amount,
                COALESCE(l.currency, 'USD'::currency_code) AS currency,
                COALESCE(a.code, '') AS account_code
         FROM operations c
         LEFT JOIN LATERAL (
             SELECT ol.amount, ol.currency, ol.account_id
             FROM operation_legs ol
             WHERE ol.operation_id = c.id
             ORDER BY ol.id ASC
             LIMIT 1
         ) l ON TRUE
         LEFT JOIN accounts a ON a.id = l.account_id
         WHERE c.parent_operation_id = ANY($1)
         ORDER BY c.folio ASC",
    )
    .bind(&op_ids)
    .fetch_all(pool)
    .await?;

    let mut children_map: HashMap<Uuid, Vec<ChildOperationSummary>> = HashMap::new();
    for cr in child_rows {
        children_map
            .entry(cr.parent_operation_id)
            .or_default()
            .push(ChildOperationSummary {
                id: cr.id,
                folio: cr.folio,
                op_type: cr.op_type,
                status: cr.status,
                amount: round_2dp(cr.amount),
                currency: cr.currency,
                account_code: cr.account_code,
            });
    }

    let result = rows
        .into_iter()
        .map(|r| OperationDto {
            id: r.id,
            folio: r.folio,
            remittance_number: r.remittance_number,
            business_unit: r.business_unit,
            op_type: r.op_type,
            status: r.status,
            effective_at: r.effective_at,
            description: r.description,
            comment: r.comment,
            parent_operation_id: r.parent_operation_id,
            reverses_operation_id: r.reverses_operation_id,
            reference_fx_rate: r.reference_fx_rate.map(round_4dp),
            effective_fx_rate: r.effective_fx_rate.map(round_4dp),
            fx_pnl_usd: r.fx_pnl_usd.map(round_2dp),
            external_commission_usd: r.external_commission_usd.map(round_2dp),
            metadata: r.metadata,
            idempotency_key: r.idempotency_key,
            legs: legs_map.remove(&r.id).unwrap_or_default(),
            children_summary: children_map.remove(&r.id).unwrap_or_default(),
            attachments_count: r.attachments_count,
            comments_count: r.comments_count,
            created_by: UserRef {
                id: r.created_by_id,
                display_name: r.created_by_name,
                role: r.created_by_role,
            },
            created_at: r.created_at,
            confirmed_by: opt_user_ref(r.confirmed_by_id, r.confirmed_by_name, r.confirmed_by_role),
            confirmed_at: r.confirmed_at,
            reviewed_by: opt_user_ref(r.reviewed_by_id, r.reviewed_by_name, r.reviewed_by_role),
            reviewed_at: r.reviewed_at,
            cancelled_by: opt_user_ref(r.cancelled_by_id, r.cancelled_by_name, r.cancelled_by_role),
            cancelled_at: r.cancelled_at,
            cancel_reason: r.cancel_reason,
        })
        .collect();

    Ok(result)
}

pub async fn fetch_operation_dto(pool: &PgPool, id: Uuid) -> Result<OperationDto, AppError> {
    let sql = format!("{OPERATION_SELECT_SQL} WHERE o.id = $1");
    let row = sqlx::query_as::<_, OperationRow>(&sql)
        .bind(id)
        .fetch_optional(pool)
        .await?
        .ok_or_else(|| AppError::NotFound("Operación no encontrada.".into()))?;

    let mut list = hydrate_operations(pool, vec![row]).await?;
    Ok(list.remove(0))
}

#[derive(sqlx::FromRow)]
struct AttachmentRow {
    id: Uuid,
    operation_id: Uuid,
    original_name: String,
    mime_type: String,
    size_bytes: i64,
    sha256: String,
    caption: Option<String>,
    created_at: DateTime<Utc>,
    user_id: Uuid,
    display_name: String,
    role: UserRole,
}

#[derive(sqlx::FromRow)]
struct CommentRow {
    id: Uuid,
    operation_id: Uuid,
    body: String,
    created_at: DateTime<Utc>,
    user_id: Uuid,
    display_name: String,
    role: UserRole,
}

#[derive(sqlx::FromRow)]
struct AuditEventRow {
    id: i64,
    operation_id: Uuid,
    event_type: AuditEventType,
    payload: Value,
    created_at: DateTime<Utc>,
    user_id: Uuid,
    display_name: String,
    role: UserRole,
}

/// `GET /api/operations/{id}`
pub async fn get_operation_detail(
    pool: &PgPool,
    id: Uuid,
) -> Result<OperationDetailDto, AppError> {
    let operation = fetch_operation_dto(pool, id).await?;

    let child_sql = format!(
        "{OPERATION_SELECT_SQL} WHERE o.parent_operation_id = $1 ORDER BY o.folio ASC"
    );
    let child_rows = sqlx::query_as::<_, OperationRow>(&child_sql)
        .bind(id)
        .fetch_all(pool)
        .await?;
    let children = hydrate_operations(pool, child_rows).await?;

    let attachment_rows = sqlx::query_as::<_, AttachmentRow>(
        "SELECT att.id, att.operation_id, att.original_name, att.mime_type,
                att.size_bytes, att.sha256, att.caption, att.created_at,
                u.id AS user_id, u.display_name, u.role
         FROM attachments att
         JOIN users u ON u.id = att.uploaded_by
         WHERE att.operation_id = $1
         ORDER BY att.created_at ASC",
    )
    .bind(id)
    .fetch_all(pool)
    .await?;

    let attachments = attachment_rows
        .into_iter()
        .map(|r| AttachmentDto {
            id: r.id,
            operation_id: r.operation_id,
            uploaded_by: UserRef {
                id: r.user_id,
                display_name: r.display_name,
                role: r.role,
            },
            original_name: r.original_name,
            mime_type: r.mime_type,
            size_bytes: r.size_bytes,
            sha256: r.sha256,
            caption: r.caption,
            created_at: r.created_at,
        })
        .collect();

    let comment_rows = sqlx::query_as::<_, CommentRow>(
        "SELECT cm.id, cm.operation_id, cm.body, cm.created_at,
                u.id AS user_id, u.display_name, u.role
         FROM operation_comments cm
         JOIN users u ON u.id = cm.author_id
         WHERE cm.operation_id = $1
         ORDER BY cm.created_at ASC",
    )
    .bind(id)
    .fetch_all(pool)
    .await?;

    let comments = comment_rows
        .into_iter()
        .map(|r| CommentDto {
            id: r.id,
            operation_id: r.operation_id,
            author: UserRef {
                id: r.user_id,
                display_name: r.display_name,
                role: r.role,
            },
            body: r.body,
            created_at: r.created_at,
        })
        .collect();

    let audit_rows = sqlx::query_as::<_, AuditEventRow>(
        "SELECT ae.id, ae.operation_id, ae.event_type, ae.payload, ae.created_at,
                u.id AS user_id, u.display_name, u.role
         FROM audit_events ae
         JOIN users u ON u.id = ae.actor_id
         WHERE ae.operation_id = $1
         ORDER BY ae.created_at ASC, ae.id ASC",
    )
    .bind(id)
    .fetch_all(pool)
    .await?;

    let audit_events = audit_rows
        .into_iter()
        .map(|r| AuditEventDto {
            id: r.id,
            operation_id: r.operation_id,
            actor: UserRef {
                id: r.user_id,
                display_name: r.display_name,
                role: r.role,
            },
            event_type: r.event_type,
            payload: r.payload,
            created_at: r.created_at,
        })
        .collect();

    Ok(OperationDetailDto {
        operation,
        attachments,
        comments,
        children,
        audit_events,
    })
}

struct ParsedListFilters {
    statuses: Vec<OpStatus>,
    account_code: Option<String>,
    business_unit: Option<BusinessUnit>,
    op_types: Vec<OpType>,
    unreviewed_only: bool,
    missing_proof_only: bool,
    exclude_linked_children: bool,
    from: Option<DateTime<Utc>>,
    to: Option<DateTime<Utc>>,
    q_pattern: Option<String>,
    current_user_id: Uuid,
    limit: i64,
    offset: i64,
}

fn parse_csv_param<T>(
    raw: Option<&str>,
    parser: fn(&str) -> Result<T, AppError>,
) -> Result<Vec<T>, AppError> {
    let Some(s) = raw.map(str::trim).filter(|s| !s.is_empty()) else {
        return Ok(Vec::new());
    };
    let mut out = Vec::new();
    for part in s.split(',') {
        let p = part.trim();
        if !p.is_empty() {
            out.push(parser(p)?);
        }
    }
    Ok(out)
}

fn push_list_filters<'a>(qb: &mut QueryBuilder<'a, Postgres>, f: &'a ParsedListFilters) {
    if !f.statuses.is_empty() {
        qb.push(" AND o.status IN (");
        let mut sep = qb.separated(", ");
        for st in &f.statuses {
            sep.push_bind(*st);
        }
        qb.push(")");
    }

    if let Some(ref account_code) = f.account_code {
        qb.push(
            " AND EXISTS (
                SELECT 1
                FROM operation_legs fl
                JOIN accounts fa ON fa.id = fl.account_id
                WHERE fl.operation_id = o.id AND fa.code = ",
        );
        qb.push_bind(account_code.as_str());
        qb.push(")");
    }

    if let Some(bu) = f.business_unit {
        qb.push(" AND o.business_unit = ");
        qb.push_bind(bu);
    }

    if !f.op_types.is_empty() {
        qb.push(" AND o.op_type IN (");
        let mut sep = qb.separated(", ");
        for ot in &f.op_types {
            sep.push_bind(*ot);
        }
        qb.push(")");
    }

    if f.unreviewed_only {
        qb.push(" AND o.status = 'completed' AND o.reviewed_by IS NULL AND o.created_by <> ");
        qb.push_bind(f.current_user_id);
    }

    if f.missing_proof_only {
        qb.push(
            " AND o.status = 'completed'
              AND o.op_type IN ('remittance', 'partner_delivery_fee')
              AND NOT EXISTS (SELECT 1 FROM attachments att WHERE att.operation_id = o.id)",
        );
    }

    if f.exclude_linked_children {
        qb.push(
            " AND NOT (o.parent_operation_id IS NOT NULL AND o.op_type = 'partner_delivery_fee' AND o.status = 'pending')",
        );
    }

    if let Some(from) = f.from {
        qb.push(" AND o.effective_at >= ");
        qb.push_bind(from);
    }

    if let Some(to) = f.to {
        qb.push(" AND o.effective_at <= ");
        qb.push_bind(to);
    }

    if let Some(ref pat) = f.q_pattern {
        qb.push(" AND (CAST(o.folio AS TEXT) ILIKE ");
        qb.push_bind(pat.as_str());
        qb.push(" OR o.description ILIKE ");
        qb.push_bind(pat.as_str());
        qb.push(" OR COALESCE(o.comment, '') ILIKE ");
        qb.push_bind(pat.as_str());
        qb.push(" OR o.metadata::text ILIKE ");
        qb.push_bind(pat.as_str());
        qb.push(")");
    }
}

/// `GET /api/operations`
pub async fn list_operations(
    pool: &PgPool,
    user: &AuthUser,
    query: ListOperationsQuery,
) -> Result<OperationListResponse, AppError> {
    let statuses = parse_csv_param(query.status.as_deref(), OpStatus::parse_str)?;
    let op_types = parse_csv_param(query.op_type.as_deref(), OpType::parse_str)?;
    let business_unit = match clean_opt_str(query.business_unit) {
        Some(s) => Some(BusinessUnit::parse_str(&s)?),
        None => None,
    };

    let filters = ParsedListFilters {
        statuses,
        account_code: clean_opt_str(query.account_code),
        business_unit,
        op_types,
        unreviewed_only: query.unreviewed_only.unwrap_or(false),
        missing_proof_only: query.missing_proof_only.unwrap_or(false),
        exclude_linked_children: query.exclude_linked_children.unwrap_or(false),
        from: query.from,
        to: query.to,
        q_pattern: clean_opt_str(query.q).map(|q| format!("%{q}%")),
        current_user_id: user.id,
        limit: query.limit.unwrap_or(30).clamp(1, 100),
        offset: query.offset.unwrap_or(0).max(0),
    };

    let mut count_qb = QueryBuilder::<Postgres>::new(
        "SELECT COUNT(*) FROM operations o WHERE 1=1",
    );
    push_list_filters(&mut count_qb, &filters);
    let total: i64 = count_qb.build_query_scalar().fetch_one(pool).await?;

    let mut list_qb = QueryBuilder::<Postgres>::new(OPERATION_SELECT_SQL);
    list_qb.push(" WHERE 1=1");
    push_list_filters(&mut list_qb, &filters);
    list_qb.push(" ORDER BY o.effective_at DESC, o.folio DESC LIMIT ");
    list_qb.push_bind(filters.limit);
    list_qb.push(" OFFSET ");
    list_qb.push_bind(filters.offset);

    let rows: Vec<OperationRow> = list_qb.build_query_as().fetch_all(pool).await?;
    let items = hydrate_operations(pool, rows).await?;

    Ok(OperationListResponse { items, total })
}

fn currency_label_es(currency: CurrencyCode) -> &'static str {
    match currency {
        CurrencyCode::Usd => "USD",
        CurrencyCode::Cup => "CUP",
    }
}

fn op_type_label_es(op_type: OpType) -> &'static str {
    match op_type {
        OpType::Remittance => "Remesa",
        OpType::PartnerDeliveryFee => "Mensajería socio",
        OpType::Funding => "Fondeo",
        OpType::MotoRentalMn => "Renta semanal MN",
        OpType::PartnerCommission => "Pago % Admin. de negocio",
        OpType::MotoRentalForeign => "Alquiler a extranjeros",
        OpType::SecurityDeposit => "Depósito de garantía",
        OpType::DepositRefund => "Devolución de garantía",
        OpType::DamageCharge => "Cobro de seguro / daños",
        OpType::Swap => "Cambio entre cajas",
        OpType::Maintenance => "Mantenimiento",
        OpType::Investment => "Inversión",
        OpType::MotoPurchase => "Compra de moto",
        OpType::MotoSale => "Venta de moto",
        OpType::GenericIncome => "Ingreso genérico",
        OpType::GenericExpense => "Egreso genérico",
        OpType::Adjustment => "Ajuste / reverso",
    }
}

fn format_legs_summary_es(dto: &OperationDto) -> String {
    if dto.op_type == OpType::Swap && dto.legs.len() >= 2 {
        let out_leg = dto
            .legs
            .iter()
            .find(|l| l.leg_kind == LegKind::SwapOut)
            .unwrap_or(&dto.legs[0]);
        let in_leg = dto
            .legs
            .iter()
            .find(|l| l.leg_kind == LegKind::SwapIn)
            .unwrap_or(&dto.legs[1]);
        return format!(
            "{} {} ({}) → {} {} ({})",
            out_leg.amount.abs(),
            currency_label_es(out_leg.currency),
            out_leg.account_name,
            in_leg.amount.abs(),
            currency_label_es(in_leg.currency),
            in_leg.account_name
        );
    }

    if dto.legs.len() > 1 {
        return dto
            .legs
            .iter()
            .map(|leg| {
                format!(
                    "{} {} ({})",
                    leg.amount.abs(),
                    currency_label_es(leg.currency),
                    leg.account_name
                )
            })
            .collect::<Vec<_>>()
            .join(" + ");
    }

    match dto.legs.first() {
        Some(leg) => format!(
            "{} {} en {}",
            leg.amount.abs(),
            currency_label_es(leg.currency),
            leg.account_name
        ),
        None => dto.description.clone(),
    }
}

async fn notify_best_effort(
    state: &AppState,
    actor_id: Uuid,
    operation_id: Uuid,
    kind: &str,
    title: &str,
    body: &str,
) {
    if let Err(err) = state
        .notifications
        .notify_other_users(&state.pool, actor_id, Some(operation_id), kind, title, body)
        .await
    {
        tracing::warn!(
            operation_id = %operation_id,
            kind,
            error = %err,
            "no se pudo registrar o enviar la notificación"
        );
    }
}

async fn notify_operation_created(state: &AppState, user: &AuthUser, dto: &OperationDto) {
    let (kind, title) = match dto.op_type {
        OpType::Remittance => (
            "remittance_pending",
            format!("Nueva remesa pendiente #{}", dto.folio),
        ),
        OpType::Funding => (
            "funding_pending",
            format!("Nuevo fondeo en camino #{}", dto.folio),
        ),
        OpType::MotoRentalMn => (
            if dto.status == OpStatus::Pending {
                "op_pending"
            } else {
                "op_created"
            },
            format!("Nueva renta semanal MN #{}", dto.folio),
        ),
        OpType::MotoRentalForeign => (
            if dto.status == OpStatus::Pending {
                "op_pending"
            } else {
                "op_created"
            },
            format!("Nuevo alquiler a extranjeros #{}", dto.folio),
        ),
        OpType::Swap => (
            if dto.status == OpStatus::Pending {
                "op_pending"
            } else {
                "op_created"
            },
            format!("Nuevo cambio entre cajas #{}", dto.folio),
        ),
        OpType::Maintenance => ("op_created", format!("Nuevo mantenimiento #{}", dto.folio)),
        OpType::Investment => ("op_created", format!("Nueva inversión #{}", dto.folio)),
        OpType::MotoPurchase => ("op_created", format!("Nueva compra de moto #{}", dto.folio)),
        OpType::MotoSale => ("op_created", format!("Nueva venta de moto #{}", dto.folio)),
        OpType::GenericIncome => ("op_created", format!("Nuevo ingreso #{}", dto.folio)),
        OpType::GenericExpense => ("op_created", format!("Nuevo egreso #{}", dto.folio)),
        OpType::PartnerDeliveryFee => (
            "op_created",
            format!("Nueva mensajería socio #{}", dto.folio),
        ),
        OpType::PartnerCommission => (
            "op_created",
            format!("Nuevo pago % Admin. de negocio #{}", dto.folio),
        ),
        OpType::SecurityDeposit => (
            "op_created",
            format!("Nuevo depósito de garantía #{}", dto.folio),
        ),
        OpType::DepositRefund => (
            "op_created",
            format!("Nueva devolución de garantía #{}", dto.folio),
        ),
        OpType::DamageCharge => ("op_created", format!("Nuevo cobro de daños #{}", dto.folio)),
        OpType::Adjustment => ("op_created", format!("Nuevo ajuste #{}", dto.folio)),
    };

    let status_suffix = match dto.status {
        OpStatus::Pending => " (pendiente de confirmación)",
        OpStatus::Held => " (en custodia)",
        OpStatus::Completed => "",
        OpStatus::Cancelled => " (cancelada)",
    };

    let body = format!(
        "{} · {} · Registrada por {}{}.",
        op_type_label_es(dto.op_type),
        format_legs_summary_es(dto),
        user.display_name,
        status_suffix
    );

    notify_best_effort(state, user.id, dto.id, kind, &title, &body).await;
}
