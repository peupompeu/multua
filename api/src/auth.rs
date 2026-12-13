//! Contas, senhas e sessões (token Bearer opaco, guardado como hash SHA-256).

use argon2::password_hash::rand_core::OsRng;
use argon2::password_hash::{PasswordHash, PasswordHasher, PasswordVerifier, SaltString};
use argon2::Argon2;
use axum::extract::FromRequestParts;
use axum::http::HeaderMap;
use axum::http::header::AUTHORIZATION;
use axum::http::request::Parts;
use chrono::{DateTime, Duration, Utc};
use serde::Serialize;
use sha2::{Digest, Sha256};
use uuid::Uuid;

use crate::config::Config;
use crate::error::{AppError, AppResult};
use crate::AppState;

pub const SESSION_DAYS: i64 = 30;

#[derive(Debug, Clone, Serialize, sqlx::FromRow)]
pub struct User {
    pub id: Uuid,
    pub email: String,
    pub name: String,
    pub role: String,
    pub status: String,
    pub identity_status: String,
    pub created_at: DateTime<Utc>,
}

impl User {
    pub fn is_admin(&self) -> bool {
        self.role == "admin"
    }
}

pub fn hash_password(password: &str) -> AppResult<String> {
    let salt = SaltString::generate(&mut OsRng);
    Argon2::default()
        .hash_password(password.as_bytes(), &salt)
        .map(|h| h.to_string())
        .map_err(|e| AppError::Other(anyhow::anyhow!("hash de senha falhou: {e}")))
}

pub fn verify_password(password: &str, hash: &str) -> bool {
    PasswordHash::new(hash)
        .map(|parsed| Argon2::default().verify_password(password.as_bytes(), &parsed).is_ok())
        .unwrap_or(false)
}

/// Gera um token de sessão aleatório (244 bits de entropia do SO via UUID v4).
pub fn new_session_token() -> String {
    format!("mlt_{}{}", Uuid::new_v4().simple(), Uuid::new_v4().simple())
}

pub fn hash_token(token: &str) -> String {
    hex::encode(Sha256::digest(token.as_bytes()))
}

/// Código numérico de 6 dígitos para recuperação de senha, sorteado sem viés pelo gerador do SO.
pub fn new_reset_code() -> String {
    use argon2::password_hash::rand_core::RngCore;
    // Maior múltiplo de 1.000.000 que cabe em u32: descarta o resto para não favorecer dígitos.
    const LIMIT: u32 = u32::MAX - (u32::MAX % 1_000_000);
    loop {
        let n = OsRng.next_u32();
        if n < LIMIT {
            return format!("{:06}", n % 1_000_000);
        }
    }
}

/// Hash do código ligado ao usuário: o mesmo código de outra pessoa não confere.
pub fn hash_reset_code(user_id: Uuid, code: &str) -> String {
    hash_token(&format!("{user_id}:{code}"))
}

pub fn normalize_email(email: &str) -> String {
    email.trim().to_lowercase()
}

pub async fn create_session(db: &sqlx::PgPool, user_id: Uuid) -> AppResult<String> {
    let token = new_session_token();
    sqlx::query("INSERT INTO sessions (id, user_id, token_hash, expires_at) VALUES ($1, $2, $3, $4)")
        .bind(Uuid::new_v4())
        .bind(user_id)
        .bind(hash_token(&token))
        .bind(Utc::now() + Duration::days(SESSION_DAYS))
        .execute(db)
        .await?;
    Ok(token)
}

pub async fn audit(db: &sqlx::PgPool, actor: Option<Uuid>, action: &str, target: Option<String>, meta: serde_json::Value) {
    let res = sqlx::query("INSERT INTO audit_log (id, actor_id, action, target, meta) VALUES ($1, $2, $3, $4, $5)")
        .bind(Uuid::new_v4())
        .bind(actor)
        .bind(action)
        .bind(target)
        .bind(meta)
        .execute(db)
        .await;
    if let Err(e) = res {
        tracing::warn!(error = ?e, action, "falha ao gravar auditoria");
    }
}

/// Cria o admin inicial a partir de ADMIN_EMAIL / ADMIN_PASSWORD, se ainda não existir.
pub async fn ensure_bootstrap_admin(db: &sqlx::PgPool, config: &Config) -> AppResult<()> {
    let Some((email, password)) = &config.bootstrap_admin else { return Ok(()) };
    let email = normalize_email(email);
    let exists: Option<(Uuid,)> = sqlx::query_as("SELECT id FROM users WHERE email = $1")
        .bind(&email)
        .fetch_optional(db)
        .await?;
    if exists.is_none() {
        sqlx::query("INSERT INTO users (id, email, name, password_hash, role) VALUES ($1, $2, 'Admin', $3, 'admin')")
            .bind(Uuid::new_v4())
            .bind(&email)
            .bind(hash_password(password)?)
            .execute(db)
            .await?;
        tracing::info!("admin inicial criado: {email}");
    }
    Ok(())
}

/// Usuário autenticado e ativo.
pub struct AuthUser(pub User);

/// Usuário autenticado com papel de admin (backoffice).
pub struct AdminUser(pub User);

pub fn bearer_token(headers: &HeaderMap) -> Option<&str> {
    headers
        .get(AUTHORIZATION)?
        .to_str()
        .ok()?
        .strip_prefix("Bearer ")
        .map(str::trim)
}

impl FromRequestParts<AppState> for AuthUser {
    type Rejection = AppError;

    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, Self::Rejection> {
        let token = bearer_token(&parts.headers).ok_or(AppError::Unauthorized)?;
        let user: Option<User> = sqlx::query_as(
            "SELECT u.id, u.email, u.name, u.role, u.status, u.identity_status, u.created_at
             FROM sessions s JOIN users u ON u.id = s.user_id
             WHERE s.token_hash = $1 AND s.expires_at > now()",
        )
        .bind(hash_token(token))
        .fetch_optional(&state.db)
        .await?;
        let user = user.ok_or(AppError::Unauthorized)?;
        if user.status != "active" {
            return Err(AppError::Forbidden("conta suspensa".into()));
        }
        Ok(AuthUser(user))
    }
}

impl FromRequestParts<AppState> for AdminUser {
    type Rejection = AppError;

    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, Self::Rejection> {
        let AuthUser(user) = AuthUser::from_request_parts(parts, state).await?;
        if !user.is_admin() {
            return Err(AppError::Forbidden("apenas administradores".into()));
        }
        Ok(AdminUser(user))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn password_roundtrip() {
        let h = hash_password("segredo-forte").unwrap();
        assert!(verify_password("segredo-forte", &h));
        assert!(!verify_password("outra", &h));
    }

    #[test]
    fn reset_codes_are_six_digits_and_bound_to_user() {
        for _ in 0..200 {
            let c = new_reset_code();
            assert_eq!(c.len(), 6);
            assert!(c.chars().all(|ch| ch.is_ascii_digit()));
        }
        let (a, b) = (Uuid::new_v4(), Uuid::new_v4());
        assert_ne!(hash_reset_code(a, "123456"), hash_reset_code(b, "123456"));
        assert_eq!(hash_reset_code(a, "123456"), hash_reset_code(a, "123456"));
    }

    #[test]
    fn tokens_are_unique_and_hashed() {
        let a = new_session_token();
        let b = new_session_token();
        assert_ne!(a, b);
        assert!(a.starts_with("mlt_"));
        assert_eq!(hash_token(&a).len(), 64);
        assert_ne!(hash_token(&a), a);
    }
}
