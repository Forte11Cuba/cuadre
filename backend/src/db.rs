use sqlx::{postgres::PgPoolOptions, PgPool};

use crate::{
    auth::{hash_password, UserRole},
    config::Config,
    error::AppError,
};

/// Create a PostgreSQL connection pool and run embedded SQLx migrations.
pub async fn connect_and_migrate(database_url: &str) -> Result<PgPool, sqlx::Error> {
    let pool = PgPoolOptions::new()
        .max_connections(10)
        .connect(database_url)
        .await?;

    sqlx::migrate!("./migrations").run(&pool).await?;
    Ok(pool)
}

/// Seed the initial `admin` and `partner` users when `users` is empty.
pub async fn seed_initial_users(pool: &PgPool, config: &Config) -> Result<(), AppError> {
    let count: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM users")
        .fetch_one(pool)
        .await?;

    if count > 0 {
        return Ok(());
    }

    let mut seeded_any = false;

    if let (Some(username), Some(password)) = (&config.init_admin_user, &config.init_admin_pass) {
        insert_seed_user(pool, username, "Administrador", UserRole::Admin, password).await?;
        seeded_any = true;
    }

    if let (Some(username), Some(password)) = (&config.init_partner_user, &config.init_partner_pass)
    {
        insert_seed_user(pool, username, "Socio Cuba", UserRole::Partner, password).await?;
        seeded_any = true;
    }

    if !seeded_any {
        tracing::warn!(
            "users table is empty and INIT_ADMIN_USER/PASS or INIT_PARTNER_USER/PASS are not set"
        );
    }

    Ok(())
}

async fn insert_seed_user(
    pool: &PgPool,
    username: &str,
    display_name: &str,
    role: UserRole,
    password: &str,
) -> Result<(), AppError> {
    let password_hash = hash_password(password).await?;

    sqlx::query(
        "INSERT INTO users (username, display_name, role, password_hash)
         VALUES ($1, $2, $3, $4)
         ON CONFLICT (username) DO NOTHING",
    )
    .bind(username.trim())
    .bind(display_name)
    .bind(role)
    .bind(password_hash)
    .execute(pool)
    .await?;

    tracing::info!(username = %username, ?role, "seeded initial user");
    Ok(())
}
