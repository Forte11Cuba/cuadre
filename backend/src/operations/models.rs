use chrono::{DateTime, Utc};
use rust_decimal::Decimal;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use uuid::Uuid;

use crate::{auth::UserRole, error::AppError, CurrencyCode};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, sqlx::Type)]
#[sqlx(type_name = "business_unit", rename_all = "snake_case")]
#[serde(rename_all = "snake_case")]
pub enum BusinessUnit {
    Bitride,
    ForteEnvios,
    Treasury,
    General,
}

impl BusinessUnit {
    pub fn parse_str(s: &str) -> Result<Self, AppError> {
        match s.trim() {
            "bitride" => Ok(Self::Bitride),
            "forte_envios" => Ok(Self::ForteEnvios),
            "treasury" => Ok(Self::Treasury),
            "general" => Ok(Self::General),
            other => Err(AppError::Validation(format!(
                "business_unit inválido: '{other}'."
            ))),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, sqlx::Type)]
#[sqlx(type_name = "op_status", rename_all = "snake_case")]
#[serde(rename_all = "snake_case")]
pub enum OpStatus {
    Pending,
    Held,
    Completed,
    Cancelled,
}

impl OpStatus {
    pub fn parse_str(s: &str) -> Result<Self, AppError> {
        match s.trim() {
            "pending" => Ok(Self::Pending),
            "held" => Ok(Self::Held),
            "completed" => Ok(Self::Completed),
            "cancelled" => Ok(Self::Cancelled),
            other => Err(AppError::Validation(format!(
                "status inválido: '{other}'."
            ))),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, sqlx::Type)]
#[sqlx(type_name = "op_type", rename_all = "snake_case")]
#[serde(rename_all = "snake_case")]
pub enum OpType {
    Remittance,
    PartnerDeliveryFee,
    Funding,
    MotoRentalMn,
    PartnerCommission,
    MotoRentalForeign,
    SecurityDeposit,
    DepositRefund,
    DamageCharge,
    Swap,
    Maintenance,
    Investment,
    MotoPurchase,
    MotoSale,
    GenericIncome,
    GenericExpense,
    Adjustment,
}

impl OpType {
    pub fn parse_str(s: &str) -> Result<Self, AppError> {
        match s.trim() {
            "remittance" => Ok(Self::Remittance),
            "partner_delivery_fee" => Ok(Self::PartnerDeliveryFee),
            "funding" => Ok(Self::Funding),
            "moto_rental_mn" => Ok(Self::MotoRentalMn),
            "partner_commission" => Ok(Self::PartnerCommission),
            "moto_rental_foreign" => Ok(Self::MotoRentalForeign),
            "security_deposit" => Ok(Self::SecurityDeposit),
            "deposit_refund" => Ok(Self::DepositRefund),
            "damage_charge" => Ok(Self::DamageCharge),
            "swap" => Ok(Self::Swap),
            "maintenance" => Ok(Self::Maintenance),
            "investment" => Ok(Self::Investment),
            "moto_purchase" => Ok(Self::MotoPurchase),
            "moto_sale" => Ok(Self::MotoSale),
            "generic_income" => Ok(Self::GenericIncome),
            "generic_expense" => Ok(Self::GenericExpense),
            "adjustment" => Ok(Self::Adjustment),
            other => Err(AppError::Validation(format!(
                "op_type inválido: '{other}'."
            ))),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, sqlx::Type)]
#[sqlx(type_name = "leg_kind", rename_all = "snake_case")]
#[serde(rename_all = "snake_case")]
pub enum LegKind {
    Principal,
    SwapOut,
    SwapIn,
    Custody,
    RevenueRecognition,
    Adjustment,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, sqlx::Type)]
#[sqlx(type_name = "audit_event_type", rename_all = "snake_case")]
#[serde(rename_all = "snake_case")]
pub enum AuditEventType {
    Created,
    MovedToHeld,
    Confirmed,
    Settled,
    Reviewed,
    Cancelled,
    Reversed,
    AttachmentAdded,
    CommentAdded,
}

#[derive(Debug, Clone, Deserialize)]
pub struct DeliveryFeeInput {
    pub enabled: bool,
    pub account_code: Option<String>,
    pub amount: Option<Decimal>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct PartnerCommissionInput {
    pub enabled: bool,
    pub pct: Option<Decimal>,
    pub amount: Option<Decimal>,
    pub account_code: Option<String>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct SecurityDepositInput {
    pub enabled: bool,
    pub account_code: Option<String>,
    pub amount: Option<Decimal>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct RemittanceSecondPayout {
    pub account_code: String,
    pub amount: Decimal,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(tag = "op_type", rename_all = "snake_case")]
#[allow(clippy::large_enum_variant)]
pub enum CreateOperationRequest {
    Remittance {
        idempotency_key: Option<Uuid>,
        account_code: String,
        amount: Decimal,
        municipality: Option<String>,
        recipient: Option<String>,
        recipient_phone: Option<String>,
        client_id: Option<Uuid>,
        client_name: Option<String>,
        client_phone: Option<String>,
        recipient_id: Option<Uuid>,
        delivery_address: Option<String>,
        delivery_notes: Option<String>,
        delivery_mode: Option<String>,
        external_commission_usd: Option<Decimal>,
        comment: Option<String>,
        effective_at: Option<DateTime<Utc>>,
        delivery_fee: Option<DeliveryFeeInput>,
        #[serde(default)]
        second_payout: Option<RemittanceSecondPayout>,
    },
    Funding {
        idempotency_key: Option<Uuid>,
        account_code: String,
        amount: Decimal,
        comment: Option<String>,
        effective_at: Option<DateTime<Utc>>,
    },
    MotoRentalMn {
        idempotency_key: Option<Uuid>,
        account_code: String,
        amount: Decimal,
        status: Option<OpStatus>,
        comment: Option<String>,
        effective_at: Option<DateTime<Utc>>,
        partner_commission: Option<PartnerCommissionInput>,
    },
    MotoRentalForeign {
        idempotency_key: Option<Uuid>,
        account_code: String,
        amount: Decimal,
        status: Option<OpStatus>,
        comment: Option<String>,
        effective_at: Option<DateTime<Utc>>,
        security_deposit: Option<SecurityDepositInput>,
    },
    Swap {
        idempotency_key: Option<Uuid>,
        from_account_code: String,
        from_amount: Decimal,
        to_account_code: String,
        to_amount: Decimal,
        status: Option<OpStatus>,
        comment: Option<String>,
        effective_at: Option<DateTime<Utc>>,
    },
    Maintenance {
        idempotency_key: Option<Uuid>,
        account_code: String,
        amount: Decimal,
        status: Option<OpStatus>,
        comment: Option<String>,
        effective_at: Option<DateTime<Utc>>,
    },
    Investment {
        idempotency_key: Option<Uuid>,
        account_code: String,
        amount: Decimal,
        status: Option<OpStatus>,
        comment: Option<String>,
        effective_at: Option<DateTime<Utc>>,
    },
    MotoPurchase {
        idempotency_key: Option<Uuid>,
        account_code: String,
        amount: Decimal,
        status: Option<OpStatus>,
        comment: Option<String>,
        effective_at: Option<DateTime<Utc>>,
    },
    MotoSale {
        idempotency_key: Option<Uuid>,
        account_code: String,
        amount: Decimal,
        status: Option<OpStatus>,
        comment: Option<String>,
        effective_at: Option<DateTime<Utc>>,
    },
    GenericIncome {
        idempotency_key: Option<Uuid>,
        business_unit: BusinessUnit,
        account_code: String,
        amount: Decimal,
        status: Option<OpStatus>,
        label: Option<String>,
        comment: Option<String>,
        effective_at: Option<DateTime<Utc>>,
    },
    GenericExpense {
        idempotency_key: Option<Uuid>,
        business_unit: BusinessUnit,
        account_code: String,
        amount: Decimal,
        status: Option<OpStatus>,
        label: Option<String>,
        comment: Option<String>,
        effective_at: Option<DateTime<Utc>>,
    },
    PartnerDeliveryFee {
        idempotency_key: Option<Uuid>,
        account_code: String,
        amount: Decimal,
        status: Option<OpStatus>,
        parent_operation_id: Option<Uuid>,
        municipality: Option<String>,
        comment: Option<String>,
        effective_at: Option<DateTime<Utc>>,
    },
    PartnerCommission {
        idempotency_key: Option<Uuid>,
        account_code: String,
        amount: Decimal,
        status: Option<OpStatus>,
        parent_operation_id: Option<Uuid>,
        pct: Option<Decimal>,
        comment: Option<String>,
        effective_at: Option<DateTime<Utc>>,
    },
    SecurityDeposit {
        idempotency_key: Option<Uuid>,
        account_code: String,
        amount: Decimal,
        status: Option<OpStatus>,
        parent_operation_id: Option<Uuid>,
        comment: Option<String>,
        effective_at: Option<DateTime<Utc>>,
    },
}

fn default_true() -> bool {
    true
}

#[derive(Debug, Clone, Deserialize)]
pub struct ConfirmOperationRequest {
    #[serde(default = "default_true")]
    pub confirm_children: bool,
    pub to_amount_override: Option<Decimal>,
    pub comment: Option<String>,
}

impl Default for ConfirmOperationRequest {
    fn default() -> Self {
        Self {
            confirm_children: true,
            to_amount_override: None,
            comment: None,
        }
    }
}

#[derive(Debug, Clone, Deserialize)]
pub struct SettleDepositRequest {
    pub damage_amount: Decimal,
    pub refund_account_code: Option<String>,
    pub damage_reason: Option<String>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct CancelOperationRequest {
    pub reason: String,
}

#[derive(Debug, Clone, Deserialize)]
pub struct ReverseOperationRequest {
    pub reason: String,
}

#[derive(Debug, Clone, Deserialize)]
pub struct ManualAdjustmentRequest {
    pub idempotency_key: Option<Uuid>,
    pub account_code: String,
    pub signed_amount: Decimal,
    pub business_unit: BusinessUnit,
    pub reason: String,
    pub comment: Option<String>,
    pub effective_at: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, Default, Deserialize)]
pub struct ListOperationsQuery {
    pub status: Option<String>,
    pub account_code: Option<String>,
    pub business_unit: Option<String>,
    pub op_type: Option<String>,
    pub unreviewed_only: Option<bool>,
    pub missing_proof_only: Option<bool>,
    pub exclude_linked_children: Option<bool>,
    pub from: Option<DateTime<Utc>>,
    pub to: Option<DateTime<Utc>>,
    pub q: Option<String>,
    pub limit: Option<i64>,
    pub offset: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UserRef {
    pub id: Uuid,
    pub display_name: String,
    pub role: UserRole,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OperationLegDto {
    pub id: Uuid,
    pub account_code: String,
    pub account_name: String,
    pub leg_kind: LegKind,
    pub amount: Decimal,
    pub currency: CurrencyCode,
    pub affects_balance: bool,
    pub note: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ChildOperationSummary {
    pub id: Uuid,
    pub folio: i64,
    pub op_type: OpType,
    pub status: OpStatus,
    pub amount: Decimal,
    pub currency: CurrencyCode,
    pub account_code: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OperationDto {
    pub id: Uuid,
    pub folio: i64,
    pub remittance_number: Option<i64>,
    pub business_unit: BusinessUnit,
    pub op_type: OpType,
    pub status: OpStatus,
    pub effective_at: DateTime<Utc>,
    pub description: String,
    pub comment: Option<String>,
    pub parent_operation_id: Option<Uuid>,
    pub reverses_operation_id: Option<Uuid>,
    pub reference_fx_rate: Option<Decimal>,
    pub effective_fx_rate: Option<Decimal>,
    pub fx_pnl_usd: Option<Decimal>,
    pub external_commission_usd: Option<Decimal>,
    pub metadata: Value,
    pub idempotency_key: Option<Uuid>,
    pub legs: Vec<OperationLegDto>,
    pub children_summary: Vec<ChildOperationSummary>,
    pub attachments_count: i64,
    pub comments_count: i64,
    pub created_by: UserRef,
    pub created_at: DateTime<Utc>,
    pub confirmed_by: Option<UserRef>,
    pub confirmed_at: Option<DateTime<Utc>>,
    pub reviewed_by: Option<UserRef>,
    pub reviewed_at: Option<DateTime<Utc>>,
    pub cancelled_by: Option<UserRef>,
    pub cancelled_at: Option<DateTime<Utc>>,
    pub cancel_reason: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OperationListResponse {
    pub items: Vec<OperationDto>,
    pub total: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AttachmentDto {
    pub id: Uuid,
    pub operation_id: Uuid,
    pub uploaded_by: UserRef,
    pub original_name: String,
    pub mime_type: String,
    pub size_bytes: i64,
    pub sha256: String,
    pub caption: Option<String>,
    pub created_at: DateTime<Utc>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CommentDto {
    pub id: Uuid,
    pub operation_id: Uuid,
    pub author: UserRef,
    pub body: String,
    pub created_at: DateTime<Utc>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AuditEventDto {
    pub id: i64,
    pub operation_id: Uuid,
    pub actor: UserRef,
    pub event_type: AuditEventType,
    pub payload: Value,
    pub created_at: DateTime<Utc>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OperationDetailDto {
    #[serde(flatten)]
    pub operation: OperationDto,
    pub attachments: Vec<AttachmentDto>,
    pub comments: Vec<CommentDto>,
    pub children: Vec<OperationDto>,
    pub audit_events: Vec<AuditEventDto>,
}
