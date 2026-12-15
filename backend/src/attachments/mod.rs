use axum::{
    body::Body,
    extract::{Multipart, Path, State},
    http::{
        header::{CONTENT_DISPOSITION, CONTENT_TYPE, X_CONTENT_TYPE_OPTIONS},
        HeaderValue, StatusCode,
    },
    response::Response,
    Json,
};
use chrono::{Datelike, Utc};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::path::{Component, Path as StdPath, PathBuf};
use uuid::Uuid;

use crate::{
    auth::AuthUser,
    error::AppError,
    operations::models::{AttachmentDto, AuditEventType, CommentDto, UserRef},
    AppState,
};

pub const MAX_PDF_ATTACHMENT_BYTES: usize = 5 * 1024 * 1024;
pub const MAX_IMAGE_ATTACHMENT_BYTES: usize = 20 * 1024 * 1024;
const MAX_CAPTION_BYTES: usize = 2048;
const IMAGE_PROCESS_ERROR: &str =
    "No se pudo procesar la imagen. Sube un archivo de imagen válido.";

/// Decodifica cualquier imagen soportada (JPEG, PNG, WebP, GIF, BMP),
/// la redimensiona proporcionalmente si supera `max_dim` y la codifica en JPEG.
pub async fn compress_image_to_jpeg(
    bytes: Vec<u8>,
    max_dim: u32,
    quality: u8,
) -> Result<Vec<u8>, AppError> {
    tokio::task::spawn_blocking(move || -> Result<Vec<u8>, AppError> {
        let img = image::load_from_memory(&bytes)
            .map_err(|_| AppError::Validation(IMAGE_PROCESS_ERROR.into()))?;

        let resized = if img.width() > max_dim || img.height() > max_dim {
            img.thumbnail(max_dim, max_dim)
        } else {
            img
        };

        let rgb = resized.to_rgb8();
        let mut out = Vec::new();
        let mut encoder = image::codecs::jpeg::JpegEncoder::new_with_quality(&mut out, quality);
        encoder
            .encode_image(&rgb)
            .map_err(|_| AppError::Validation(IMAGE_PROCESS_ERROR.into()))?;

        if out.is_empty() {
            return Err(AppError::Validation(IMAGE_PROCESS_ERROR.into()));
        }

        Ok(out)
    })
    .await
    .map_err(|e| AppError::Internal(format!("image compression task failed: {e}")))?
}

#[derive(Debug, Deserialize)]
pub struct CreateCommentRequest {
    pub body: String,
}

#[derive(sqlx::FromRow)]
struct AttachmentFileRow {
    file_path: String,
    original_name: String,
    mime_type: String,
}

struct ParsedFilePart {
    bytes: Vec<u8>,
    original_name: String,
    mime_type: &'static str,
    ext: &'static str,
}

/// `POST /api/operations/{id}/attachments`
pub async fn upload_attachment(
    State(state): State<AppState>,
    user: AuthUser,
    Path(operation_id): Path<Uuid>,
    mut multipart: Multipart,
) -> Result<(StatusCode, Json<AttachmentDto>), AppError> {
    let mut file_part: Option<ParsedFilePart> = None;
    let mut caption: Option<String> = None;

    while let Some(mut field) = multipart
        .next_field()
        .await
        .map_err(|e| AppError::Validation(format!("Error al leer multipart: {e}")))?
    {
        match field.name() {
            Some("file") => {
                if file_part.is_some() {
                    return Err(AppError::Validation(
                        "Solo se permite un archivo por solicitud.".into(),
                    ));
                }

                let content_type = field.content_type().map(str::to_owned);
                let raw_name = field.file_name().map(str::to_owned);

                let sanitized_initial = raw_name
                    .as_deref()
                    .and_then(sanitize_filename)
                    .unwrap_or_default();

                let (detected_mime, detected_ext) =
                    resolve_mime_and_ext(content_type.as_deref(), &sanitized_initial)?;
                let is_pdf = detected_mime == "application/pdf";
                let max_bytes = if is_pdf {
                    MAX_PDF_ATTACHMENT_BYTES
                } else {
                    MAX_IMAGE_ATTACHMENT_BYTES
                };

                let mut bytes = Vec::new();
                while let Some(chunk) = field
                    .chunk()
                    .await
                    .map_err(|e| AppError::Validation(format!("Error al leer archivo: {e}")))?
                {
                    if bytes.len().saturating_add(chunk.len()) > max_bytes {
                        let limit_mb = if is_pdf { 5 } else { 20 };
                        return Err(AppError::Validation(format!(
                            "El archivo excede el tamaño máximo permitido de {limit_mb} MB."
                        )));
                    }
                    bytes.extend_from_slice(&chunk);
                }

                if bytes.is_empty() {
                    return Err(AppError::Validation(
                        "El archivo adjunto está vacío.".into(),
                    ));
                }

                let (bytes, mime_type, ext, original_name) = if is_pdf {
                    let original_name = if sanitized_initial.is_empty() {
                        format!("adjunto.{detected_ext}")
                    } else {
                        sanitized_initial
                    };
                    (bytes, detected_mime, detected_ext, original_name)
                } else {
                    let compressed = compress_image_to_jpeg(bytes, 1400, 80).await?;
                    let original_name = normalize_jpg_filename(&sanitized_initial, "adjunto");
                    (compressed, "image/jpeg", "jpg", original_name)
                };

                file_part = Some(ParsedFilePart {
                    bytes,
                    original_name,
                    mime_type,
                    ext,
                });
            }
            Some("caption") => {
                let mut raw = Vec::new();
                while let Some(chunk) = field.chunk().await.map_err(|e| {
                    AppError::Validation(format!("Error al leer descripción: {e}"))
                })? {
                    if raw.len().saturating_add(chunk.len()) > MAX_CAPTION_BYTES {
                        return Err(AppError::Validation(
                            "La descripción del adjunto es demasiado larga.".into(),
                        ));
                    }
                    raw.extend_from_slice(&chunk);
                }
                let text = String::from_utf8(raw)
                    .map_err(|_| AppError::Validation("La descripción debe ser UTF-8.".into()))?;
                let trimmed = text.trim();
                if !trimmed.is_empty() {
                    caption = Some(trimmed.to_owned());
                }
            }
            _ => {}
        }
    }

    let file = file_part
        .ok_or_else(|| AppError::Validation("Debe enviar el campo 'file'.".into()))?;

    let op_exists: bool =
        sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM operations WHERE id = $1)")
            .bind(operation_id)
            .fetch_one(&state.pool)
            .await?;

    if !op_exists {
        return Err(AppError::NotFound("Operación no encontrada.".into()));
    }

    let size_bytes = i64::try_from(file.bytes.len())
        .map_err(|_| AppError::Validation("Tamaño de archivo inválido.".into()))?;
    let sha256 = hex::encode(Sha256::digest(&file.bytes));

    let now = Utc::now();
    let attachment_id = Uuid::new_v4();
    let rel_dir = format!("{:04}/{:02}", now.year(), now.month());
    let rel_path = format!("{rel_dir}/{attachment_id}.{}", file.ext);

    let disk_dir = state.config.uploads_dir.join(&rel_dir);
    tokio::fs::create_dir_all(&disk_dir)
        .await
        .map_err(|e| AppError::Internal(format!("failed to create upload dir: {e}")))?;

    let disk_path = state.config.uploads_dir.join(&rel_path);
    tokio::fs::write(&disk_path, &file.bytes)
        .await
        .map_err(|e| AppError::Internal(format!("failed to write attachment file: {e}")))?;

    let db_result = persist_attachment(
        &state,
        attachment_id,
        operation_id,
        &user,
        &rel_path,
        &file,
        size_bytes,
        &sha256,
        caption.as_deref(),
    )
    .await;

    match db_result {
        Ok(dto) => Ok((StatusCode::CREATED, Json(dto))),
        Err(err) => {
            let _ = tokio::fs::remove_file(&disk_path).await;
            Err(err)
        }
    }
}

#[allow(clippy::too_many_arguments)]
async fn persist_attachment(
    state: &AppState,
    attachment_id: Uuid,
    operation_id: Uuid,
    user: &AuthUser,
    rel_path: &str,
    file: &ParsedFilePart,
    size_bytes: i64,
    sha256: &str,
    caption: Option<&str>,
) -> Result<AttachmentDto, AppError> {
    let mut tx = state.pool.begin().await?;

    let op_exists: Option<Uuid> =
        sqlx::query_scalar("SELECT id FROM operations WHERE id = $1")
            .bind(operation_id)
            .fetch_optional(&mut *tx)
            .await?;

    if op_exists.is_none() {
        return Err(AppError::NotFound("Operación no encontrada.".into()));
    }

    let created_at: chrono::DateTime<Utc> = sqlx::query_scalar(
        "INSERT INTO attachments
            (id, operation_id, uploaded_by, file_path, original_name, mime_type, size_bytes, sha256, caption)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9)
         RETURNING created_at",
    )
    .bind(attachment_id)
    .bind(operation_id)
    .bind(user.id)
    .bind(rel_path)
    .bind(&file.original_name)
    .bind(file.mime_type)
    .bind(size_bytes)
    .bind(sha256)
    .bind(caption)
    .fetch_one(&mut *tx)
    .await?;

    sqlx::query(
        "INSERT INTO audit_events (operation_id, actor_id, event_type, payload)
         VALUES ($1, $2, $3, $4)",
    )
    .bind(operation_id)
    .bind(user.id)
    .bind(AuditEventType::AttachmentAdded)
    .bind(serde_json::json!({
        "attachment_id": attachment_id,
        "original_name": file.original_name,
        "mime_type": file.mime_type,
        "size_bytes": size_bytes,
    }))
    .execute(&mut *tx)
    .await?;

    tx.commit().await?;

    Ok(AttachmentDto {
        id: attachment_id,
        operation_id,
        uploaded_by: UserRef {
            id: user.id,
            display_name: user.display_name.clone(),
            role: user.role,
        },
        original_name: file.original_name.clone(),
        mime_type: file.mime_type.to_owned(),
        size_bytes,
        sha256: sha256.to_owned(),
        caption: caption.map(str::to_owned),
        created_at,
    })
}

/// `GET /api/attachments/{id}`
pub async fn download_attachment(
    State(state): State<AppState>,
    _user: AuthUser,
    Path(id): Path<Uuid>,
) -> Result<Response, AppError> {
    let row = sqlx::query_as::<_, AttachmentFileRow>(
        "SELECT file_path, original_name, mime_type
         FROM attachments
         WHERE id = $1",
    )
    .bind(id)
    .fetch_optional(&state.pool)
    .await?
    .ok_or_else(|| AppError::NotFound("Adjunto no encontrado.".into()))?;

    let safe_path = resolve_safe_upload_path(&state.config.uploads_dir, &row.file_path).await?;
    let bytes = tokio::fs::read(&safe_path).await.map_err(|e| {
        if e.kind() == std::io::ErrorKind::NotFound {
            AppError::NotFound("Archivo adjunto no encontrado en disco.".into())
        } else {
            AppError::Internal(format!("failed to read attachment file: {e}"))
        }
    })?;

    let content_type = HeaderValue::from_str(&row.mime_type)
        .unwrap_or_else(|_| HeaderValue::from_static("application/octet-stream"));
    let safe_filename = sanitize_header_filename(&row.original_name);
    let disposition_value = format!("inline; filename=\"{safe_filename}\"");
    let content_disposition = HeaderValue::from_str(&disposition_value)
        .unwrap_or_else(|_| HeaderValue::from_static("inline"));

    let mut response = Response::new(Body::from(bytes));
    *response.status_mut() = StatusCode::OK;
    let headers = response.headers_mut();
    headers.insert(CONTENT_TYPE, content_type);
    headers.insert(CONTENT_DISPOSITION, content_disposition);
    headers.insert(
        X_CONTENT_TYPE_OPTIONS,
        HeaderValue::from_static("nosniff"),
    );

    Ok(response)
}

/// `POST /api/operations/{id}/comments`
pub async fn create_comment(
    State(state): State<AppState>,
    user: AuthUser,
    Path(operation_id): Path<Uuid>,
    Json(req): Json<CreateCommentRequest>,
) -> Result<(StatusCode, Json<CommentDto>), AppError> {
    let body = req.body.trim();
    if body.is_empty() {
        return Err(AppError::Validation(
            "El comentario no puede estar vacío.".into(),
        ));
    }

    let mut tx = state.pool.begin().await?;

    let op_exists: Option<Uuid> =
        sqlx::query_scalar("SELECT id FROM operations WHERE id = $1")
            .bind(operation_id)
            .fetch_optional(&mut *tx)
            .await?;

    if op_exists.is_none() {
        return Err(AppError::NotFound("Operación no encontrada.".into()));
    }

    let comment_id = Uuid::new_v4();
    let created_at: chrono::DateTime<Utc> = sqlx::query_scalar(
        "INSERT INTO operation_comments (id, operation_id, author_id, body)
         VALUES ($1, $2, $3, $4)
         RETURNING created_at",
    )
    .bind(comment_id)
    .bind(operation_id)
    .bind(user.id)
    .bind(body)
    .fetch_one(&mut *tx)
    .await?;

    sqlx::query(
        "INSERT INTO audit_events (operation_id, actor_id, event_type, payload)
         VALUES ($1, $2, $3, $4)",
    )
    .bind(operation_id)
    .bind(user.id)
    .bind(AuditEventType::CommentAdded)
    .bind(serde_json::json!({ "comment_id": comment_id }))
    .execute(&mut *tx)
    .await?;

    tx.commit().await?;

    Ok((
        StatusCode::CREATED,
        Json(CommentDto {
            id: comment_id,
            operation_id,
            author: UserRef {
                id: user.id,
                display_name: user.display_name,
                role: user.role,
            },
            body: body.to_owned(),
            created_at,
        }),
    ))
}

fn sanitize_filename(raw: &str) -> Option<String> {
    let base = StdPath::new(raw.trim()).file_name()?.to_str()?.trim();
    if base.is_empty() || base == "." || base == ".." {
        return None;
    }
    let cleaned: String = base
        .chars()
        .filter(|c| !c.is_control() && *c != '/' && *c != '\\')
        .collect();
    if cleaned.is_empty() {
        None
    } else {
        Some(cleaned)
    }
}

fn sanitize_header_filename(raw: &str) -> String {
    let cleaned: String = raw
        .chars()
        .filter(|c| c.is_ascii() && !c.is_control() && *c != '"' && *c != '\\' && *c != ';')
        .collect();
    if cleaned.is_empty() {
        "adjunto".to_string()
    } else {
        cleaned
    }
}

fn normalize_jpg_filename(raw: &str, fallback_stem: &str) -> String {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return format!("{fallback_stem}.jpg");
    }
    let stem = match trimmed.rfind('.') {
        Some(idx) if idx > 0 => trimmed[..idx].trim(),
        _ => trimmed,
    };
    let safe_stem = if stem.is_empty() {
        fallback_stem
    } else {
        stem
    };
    format!("{safe_stem}.jpg")
}

pub(crate) fn is_supported_image_ext(ext: &str) -> bool {
    matches!(
        ext,
        "jpg" | "jpeg" | "png" | "webp" | "gif" | "bmp" | "tif" | "tiff" | "ico" | "avif" | "heic" | "heif"
    )
}

fn resolve_mime_and_ext(
    content_type: Option<&str>,
    filename: &str,
) -> Result<(&'static str, &'static str), AppError> {
    let normalized_mime = content_type
        .and_then(|ct| ct.split(';').next())
        .map(|s| s.trim().to_ascii_lowercase())
        .filter(|s| !s.is_empty());

    let ext_lower = StdPath::new(filename)
        .extension()
        .and_then(|e| e.to_str())
        .map(|e| e.trim().to_ascii_lowercase())
        .filter(|e| !e.is_empty());

    let inferred_from_ext = match ext_lower.as_deref() {
        Some("jpg" | "jpeg") => Some(("image/jpeg", "jpg")),
        Some("png") => Some(("image/png", "png")),
        Some("webp") => Some(("image/webp", "webp")),
        Some("gif") => Some(("image/gif", "gif")),
        Some("bmp") => Some(("image/bmp", "bmp")),
        Some(ext) if is_supported_image_ext(ext) => Some(("image/jpeg", "jpg")),
        Some("pdf") => Some(("application/pdf", "pdf")),
        Some(_) => None,
        None => None,
    };

    match normalized_mime.as_deref() {
        Some("image/jpeg" | "image/jpg") => {
            if let Some(ext) = ext_lower.as_deref() {
                if ext != "jpg" && ext != "jpeg" {
                    return Err(AppError::Validation(
                        "La extensión del archivo no coincide con image/jpeg.".into(),
                    ));
                }
            }
            Ok(("image/jpeg", "jpg"))
        }
        Some("image/png") => {
            if let Some(ext) = ext_lower.as_deref() {
                if ext != "png" {
                    return Err(AppError::Validation(
                        "La extensión del archivo no coincide con image/png.".into(),
                    ));
                }
            }
            Ok(("image/png", "png"))
        }
        Some("image/webp") => {
            if let Some(ext) = ext_lower.as_deref() {
                if ext != "webp" {
                    return Err(AppError::Validation(
                        "La extensión del archivo no coincide con image/webp.".into(),
                    ));
                }
            }
            Ok(("image/webp", "webp"))
        }
        Some(mime) if mime.starts_with("image/") => {
            if let Some(ext) = ext_lower.as_deref() {
                if !is_supported_image_ext(ext) {
                    return Err(AppError::Validation(
                        "La extensión del archivo no corresponde a una imagen válida.".into(),
                    ));
                }
            }
            Ok(("image/jpeg", "jpg"))
        }
        Some("application/pdf") => {
            if let Some(ext) = ext_lower.as_deref() {
                if ext != "pdf" {
                    return Err(AppError::Validation(
                        "La extensión del archivo no coincide con application/pdf.".into(),
                    ));
                }
            }
            Ok(("application/pdf", "pdf"))
        }
        Some("application/octet-stream" | "binary/octet-stream") | None => {
            if let Some(res) = inferred_from_ext {
                Ok(res)
            } else if ext_lower.is_none() {
                // Sin extensión ni MIME específico: se intentará decodificar como imagen.
                Ok(("image/jpeg", "jpg"))
            } else {
                Err(AppError::Validation(
                    "Tipo de archivo no permitido. Solo imágenes o PDF.".into(),
                ))
            }
        }
        Some(_) => Err(AppError::Validation(
            "Tipo de archivo no permitido. Solo imágenes o PDF.".into(),
        )),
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

async fn resolve_safe_upload_path(uploads_dir: &StdPath, rel_path: &str) -> Result<PathBuf, AppError> {
    let clean_rel = validate_relative_path(rel_path)?;

    let canonical_base = tokio::fs::canonicalize(uploads_dir).await.map_err(|e| {
        if e.kind() == std::io::ErrorKind::NotFound {
            AppError::NotFound("Archivo adjunto no encontrado en disco.".into())
        } else {
            AppError::Internal(format!("failed to canonicalize uploads_dir: {e}"))
        }
    })?;

    let candidate = canonical_base.join(&clean_rel);
    let canonical_target = tokio::fs::canonicalize(&candidate).await.map_err(|e| {
        if e.kind() == std::io::ErrorKind::NotFound {
            AppError::NotFound("Archivo adjunto no encontrado en disco.".into())
        } else {
            AppError::Internal(format!("failed to canonicalize attachment path: {e}"))
        }
    })?;

    if !canonical_target.starts_with(&canonical_base) {
        return Err(AppError::Forbidden("Acceso a ruta no permitido.".into()));
    }

    Ok(canonical_target)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mime_and_extension_validation() {
        assert_eq!(
            resolve_mime_and_ext(Some("image/jpeg; charset=utf-8"), "foto.jpg").unwrap(),
            ("image/jpeg", "jpg")
        );
        assert_eq!(
            resolve_mime_and_ext(Some("image/png"), "comprobante.PNG").unwrap(),
            ("image/png", "png")
        );
        assert_eq!(
            resolve_mime_and_ext(Some("image/webp"), "ticket.webp").unwrap(),
            ("image/webp", "webp")
        );
        assert_eq!(
            resolve_mime_and_ext(Some("application/pdf"), "recibo.pdf").unwrap(),
            ("application/pdf", "pdf")
        );
        assert_eq!(
            resolve_mime_and_ext(Some("application/octet-stream"), "foto.jpeg").unwrap(),
            ("image/jpeg", "jpg")
        );
        assert_eq!(
            resolve_mime_and_ext(Some("image/gif"), "anim.gif").unwrap(),
            ("image/jpeg", "jpg")
        );
        assert_eq!(
            resolve_mime_and_ext(Some("application/octet-stream"), "blob").unwrap(),
            ("image/jpeg", "jpg")
        );
        assert!(resolve_mime_and_ext(Some("text/plain"), "nota.txt").is_err());
        assert!(resolve_mime_and_ext(Some("image/jpeg"), "malware.exe").is_err());
    }

    #[tokio::test]
    async fn compress_image_resizes_and_outputs_jpeg() {
        let mut img = image::RgbaImage::new(1000, 500);
        for (x, y, pixel) in img.enumerate_pixels_mut() {
            *pixel = image::Rgba([(x % 256) as u8, (y % 256) as u8, 200, 255]);
        }
        let mut buf = std::io::Cursor::new(Vec::new());
        image::DynamicImage::ImageRgba8(img)
            .write_to(&mut buf, image::ImageFormat::Png)
            .expect("encode png");

        let compressed = compress_image_to_jpeg(buf.into_inner(), 512, 82)
            .await
            .expect("compress png");
        let decoded = image::load_from_memory(&compressed).expect("decode compressed jpeg");
        assert_eq!(decoded.width(), 512);
        assert_eq!(decoded.height(), 256);

        let err = compress_image_to_jpeg(b"not-an-image".to_vec(), 512, 82)
            .await
            .unwrap_err();
        assert!(matches!(err, AppError::Validation(_)));
    }

    #[test]
    fn relative_path_blocks_traversal() {
        assert!(validate_relative_path("2026/12/file.jpg").is_ok());
        assert!(validate_relative_path("../secret.txt").is_err());
        assert!(validate_relative_path("2026/../../etc/passwd").is_err());
        assert!(validate_relative_path("/etc/passwd").is_err());
        assert!(validate_relative_path("./2026/file.jpg").is_err());
        assert!(validate_relative_path("").is_err());
    }
}
