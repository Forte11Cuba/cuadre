use argon2::{
    password_hash::{rand_core::OsRng as ArgonOsRng, PasswordHash, PasswordHasher, PasswordVerifier, SaltString},
    Argon2,
};
use axum::{
    extract::{FromRef, FromRequestParts, State},
    http::{header::AUTHORIZATION, request::Parts, StatusCode},
    Json,
};
use chrono::{DateTime, Duration, Utc};
use jsonwebtoken::{decode, encode, Algorithm, DecodingKey, EncodingKey, Header, Validation};
use rand::{rngs::OsRng, RngCore};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use uuid::Uuid;

use crate::{error::AppError, AppState};

pub const ACCESS_TOKEN_TTL_SECS: i64 = 15 * 60;
pub const REFRESH_TOKEN_TTL_DAYS: i64 = 30;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, sqlx::Type)]
#[sqlx(type_name = "user_role", rename_all = "lowercase")]
#[serde(rename_all = "lowercase")]
pub enum UserRole {
    Admin,
    Partner,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UserPublic {
    pub id: Uuid,
    pub username: String,
    pub display_name: String,
    pub role: UserRole,
}

#[derive(Debug, Clone)]
pub struct AuthUser {
    pub id: Uuid,
    pub username: String,
    pub display_name: String,
    pub role: UserRole,
}

impl From<AuthUser> for UserPublic {
    fn from(user: AuthUser) -> Self {
        Self {
            id: user.id,
            username: user.username,
            display_name: user.display_name,
            role: user.role,
        }
    }
}

impl<S> FromRequestParts<S> for AuthUser
where
    AppState: FromRef<S>,
    S: Send + Sync,
{
    type Rejection = AppError;

    async fn from_request_parts(parts: &mut Parts, state: &S) -> Result<Self, Self::Rejection> {
        let app_state = AppState::from_ref(state);
        let auth_header = parts
            .headers
            .get(AUTHORIZATION)
            .and_then(|v| v.to_str().ok())
            .ok_or_else(|| AppError::Unauthorized("Falta el header Authorization.".into()))?;

        let token = auth_header
            .strip_prefix("Bearer ")
            .or_else(|| auth_header.strip_prefix("bearer "))
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .ok_or_else(|| AppError::Unauthorized("Formato de token Bearer inválido.".into()))?;

        let claims = decode_access_token(token, &app_state.config.jwt_secret)?;

        Ok(AuthUser {
            id: claims.sub,
            username: claims.username,
            display_name: claims.display_name,
            role: claims.role,
        })
    }
}

/// Extractor that requires the authenticated user to have `UserRole::Admin`.
#[derive(Debug, Clone)]
pub struct RequireAdmin(pub AuthUser);

impl<S> FromRequestParts<S> for RequireAdmin
where
    AppState: FromRef<S>,
    S: Send + Sync,
{
    type Rejection = AppError;

    async fn from_request_parts(parts: &mut Parts, state: &S) -> Result<Self, Self::Rejection> {
        let user = AuthUser::from_request_parts(parts, state).await?;
        if user.role != UserRole::Admin {
            return Err(AppError::Forbidden(
                "Solo el administrador puede realizar esta acción.".into(),
            ));
        }
        Ok(RequireAdmin(user))
    }
}

#[derive(Debug, Serialize, Deserialize)]
pub struct JwtClaims {
    pub sub: Uuid,
    pub username: String,
    pub display_name: String,
    pub role: UserRole,
    pub iat: i64,
    pub exp: i64,
}

#[derive(Debug, Deserialize)]
pub struct LoginRequest {
    pub username: String,
    pub password: String,
    pub device_label: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct RefreshRequest {
    pub refresh_token: String,
}

#[derive(Debug, Deserialize)]
pub struct LogoutRequest {
    pub refresh_token: Option<String>,
    pub fcm_token: Option<String>,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct AuthResponse {
    pub access_token: String,
    pub refresh_token: String,
    pub expires_in_secs: i64,
    pub user: UserPublic,
}

#[derive(sqlx::FromRow)]
struct UserRow {
    id: Uuid,
    username: String,
    display_name: String,
    role: UserRole,
    password_hash: String,
    is_active: bool,
}

#[derive(sqlx::FromRow)]
struct RefreshTokenRow {
    id: Uuid,
    user_id: Uuid,
    device_label: Option<String>,
    expires_at: DateTime<Utc>,
    revoked_at: Option<DateTime<Utc>>,
    username: String,
    display_name: String,
    role: UserRole,
    is_active: bool,
}

/// Hash a plaintext password with Argon2id on a blocking thread.
pub async fn hash_password(password: &str) -> Result<String, AppError> {
    let password = password.to_owned();
    tokio::task::spawn_blocking(move || hash_password_sync(&password))
        .await
        .map_err(|e| AppError::Internal(format!("password hash task failed: {e}")))?
}

/// Verify a plaintext password against an Argon2id PHC hash on a blocking thread.
pub async fn verify_password(password: &str, password_hash: &str) -> Result<bool, AppError> {
    let password = password.to_owned();
    let password_hash = password_hash.to_owned();
    tokio::task::spawn_blocking(move || verify_password_sync(&password, &password_hash))
        .await
        .map_err(|e| AppError::Internal(format!("password verify task failed: {e}")))?
}

fn hash_password_sync(password: &str) -> Result<String, AppError> {
    let salt = SaltString::generate(&mut ArgonOsRng);
    Argon2::default()
        .hash_password(password.as_bytes(), &salt)
        .map(|h| h.to_string())
        .map_err(|e| AppError::Internal(format!("argon2 hash error: {e}")))
}

fn verify_password_sync(password: &str, password_hash: &str) -> Result<bool, AppError> {
    let parsed = PasswordHash::new(password_hash)
        .map_err(|e| AppError::Internal(format!("invalid password hash format: {e}")))?;
    Ok(Argon2::default()
        .verify_password(password.as_bytes(), &parsed)
        .is_ok())
}

pub fn generate_access_token(user: &UserPublic, secret: &str) -> Result<String, AppError> {
    let now = Utc::now().timestamp();
    let claims = JwtClaims {
        sub: user.id,
        username: user.username.clone(),
        display_name: user.display_name.clone(),
        role: user.role,
        iat: now,
        exp: now + ACCESS_TOKEN_TTL_SECS,
    };

    encode(
        &Header::new(Algorithm::HS256),
        &claims,
        &EncodingKey::from_secret(secret.as_bytes()),
    )
    .map_err(|e| AppError::Internal(format!("jwt encode error: {e}")))
}

pub fn decode_access_token(token: &str, secret: &str) -> Result<JwtClaims, AppError> {
    let mut validation = Validation::new(Algorithm::HS256);
    validation.validate_exp = true;

    decode::<JwtClaims>(
        token,
        &DecodingKey::from_secret(secret.as_bytes()),
        &validation,
    )
    .map(|data| data.claims)
    .map_err(|_| AppError::Unauthorized("Token de acceso inválido o expirado.".into()))
}

pub fn generate_refresh_token() -> String {
    let mut bytes = [0u8; 32];
    OsRng.fill_bytes(&mut bytes);
    format!("rt_{}", hex::encode(bytes))
}

pub fn hash_token(token: &str) -> String {
    let digest = Sha256::digest(token.as_bytes());
    hex::encode(digest)
}

/// `POST /api/auth/login`
pub async fn login(
    State(state): State<AppState>,
    Json(req): Json<LoginRequest>,
) -> Result<Json<AuthResponse>, AppError> {
    let username = req.username.trim();
    if username.is_empty() || req.password.is_empty() {
        return Err(AppError::Validation(
            "Usuario y contraseña requeridos.".into(),
        ));
    }

    let user = sqlx::query_as::<_, UserRow>(
        "SELECT id, username, display_name, role, password_hash, is_active
         FROM users
         WHERE username = $1",
    )
    .bind(username)
    .fetch_optional(&state.pool)
    .await?
    .ok_or(AppError::InvalidCredentials)?;

    if !user.is_active {
        return Err(AppError::Forbidden("Usuario desactivado.".into()));
    }

    let valid = verify_password(&req.password, &user.password_hash).await?;
    if !valid {
        return Err(AppError::InvalidCredentials);
    }

    let user_public = UserPublic {
        id: user.id,
        username: user.username,
        display_name: user.display_name,
        role: user.role,
    };

    let access_token = generate_access_token(&user_public, &state.config.jwt_secret)?;
    let refresh_token = generate_refresh_token();
    let token_hash = hash_token(&refresh_token);
    let expires_at = Utc::now() + Duration::days(REFRESH_TOKEN_TTL_DAYS);
    let device_label = req
        .device_label
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned);

    sqlx::query(
        "INSERT INTO refresh_tokens (user_id, token_hash, device_label, expires_at)
         VALUES ($1, $2, $3, $4)",
    )
    .bind(user_public.id)
    .bind(token_hash)
    .bind(device_label)
    .bind(expires_at)
    .execute(&state.pool)
    .await?;

    Ok(Json(AuthResponse {
        access_token,
        refresh_token,
        expires_in_secs: ACCESS_TOKEN_TTL_SECS,
        user: user_public,
    }))
}

/// `POST /api/auth/refresh` (with atomic refresh-token rotation).
pub async fn refresh(
    State(state): State<AppState>,
    Json(req): Json<RefreshRequest>,
) -> Result<Json<AuthResponse>, AppError> {
    let raw_token = req.refresh_token.trim();
    if raw_token.is_empty() {
        return Err(AppError::Validation("refresh_token requerido.".into()));
    }

    let incoming_hash = hash_token(raw_token);
    let mut tx = state.pool.begin().await?;

    let row = sqlx::query_as::<_, RefreshTokenRow>(
        "SELECT rt.id, rt.user_id, rt.device_label, rt.expires_at, rt.revoked_at,
                u.username, u.display_name, u.role, u.is_active
         FROM refresh_tokens rt
         JOIN users u ON u.id = rt.user_id
         WHERE rt.token_hash = $1
         FOR UPDATE OF rt",
    )
    .bind(&incoming_hash)
    .fetch_optional(&mut *tx)
    .await?
    .ok_or_else(|| AppError::Unauthorized("Refresh token inválido.".into()))?;

    if row.revoked_at.is_some() {
        return Err(AppError::Unauthorized("Refresh token revocado.".into()));
    }

    if row.expires_at <= Utc::now() {
        return Err(AppError::Unauthorized("Refresh token expirado.".into()));
    }

    if !row.is_active {
        return Err(AppError::Forbidden("Usuario desactivado.".into()));
    }

    sqlx::query("UPDATE refresh_tokens SET revoked_at = now() WHERE id = $1")
        .bind(row.id)
        .execute(&mut *tx)
        .await?;

    let new_refresh_token = generate_refresh_token();
    let new_hash = hash_token(&new_refresh_token);
    let new_expires_at = Utc::now() + Duration::days(REFRESH_TOKEN_TTL_DAYS);

    sqlx::query(
        "INSERT INTO refresh_tokens (user_id, token_hash, device_label, expires_at)
         VALUES ($1, $2, $3, $4)",
    )
    .bind(row.user_id)
    .bind(new_hash)
    .bind(row.device_label)
    .bind(new_expires_at)
    .execute(&mut *tx)
    .await?;

    tx.commit().await?;

    let user_public = UserPublic {
        id: row.user_id,
        username: row.username,
        display_name: row.display_name,
        role: row.role,
    };
    let access_token = generate_access_token(&user_public, &state.config.jwt_secret)?;

    Ok(Json(AuthResponse {
        access_token,
        refresh_token: new_refresh_token,
        expires_in_secs: ACCESS_TOKEN_TTL_SECS,
        user: user_public,
    }))
}

/// `POST /api/auth/logout`
pub async fn logout(
    State(state): State<AppState>,
    user: AuthUser,
    Json(req): Json<LogoutRequest>,
) -> Result<StatusCode, AppError> {
    if let Some(rt) = req
        .refresh_token
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        let token_hash = hash_token(rt);
        sqlx::query(
            "UPDATE refresh_tokens
             SET revoked_at = now()
             WHERE token_hash = $1 AND user_id = $2 AND revoked_at IS NULL",
        )
        .bind(token_hash)
        .bind(user.id)
        .execute(&state.pool)
        .await?;
    }

    if let Some(fcm) = req
        .fcm_token
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        sqlx::query("DELETE FROM device_tokens WHERE fcm_token = $1 AND user_id = $2")
            .bind(fcm)
            .bind(user.id)
            .execute(&state.pool)
            .await?;
    }

    Ok(StatusCode::NO_CONTENT)
}

/// `GET /api/auth/me`
pub async fn me(user: AuthUser) -> Json<UserPublic> {
    Json(UserPublic::from(user))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn password_hash_and_verify_roundtrip() {
        let hash = hash_password_sync("super-secret-123").expect("hash");
        assert!(hash.starts_with("$argon2id$"));
        assert!(verify_password_sync("super-secret-123", &hash).expect("verify"));
        assert!(!verify_password_sync("wrong-password", &hash).expect("verify"));
    }

    #[test]
    fn jwt_encode_and_decode_roundtrip() {
        let user = UserPublic {
            id: Uuid::new_v4(),
            username: "partner".into(),
            display_name: "Socio Cuba".into(),
            role: UserRole::Partner,
        };
        let secret = "test-secret-with-enough-length";
        let token = generate_access_token(&user, secret).expect("encode");
        let claims = decode_access_token(&token, secret).expect("decode");

        assert_eq!(claims.sub, user.id);
        assert_eq!(claims.username, "partner");
        assert_eq!(claims.role, UserRole::Partner);
        assert!(decode_access_token(&token, "different-secret-with-enough-length").is_err());
    }

    #[test]
    fn refresh_token_format_and_hash() {
        let rt1 = generate_refresh_token();
        let rt2 = generate_refresh_token();
        assert!(rt1.starts_with("rt_"));
        assert_ne!(rt1, rt2);
        assert_eq!(hash_token(&rt1).len(), 64);
    }
}
