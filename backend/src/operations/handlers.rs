use axum::{
    extract::{Path, Query, State},
    http::StatusCode,
    Json,
};
use uuid::Uuid;

use crate::{
    auth::{AuthUser, RequireAdmin},
    error::AppError,
    AppState,
};

use super::{
    models::{
        CancelOperationRequest, ConfirmOperationRequest, CreateOperationRequest,
        ListOperationsQuery, ManualAdjustmentRequest, OperationDetailDto, OperationDto,
        OperationListResponse, ReverseOperationRequest, SettleDepositRequest,
    },
    service,
};

/// `GET /api/operations`
pub async fn list_operations(
    State(state): State<AppState>,
    user: AuthUser,
    Query(query): Query<ListOperationsQuery>,
) -> Result<Json<OperationListResponse>, AppError> {
    let resp = service::list_operations(&state.pool, &user, query).await?;
    Ok(Json(resp))
}

/// `GET /api/operations/{id}`
pub async fn get_operation(
    State(state): State<AppState>,
    _user: AuthUser,
    Path(id): Path<Uuid>,
) -> Result<Json<OperationDetailDto>, AppError> {
    let detail = service::get_operation_detail(&state.pool, id).await?;
    Ok(Json(detail))
}

/// `POST /api/operations`
pub async fn create_operation(
    State(state): State<AppState>,
    user: AuthUser,
    Json(req): Json<CreateOperationRequest>,
) -> Result<(StatusCode, Json<OperationDto>), AppError> {
    let (replayed, dto) = service::create_operation(&state, &user, req).await?;
    let status = if replayed {
        StatusCode::OK
    } else {
        StatusCode::CREATED
    };
    Ok((status, Json(dto)))
}

/// `POST /api/operations/{id}/hold`
pub async fn hold_operation(
    State(state): State<AppState>,
    user: AuthUser,
    Path(id): Path<Uuid>,
) -> Result<Json<OperationDto>, AppError> {
    let dto = service::hold_operation(&state, &user, id).await?;
    Ok(Json(dto))
}

/// `POST /api/operations/{id}/confirm`
pub async fn confirm_operation(
    State(state): State<AppState>,
    user: AuthUser,
    Path(id): Path<Uuid>,
    body: Option<Json<ConfirmOperationRequest>>,
) -> Result<Json<OperationDto>, AppError> {
    let req = body.map(|Json(v)| v).unwrap_or_default();
    let dto = service::confirm_operation(&state, &user, id, req).await?;
    Ok(Json(dto))
}

/// `POST /api/operations/{id}/settle-deposit`
pub async fn settle_deposit(
    State(state): State<AppState>,
    user: AuthUser,
    Path(id): Path<Uuid>,
    Json(req): Json<SettleDepositRequest>,
) -> Result<Json<OperationDto>, AppError> {
    let dto = service::settle_deposit(&state, &user, id, req).await?;
    Ok(Json(dto))
}

/// `POST /api/operations/{id}/review`
pub async fn review_operation(
    State(state): State<AppState>,
    user: AuthUser,
    Path(id): Path<Uuid>,
) -> Result<Json<OperationDto>, AppError> {
    let dto = service::review_operation(&state, &user, id).await?;
    Ok(Json(dto))
}

/// `POST /api/operations/{id}/cancel`
pub async fn cancel_operation(
    State(state): State<AppState>,
    user: AuthUser,
    Path(id): Path<Uuid>,
    Json(req): Json<CancelOperationRequest>,
) -> Result<Json<OperationDto>, AppError> {
    let dto = service::cancel_operation(&state, &user, id, req).await?;
    Ok(Json(dto))
}

/// `POST /api/operations/{id}/reverse` (admin only)
pub async fn reverse_operation(
    State(state): State<AppState>,
    RequireAdmin(user): RequireAdmin,
    Path(id): Path<Uuid>,
    Json(req): Json<ReverseOperationRequest>,
) -> Result<Json<OperationDto>, AppError> {
    let dto = service::reverse_operation(&state, &user, id, req).await?;
    Ok(Json(dto))
}

/// `POST /api/operations/adjustment` (admin only)
pub async fn create_adjustment(
    State(state): State<AppState>,
    RequireAdmin(user): RequireAdmin,
    Json(req): Json<ManualAdjustmentRequest>,
) -> Result<(StatusCode, Json<OperationDto>), AppError> {
    let (replayed, dto) = service::create_manual_adjustment(&state, &user, req).await?;
    let status = if replayed {
        StatusCode::OK
    } else {
        StatusCode::CREATED
    };
    Ok((status, Json(dto)))
}
