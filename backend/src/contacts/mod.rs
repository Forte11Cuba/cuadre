use axum::{
    body::Body,
    extract::{Multipart, Path, Query, State},
    http::{
        header::{CONTENT_TYPE, X_CONTENT_TYPE_OPTIONS},
        HeaderValue, StatusCode,
    },
    response::Response,
    Json,
};
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use std::{
    collections::HashMap,
    path::{Component, Path as StdPath, PathBuf},
};
use uuid::Uuid;

use crate::{auth::AuthUser, error::AppError, AppState};

pub const MAX_AVATAR_BYTES: usize = 20 * 1024 * 1024;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RecipientDto {
    pub id: Uuid,
    pub client_id: Uuid,
    pub name: String,
    pub phone: Option<String>,
    pub municipality: String,
    pub address: String,
    pub notes: Option<String>,
    pub avatar_emoji: Option<String>,
    pub has_avatar: bool,
    pub id_card: Option<String>,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ClientDto {
    pub id: Uuid,
    pub name: String,
    pub phone: String,
    pub notes: Option<String>,
    pub avatar_emoji: Option<String>,
    pub has_avatar: bool,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
    pub recipients: Vec<RecipientDto>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ClientListResponse {
    pub items: Vec<ClientDto>,
}

#[derive(Debug, Deserialize)]
pub struct ListClientsQuery {
    pub q: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct CreateClientRequest {
    pub name: String,
    pub phone: Option<String>,
    pub notes: Option<String>,
    pub avatar_emoji: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct UpdateClientRequest {
    pub name: Option<String>,
    pub phone: Option<String>,
    pub notes: Option<String>,
    pub avatar_emoji: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct CreateRecipientRequest {
    pub name: String,
    pub phone: Option<String>,
    pub municipality: Option<String>,
    pub address: Option<String>,
    pub notes: Option<String>,
    pub avatar_emoji: Option<String>,
    pub id_card: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct UpdateRecipientRequest {
    pub name: Option<String>,
    pub phone: Option<String>,
    pub municipality: Option<String>,
    pub address: Option<String>,
    pub notes: Option<String>,
    pub avatar_emoji: Option<String>,
    pub id_card: Option<String>,
}

#[derive(sqlx::FromRow)]
struct ClientRow {
    id: Uuid,
    name: String,
    phone: String,
    notes: Option<String>,
    avatar_emoji: Option<String>,
    avatar_path: Option<String>,
    created_at: DateTime<Utc>,
    updated_at: DateTime<Utc>,
}

#[derive(sqlx::FromRow)]
struct RecipientRow {
    id: Uuid,
    client_id: Uuid,
    name: String,
    phone: Option<String>,
    municipality: String,
    address: String,
    notes: Option<String>,
    avatar_emoji: Option<String>,
    avatar_path: Option<String>,
    id_card: Option<String>,
    created_at: DateTime<Utc>,
    updated_at: DateTime<Utc>,
}

impl From<RecipientRow> for RecipientDto {
    fn from(row: RecipientRow) -> Self {
        Self {
            id: row.id,
            client_id: row.client_id,
            name: row.name,
            phone: row.phone,
            municipality: row.municipality,
            address: row.address,
            notes: row.notes,
            avatar_emoji: row.avatar_emoji,
            has_avatar: row.avatar_path.is_some(),
            id_card: row.id_card,
            created_at: row.created_at,
            updated_at: row.updated_at,
        }
    }
}

impl ClientRow {
    fn into_dto(self, recipients: Vec<RecipientDto>) -> ClientDto {
        ClientDto {
            id: self.id,
            name: self.name,
            phone: self.phone,
            notes: self.notes,
            avatar_emoji: self.avatar_emoji,
            has_avatar: self.avatar_path.is_some(),
            created_at: self.created_at,
            updated_at: self.updated_at,
            recipients,
        }
    }
}

fn clean_opt_str(val: Option<String>) -> Option<String> {
    val.map(|s| s.trim().to_string()).filter(|s| !s.is_empty())
}

fn require_non_empty(val: &str, message: &str) -> Result<String, AppError> {
    let trimmed = val.trim();
    if trimmed.is_empty() {
        return Err(AppError::Validation(message.to_string()));
    }
    Ok(trimmed.to_string())
}

async fn fetch_client_recipients(
    state: &AppState,
    client_id: Uuid,
) -> Result<Vec<RecipientDto>, AppError> {
    let rows = sqlx::query_as::<_, RecipientRow>(
        "SELECT id, client_id, name, phone, municipality, address, notes,
                avatar_emoji, avatar_path, id_card, created_at, updated_at
         FROM recipients
         WHERE client_id = $1
         ORDER BY lower(name) ASC, name ASC",
    )
    .bind(client_id)
    .fetch_all(&state.pool)
    .await?;

    Ok(rows.into_iter().map(RecipientDto::from).collect())
}

/// `GET /api/clients?q=...`
pub async fn list_clients(
    State(state): State<AppState>,
    _user: AuthUser,
    Query(query): Query<ListClientsQuery>,
) -> Result<Json<ClientListResponse>, AppError> {
    let q_pattern = clean_opt_str(query.q).map(|q| format!("%{q}%"));

    let clients = sqlx::query_as::<_, ClientRow>(
        "SELECT id, name, phone, notes, avatar_emoji, avatar_path, created_at, updated_at
         FROM clients c
         WHERE ($1::text IS NULL
                OR c.name ILIKE $1
                OR c.phone ILIKE $1
                OR EXISTS (
                    SELECT 1
                    FROM recipients r
                    WHERE r.client_id = c.id
                      AND (r.name ILIKE $1 OR r.address ILIKE $1 OR r.id_card ILIKE $1)
                ))
         ORDER BY lower(c.name) ASC, c.name ASC",
    )
    .bind(q_pattern)
    .fetch_all(&state.pool)
    .await?;

    if clients.is_empty() {
        return Ok(Json(ClientListResponse { items: Vec::new() }));
    }

    let client_ids: Vec<Uuid> = clients.iter().map(|c| c.id).collect();
    let recipients = sqlx::query_as::<_, RecipientRow>(
        "SELECT id, client_id, name, phone, municipality, address, notes,
                avatar_emoji, avatar_path, id_card, created_at, updated_at
         FROM recipients
         WHERE client_id = ANY($1)
         ORDER BY lower(name) ASC, name ASC",
    )
    .bind(&client_ids)
    .fetch_all(&state.pool)
    .await?;

    let mut recipients_map: HashMap<Uuid, Vec<RecipientDto>> = HashMap::new();
    for rec in recipients {
        recipients_map
            .entry(rec.client_id)
            .or_default()
            .push(RecipientDto::from(rec));
    }

    let items = clients
        .into_iter()
        .map(|c| {
            let recs = recipients_map.remove(&c.id).unwrap_or_default();
            c.into_dto(recs)
        })
        .collect();

    Ok(Json(ClientListResponse { items }))
}

/// `POST /api/clients`
pub async fn create_client(
    State(state): State<AppState>,
    _user: AuthUser,
    Json(req): Json<CreateClientRequest>,
) -> Result<(StatusCode, Json<ClientDto>), AppError> {
    let name = require_non_empty(&req.name, "El nombre del cliente es obligatorio.")?;
    let phone = req.phone.as_deref().map(str::trim).unwrap_or("").to_string();
    let notes = clean_opt_str(req.notes);
    let avatar_emoji = clean_opt_str(req.avatar_emoji);

    let row = sqlx::query_as::<_, ClientRow>(
        "INSERT INTO clients (name, phone, notes, avatar_emoji)
         VALUES ($1, $2, $3, $4)
         RETURNING id, name, phone, notes, avatar_emoji, avatar_path, created_at, updated_at",
    )
    .bind(name)
    .bind(phone)
    .bind(notes)
    .bind(avatar_emoji)
    .fetch_one(&state.pool)
    .await?;

    Ok((StatusCode::CREATED, Json(row.into_dto(Vec::new()))))
}

/// `PATCH /api/clients/{id}`
pub async fn update_client(
    State(state): State<AppState>,
    _user: AuthUser,
    Path(id): Path<Uuid>,
    Json(req): Json<UpdateClientRequest>,
) -> Result<Json<ClientDto>, AppError> {
    let name = match req.name {
        Some(ref n) => Some(require_non_empty(
            n,
            "El nombre del cliente no puede estar vacío.",
        )?),
        None => None,
    };
    let phone = req.phone.as_deref().map(str::trim).map(str::to_string);
    let notes_provided = req.notes.is_some();
    let notes_val = clean_opt_str(req.notes);
    let avatar_provided = req.avatar_emoji.is_some();
    let avatar_val = clean_opt_str(req.avatar_emoji);

    let row = sqlx::query_as::<_, ClientRow>(
        "UPDATE clients
         SET name = COALESCE($2, name),
             phone = COALESCE($3, phone),
             notes = CASE WHEN $4 THEN $5 ELSE notes END,
             avatar_emoji = CASE WHEN $6 THEN $7 ELSE avatar_emoji END,
             updated_at = now()
         WHERE id = $1
         RETURNING id, name, phone, notes, avatar_emoji, avatar_path, created_at, updated_at",
    )
    .bind(id)
    .bind(name)
    .bind(phone)
    .bind(notes_provided)
    .bind(notes_val)
    .bind(avatar_provided)
    .bind(avatar_val)
    .fetch_optional(&state.pool)
    .await?
    .ok_or_else(|| AppError::NotFound("Cliente no encontrado.".into()))?;

    let recipients = fetch_client_recipients(&state, row.id).await?;

    Ok(Json(row.into_dto(recipients)))
}

/// `DELETE /api/clients/{id}`
pub async fn delete_client(
    State(state): State<AppState>,
    _user: AuthUser,
    Path(id): Path<Uuid>,
) -> Result<StatusCode, AppError> {
    let recipient_avatars: Vec<String> = sqlx::query_scalar(
        "SELECT avatar_path FROM recipients WHERE client_id = $1 AND avatar_path IS NOT NULL",
    )
    .bind(id)
    .fetch_all(&state.pool)
    .await?;

    let client_avatar: Option<Option<String>> =
        sqlx::query_scalar("DELETE FROM clients WHERE id = $1 RETURNING avatar_path")
            .bind(id)
            .fetch_optional(&state.pool)
            .await?;

    let client_avatar =
        client_avatar.ok_or_else(|| AppError::NotFound("Cliente no encontrado.".into()))?;

    if let Some(path) = client_avatar {
        remove_avatar_if_present(&state.config.uploads_dir, &path).await;
    }
    for path in recipient_avatars {
        remove_avatar_if_present(&state.config.uploads_dir, &path).await;
    }

    Ok(StatusCode::NO_CONTENT)
}

/// `POST /api/clients/{id}/recipients`
pub async fn create_recipient(
    State(state): State<AppState>,
    _user: AuthUser,
    Path(client_id): Path<Uuid>,
    Json(req): Json<CreateRecipientRequest>,
) -> Result<(StatusCode, Json<RecipientDto>), AppError> {
    let name = require_non_empty(&req.name, "El nombre del destinatario es obligatorio.")?;
    let phone = clean_opt_str(req.phone);
    let municipality = req
        .municipality
        .as_deref()
        .map(str::trim)
        .unwrap_or("")
        .to_string();
    let address = req
        .address
        .as_deref()
        .map(str::trim)
        .unwrap_or("")
        .to_string();
    let notes = clean_opt_str(req.notes);
    let avatar_emoji = clean_opt_str(req.avatar_emoji);
    let id_card = clean_opt_str(req.id_card);

    let client_exists = sqlx::query_scalar::<_, bool>(
        "SELECT EXISTS(SELECT 1 FROM clients WHERE id = $1)",
    )
    .bind(client_id)
    .fetch_one(&state.pool)
    .await?;

    if !client_exists {
        return Err(AppError::NotFound("Cliente no encontrado.".into()));
    }

    let row = sqlx::query_as::<_, RecipientRow>(
        "INSERT INTO recipients (client_id, name, phone, municipality, address, notes, avatar_emoji, id_card)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8)
         RETURNING id, client_id, name, phone, municipality, address, notes,
                   avatar_emoji, avatar_path, id_card, created_at, updated_at",
    )
    .bind(client_id)
    .bind(name)
    .bind(phone)
    .bind(municipality)
    .bind(address)
    .bind(notes)
    .bind(avatar_emoji)
    .bind(id_card)
    .fetch_one(&state.pool)
    .await?;

    Ok((StatusCode::CREATED, Json(RecipientDto::from(row))))
}

/// `PATCH /api/recipients/{id}`
pub async fn update_recipient(
    State(state): State<AppState>,
    _user: AuthUser,
    Path(id): Path<Uuid>,
    Json(req): Json<UpdateRecipientRequest>,
) -> Result<Json<RecipientDto>, AppError> {
    let name = match req.name {
        Some(ref n) => Some(require_non_empty(
            n,
            "El nombre del destinatario no puede estar vacío.",
        )?),
        None => None,
    };
    let phone_provided = req.phone.is_some();
    let phone_val = clean_opt_str(req.phone);
    let municipality = req
        .municipality
        .as_deref()
        .map(str::trim)
        .map(str::to_string);
    let address = req.address.as_deref().map(str::trim).map(str::to_string);
    let notes_provided = req.notes.is_some();
    let notes_val = clean_opt_str(req.notes);
    let avatar_provided = req.avatar_emoji.is_some();
    let avatar_val = clean_opt_str(req.avatar_emoji);
    let id_card_provided = req.id_card.is_some();
    let id_card_val = clean_opt_str(req.id_card);

    let row = sqlx::query_as::<_, RecipientRow>(
        "UPDATE recipients
         SET name = COALESCE($2, name),
             phone = CASE WHEN $3 THEN $4 ELSE phone END,
             municipality = COALESCE($5, municipality),
             address = COALESCE($6, address),
             notes = CASE WHEN $7 THEN $8 ELSE notes END,
             avatar_emoji = CASE WHEN $9 THEN $10 ELSE avatar_emoji END,
             id_card = CASE WHEN $11 THEN $12 ELSE id_card END,
             updated_at = now()
         WHERE id = $1
         RETURNING id, client_id, name, phone, municipality, address, notes,
                   avatar_emoji, avatar_path, id_card, created_at, updated_at",
    )
    .bind(id)
    .bind(name)
    .bind(phone_provided)
    .bind(phone_val)
    .bind(municipality)
    .bind(address)
    .bind(notes_provided)
    .bind(notes_val)
    .bind(avatar_provided)
    .bind(avatar_val)
    .bind(id_card_provided)
    .bind(id_card_val)
    .fetch_optional(&state.pool)
    .await?
    .ok_or_else(|| AppError::NotFound("Destinatario no encontrado.".into()))?;

    Ok(Json(RecipientDto::from(row)))
}

/// `DELETE /api/recipients/{id}`
pub async fn delete_recipient(
    State(state): State<AppState>,
    _user: AuthUser,
    Path(id): Path<Uuid>,
) -> Result<StatusCode, AppError> {
    let avatar_path: Option<Option<String>> =
        sqlx::query_scalar("DELETE FROM recipients WHERE id = $1 RETURNING avatar_path")
            .bind(id)
            .fetch_optional(&state.pool)
            .await?;

    let avatar_path =
        avatar_path.ok_or_else(|| AppError::NotFound("Destinatario no encontrado.".into()))?;

    if let Some(path) = avatar_path {
        remove_avatar_if_present(&state.config.uploads_dir, &path).await;
    }

    Ok(StatusCode::NO_CONTENT)
}

/// `POST /api/clients/{id}/avatar`
pub async fn upload_client_avatar(
    State(state): State<AppState>,
    _user: AuthUser,
    Path(id): Path<Uuid>,
    multipart: Multipart,
) -> Result<Json<ClientDto>, AppError> {
    let avatar = parse_avatar_upload(multipart).await?;

    let old_avatar: Option<Option<String>> =
        sqlx::query_scalar("SELECT avatar_path FROM clients WHERE id = $1")
            .bind(id)
            .fetch_optional(&state.pool)
            .await?;

    let old_avatar =
        old_avatar.ok_or_else(|| AppError::NotFound("Cliente no encontrado.".into()))?;

    let rel_path = format!("avatars/clients/{id}.{}", avatar.ext);
    let disk_path = write_avatar_file(&state.config.uploads_dir, &rel_path, &avatar.bytes).await?;

    let row = match sqlx::query_as::<_, ClientRow>(
        "UPDATE clients
         SET avatar_path = $2, updated_at = now()
         WHERE id = $1
         RETURNING id, name, phone, notes, avatar_emoji, avatar_path, created_at, updated_at",
    )
    .bind(id)
    .bind(&rel_path)
    .fetch_optional(&state.pool)
    .await
    {
        Ok(Some(row)) => row,
        Ok(None) => {
            if old_avatar.as_deref() != Some(rel_path.as_str()) {
                let _ = tokio::fs::remove_file(&disk_path).await;
            }
            return Err(AppError::NotFound("Cliente no encontrado.".into()));
        }
        Err(err) => {
            if old_avatar.as_deref() != Some(rel_path.as_str()) {
                let _ = tokio::fs::remove_file(&disk_path).await;
            }
            return Err(err.into());
        }
    };

    if let Some(old_path) = old_avatar {
        if old_path != rel_path {
            remove_avatar_if_present(&state.config.uploads_dir, &old_path).await;
        }
    }

    let recipients = fetch_client_recipients(&state, row.id).await?;
    Ok(Json(row.into_dto(recipients)))
}

/// `GET /api/clients/{id}/avatar`
pub async fn get_client_avatar(
    State(state): State<AppState>,
    _user: AuthUser,
    Path(id): Path<Uuid>,
) -> Result<Response, AppError> {
    let avatar_path: Option<Option<String>> =
        sqlx::query_scalar("SELECT avatar_path FROM clients WHERE id = $1")
            .bind(id)
            .fetch_optional(&state.pool)
            .await?;

    let avatar_path = avatar_path
        .ok_or_else(|| AppError::NotFound("Cliente no encontrado.".into()))?
        .ok_or_else(|| AppError::NotFound("El cliente no tiene foto de perfil.".into()))?;

    serve_avatar_response(&state.config.uploads_dir, &avatar_path).await
}

/// `DELETE /api/clients/{id}/avatar`
pub async fn delete_client_avatar(
    State(state): State<AppState>,
    _user: AuthUser,
    Path(id): Path<Uuid>,
) -> Result<StatusCode, AppError> {
    let old_avatar: Option<Option<String>> =
        sqlx::query_scalar("SELECT avatar_path FROM clients WHERE id = $1")
            .bind(id)
            .fetch_optional(&state.pool)
            .await?;

    let old_avatar =
        old_avatar.ok_or_else(|| AppError::NotFound("Cliente no encontrado.".into()))?;

    sqlx::query("UPDATE clients SET avatar_path = NULL, updated_at = now() WHERE id = $1")
        .bind(id)
        .execute(&state.pool)
        .await?;

    if let Some(path) = old_avatar {
        remove_avatar_if_present(&state.config.uploads_dir, &path).await;
    }

    Ok(StatusCode::NO_CONTENT)
}

/// `POST /api/recipients/{id}/avatar`
pub async fn upload_recipient_avatar(
    State(state): State<AppState>,
    _user: AuthUser,
    Path(id): Path<Uuid>,
    multipart: Multipart,
) -> Result<Json<RecipientDto>, AppError> {
    let avatar = parse_avatar_upload(multipart).await?;

    let old_avatar: Option<Option<String>> =
        sqlx::query_scalar("SELECT avatar_path FROM recipients WHERE id = $1")
            .bind(id)
            .fetch_optional(&state.pool)
            .await?;

    let old_avatar =
        old_avatar.ok_or_else(|| AppError::NotFound("Destinatario no encontrado.".into()))?;

    let rel_path = format!("avatars/recipients/{id}.{}", avatar.ext);
    let disk_path = write_avatar_file(&state.config.uploads_dir, &rel_path, &avatar.bytes).await?;

    let row = match sqlx::query_as::<_, RecipientRow>(
        "UPDATE recipients
         SET avatar_path = $2, updated_at = now()
         WHERE id = $1
         RETURNING id, client_id, name, phone, municipality, address, notes,
                   avatar_emoji, avatar_path, id_card, created_at, updated_at",
    )
    .bind(id)
    .bind(&rel_path)
    .fetch_optional(&state.pool)
    .await
    {
        Ok(Some(row)) => row,
        Ok(None) => {
            if old_avatar.as_deref() != Some(rel_path.as_str()) {
                let _ = tokio::fs::remove_file(&disk_path).await;
            }
            return Err(AppError::NotFound("Destinatario no encontrado.".into()));
        }
        Err(err) => {
            if old_avatar.as_deref() != Some(rel_path.as_str()) {
                let _ = tokio::fs::remove_file(&disk_path).await;
            }
            return Err(err.into());
        }
    };

    if let Some(old_path) = old_avatar {
        if old_path != rel_path {
            remove_avatar_if_present(&state.config.uploads_dir, &old_path).await;
        }
    }

    Ok(Json(RecipientDto::from(row)))
}

/// `GET /api/recipients/{id}/avatar`
pub async fn get_recipient_avatar(
    State(state): State<AppState>,
    _user: AuthUser,
    Path(id): Path<Uuid>,
) -> Result<Response, AppError> {
    let avatar_path: Option<Option<String>> =
        sqlx::query_scalar("SELECT avatar_path FROM recipients WHERE id = $1")
            .bind(id)
            .fetch_optional(&state.pool)
            .await?;

    let avatar_path = avatar_path
        .ok_or_else(|| AppError::NotFound("Destinatario no encontrado.".into()))?
        .ok_or_else(|| AppError::NotFound("El destinatario no tiene foto de perfil.".into()))?;

    serve_avatar_response(&state.config.uploads_dir, &avatar_path).await
}

/// `DELETE /api/recipients/{id}/avatar`
pub async fn delete_recipient_avatar(
    State(state): State<AppState>,
    _user: AuthUser,
    Path(id): Path<Uuid>,
) -> Result<StatusCode, AppError> {
    let old_avatar: Option<Option<String>> =
        sqlx::query_scalar("SELECT avatar_path FROM recipients WHERE id = $1")
            .bind(id)
            .fetch_optional(&state.pool)
            .await?;

    let old_avatar =
        old_avatar.ok_or_else(|| AppError::NotFound("Destinatario no encontrado.".into()))?;

    sqlx::query("UPDATE recipients SET avatar_path = NULL, updated_at = now() WHERE id = $1")
        .bind(id)
        .execute(&state.pool)
        .await?;

    if let Some(path) = old_avatar {
        remove_avatar_if_present(&state.config.uploads_dir, &path).await;
    }

    Ok(StatusCode::NO_CONTENT)
}

struct ParsedAvatar {
    bytes: Vec<u8>,
    ext: &'static str,
}

async fn parse_avatar_upload(mut multipart: Multipart) -> Result<ParsedAvatar, AppError> {
    let mut parsed: Option<ParsedAvatar> = None;

    while let Some(mut field) = multipart
        .next_field()
        .await
        .map_err(|e| AppError::Validation(format!("Error al leer multipart: {e}")))?
    {
        if field.name() != Some("file") {
            continue;
        }
        if parsed.is_some() {
            return Err(AppError::Validation(
                "Solo se permite una imagen por solicitud.".into(),
            ));
        }

        let content_type = field.content_type().map(str::to_owned);
        let raw_name = field.file_name().map(str::to_owned);
        ensure_avatar_candidate(content_type.as_deref(), raw_name.as_deref())?;

        let mut bytes = Vec::new();
        while let Some(chunk) = field
            .chunk()
            .await
            .map_err(|e| AppError::Validation(format!("Error al leer imagen: {e}")))?
        {
            if bytes.len().saturating_add(chunk.len()) > MAX_AVATAR_BYTES {
                return Err(AppError::Validation(
                    "La imagen excede el tamaño máximo permitido de 20 MB.".into(),
                ));
            }
            bytes.extend_from_slice(&chunk);
        }

        if bytes.is_empty() {
            return Err(AppError::Validation(
                "El archivo de imagen está vacío.".into(),
            ));
        }

        let compressed = crate::attachments::compress_image_to_jpeg(bytes, 512, 82).await?;
        parsed = Some(ParsedAvatar {
            bytes: compressed,
            ext: "jpg",
        });
    }

    parsed.ok_or_else(|| AppError::Validation("Debe enviar el campo 'file'.".into()))
}

fn ensure_avatar_candidate(
    content_type: Option<&str>,
    filename: Option<&str>,
) -> Result<(), AppError> {
    let normalized_mime = content_type
        .and_then(|ct| ct.split(';').next())
        .map(|s| s.trim().to_ascii_lowercase())
        .filter(|s| !s.is_empty());

    let ext_is_image = filename
        .and_then(|name| StdPath::new(name).extension())
        .and_then(|e| e.to_str())
        .map(|e| e.trim().to_ascii_lowercase())
        .is_some_and(|ext| crate::attachments::is_supported_image_ext(&ext));

    match normalized_mime.as_deref() {
        None | Some("application/octet-stream" | "binary/octet-stream") => Ok(()),
        Some(mime) if mime.starts_with("image/") || ext_is_image => Ok(()),
        Some(_) => Err(AppError::Validation(
            "Formato de imagen no permitido. Sube un archivo de imagen válido.".into(),
        )),
    }
}

fn mime_from_avatar_path(rel_path: &str) -> &'static str {
    let ext = StdPath::new(rel_path)
        .extension()
        .and_then(|e| e.to_str())
        .map(|e| e.to_ascii_lowercase());
    match ext.as_deref() {
        Some("jpg" | "jpeg") => "image/jpeg",
        Some("png") => "image/png",
        Some("webp") => "image/webp",
        _ => "application/octet-stream",
    }
}

fn validate_relative_path(rel_path: &str) -> Result<PathBuf, AppError> {
    let path = StdPath::new(rel_path);
    if rel_path.is_empty() || path.is_absolute() {
        return Err(AppError::Forbidden("Ruta de archivo inválida.".into()));
    }

    let mut clean = PathBuf::new();
    for component in path.components() {
        match component {
            Component::Normal(part) => clean.push(part),
            _ => return Err(AppError::Forbidden("Ruta de archivo inválida.".into())),
        }
    }

    if clean.as_os_str().is_empty() {
        return Err(AppError::Forbidden("Ruta de archivo inválida.".into()));
    }

    Ok(clean)
}

async fn write_avatar_file(
    uploads_dir: &StdPath,
    rel_path: &str,
    bytes: &[u8],
) -> Result<PathBuf, AppError> {
    let clean_rel = validate_relative_path(rel_path)?;
    let disk_path = uploads_dir.join(&clean_rel);
    if let Some(parent) = disk_path.parent() {
        tokio::fs::create_dir_all(parent)
            .await
            .map_err(|e| AppError::Internal(format!("failed to create avatar dir: {e}")))?;
    }
    tokio::fs::write(&disk_path, bytes)
        .await
        .map_err(|e| AppError::Internal(format!("failed to write avatar file: {e}")))?;
    Ok(disk_path)
}

async fn resolve_existing_avatar_path(
    uploads_dir: &StdPath,
    rel_path: &str,
) -> Result<PathBuf, AppError> {
    let clean_rel = validate_relative_path(rel_path)?;

    let canonical_base = tokio::fs::canonicalize(uploads_dir).await.map_err(|e| {
        if e.kind() == std::io::ErrorKind::NotFound {
            AppError::NotFound("Foto de perfil no encontrada en disco.".into())
        } else {
            AppError::Internal(format!("failed to canonicalize uploads_dir: {e}"))
        }
    })?;

    let candidate = canonical_base.join(&clean_rel);
    let canonical_target = tokio::fs::canonicalize(&candidate).await.map_err(|e| {
        if e.kind() == std::io::ErrorKind::NotFound {
            AppError::NotFound("Foto de perfil no encontrada en disco.".into())
        } else {
            AppError::Internal(format!("failed to canonicalize avatar path: {e}"))
        }
    })?;

    if !canonical_target.starts_with(&canonical_base) {
        return Err(AppError::Forbidden("Acceso a ruta no permitido.".into()));
    }

    Ok(canonical_target)
}

async fn remove_avatar_if_present(uploads_dir: &StdPath, rel_path: &str) {
    if let Ok(path) = resolve_existing_avatar_path(uploads_dir, rel_path).await {
        let _ = tokio::fs::remove_file(path).await;
    }
}

async fn serve_avatar_response(uploads_dir: &StdPath, rel_path: &str) -> Result<Response, AppError> {
    let safe_path = resolve_existing_avatar_path(uploads_dir, rel_path).await?;
    let bytes = tokio::fs::read(&safe_path).await.map_err(|e| {
        if e.kind() == std::io::ErrorKind::NotFound {
            AppError::NotFound("Foto de perfil no encontrada en disco.".into())
        } else {
            AppError::Internal(format!("failed to read avatar file: {e}"))
        }
    })?;

    let mime = mime_from_avatar_path(rel_path);
    let mut response = Response::new(Body::from(bytes));
    *response.status_mut() = StatusCode::OK;
    let headers = response.headers_mut();
    headers.insert(CONTENT_TYPE, HeaderValue::from_static(mime));
    headers.insert(
        X_CONTENT_TYPE_OPTIONS,
        HeaderValue::from_static("nosniff"),
    );

    Ok(response)
}
