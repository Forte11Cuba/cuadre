use std::env;
use std::path::PathBuf;
use thiserror::Error;

#[derive(Debug, Error)]
pub enum ConfigError {
    #[error("missing required environment variable: {0}")]
    MissingEnv(&'static str),
    #[error("invalid environment variable {0}: {1}")]
    InvalidEnv(&'static str, String),
}

#[derive(Debug, Clone)]
pub struct Config {
    pub database_url: String,
    pub bind_addr: String,
    pub jwt_secret: String,
    pub uploads_dir: PathBuf,
    pub cors_allowed_origins: Vec<String>,
    pub init_admin_user: Option<String>,
    pub init_admin_pass: Option<String>,
    pub init_partner_user: Option<String>,
    pub init_partner_pass: Option<String>,
    pub fcm_project_id: Option<String>,
    pub fcm_service_account_path: Option<PathBuf>,
}

impl Config {
    /// Load configuration from environment variables.
    pub fn from_env() -> Result<Self, ConfigError> {
        let database_url = required_non_empty("DATABASE_URL")?;
        let bind_addr = optional_non_empty("BIND_ADDR").unwrap_or_else(|| "0.0.0.0:8080".into());
        let jwt_secret = required_non_empty("JWT_SECRET")?;
        if jwt_secret.len() < 16 {
            return Err(ConfigError::InvalidEnv(
                "JWT_SECRET",
                "must be at least 16 characters".into(),
            ));
        }

        let uploads_dir = PathBuf::from(
            optional_non_empty("UPLOADS_DIR").unwrap_or_else(|| "/data/uploads".into()),
        );

        let cors_allowed_origins = optional_non_empty("CORS_ALLOWED_ORIGINS")
            .map(|raw| {
                raw.split(',')
                    .map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty())
                    .collect()
            })
            .unwrap_or_default();

        let fcm_project_id = optional_non_empty("FCM_PROJECT_ID");
        let fcm_service_account_path =
            optional_non_empty("FCM_SERVICE_ACCOUNT_PATH").map(PathBuf::from);

        Ok(Self {
            database_url,
            bind_addr,
            jwt_secret,
            uploads_dir,
            cors_allowed_origins,
            init_admin_user: optional_non_empty("INIT_ADMIN_USER"),
            init_admin_pass: optional_non_empty("INIT_ADMIN_PASS"),
            init_partner_user: optional_non_empty("INIT_PARTNER_USER"),
            init_partner_pass: optional_non_empty("INIT_PARTNER_PASS"),
            fcm_project_id,
            fcm_service_account_path,
        })
    }
}

fn required_non_empty(key: &'static str) -> Result<String, ConfigError> {
    optional_non_empty(key).ok_or(ConfigError::MissingEnv(key))
}

fn optional_non_empty(key: &'static str) -> Option<String> {
    env::var(key)
        .ok()
        .map(|v| v.trim().to_string())
        .filter(|v| !v.is_empty())
}
