use axum::Json;
use axum::extract::State;
use axum::http::HeaderMap;
use serde::Deserialize;
use serde_json::{Value, json};
use uuid::Uuid;

use crate::AppState;
use crate::auth::{self, AuthUser, User};
use crate::error::{AppError, AppResult};

#[derive(Deserialize)]
pub struct SignupBody {
    pub email: String,
    pub name: String,
    pub password: String,
}

#[derive(Deserialize)]
pub struct LoginBody {
    pub email: String,
    pub password: String,
}

pub async fn signup(State(st): State<AppState>, Json(b): Json<SignupBody>) -> AppResult<Json<Value>> {
    let email = auth::normalize_email(&b.email);
    if !email.contains('@') || b.name.trim().is_empty() {
        return Err(AppError::BadRequest("informe nome e email válidos".into()));
    }
    if b.password.chars().count() < 8 {
        return Err(AppError::BadRequest("a senha precisa ter pelo menos 8 caracteres".into()));
    }
    let id = Uuid::new_v4();
    let res = sqlx::query("INSERT INTO users (id, email, name, password_hash) VALUES ($1, $2, $3, $4)")
        .bind(id)
        .bind(&email)
        .bind(b.name.trim())
        .bind(auth::hash_password(&b.password)?)
        .execute(&st.db)
        .await;
    if let Err(sqlx::Error::Database(e)) = &res
        && e.is_unique_violation() {
            return Err(AppError::Conflict("já existe uma conta com esse email".into()));
        }
    res?;
    auth::audit(&st.db, Some(id), "user.signup", Some(id.to_string()), json!({})).await;
    let token = auth::create_session(&st.db, id).await?;
    let user = load_user(&st, id).await?;
    crate::warmup::wake(&st);
    Ok(Json(json!({ "token": token, "user": user })))
}

pub async fn login(State(st): State<AppState>, Json(b): Json<LoginBody>) -> AppResult<Json<Value>> {
    let email = auth::normalize_email(&b.email);
    let row: Option<(Uuid, String, String)> =
        sqlx::query_as("SELECT id, password_hash, status FROM users WHERE email = $1")
            .bind(&email)
            .fetch_optional(&st.db)
            .await?;
    let Some((id, hash, status)) = row else { return Err(AppError::Unauthorized) };
    if !auth::verify_password(&b.password, &hash) {
        return Err(AppError::Unauthorized);
    }
    if status != "active" {
        return Err(AppError::Forbidden("conta suspensa".into()));
    }
    let token = auth::create_session(&st.db, id).await?;
    let user = load_user(&st, id).await?;
    crate::warmup::wake(&st);
    Ok(Json(json!({ "token": token, "user": user })))
}

pub async fn logout(State(st): State<AppState>, headers: HeaderMap) -> AppResult<Json<Value>> {
    if let Some(token) = auth::bearer_token(&headers) {
        sqlx::query("DELETE FROM sessions WHERE token_hash = $1")
            .bind(auth::hash_token(token))
            .execute(&st.db)
            .await?;
    }
    Ok(Json(json!({ "ok": true })))
}

pub async fn me(State(st): State<AppState>, AuthUser(user): AuthUser) -> Json<User> {
    // O app chama /me ao abrir: boa hora para acordar a GPU antes da primeira ligação.
    crate::warmup::wake(&st);
    Json(user)
}

pub async fn load_user(st: &AppState, id: Uuid) -> AppResult<User> {
    sqlx::query_as("SELECT id, email, name, role, status, identity_status, created_at FROM users WHERE id = $1")
        .bind(id)
        .fetch_optional(&st.db)
        .await?
        .ok_or(AppError::NotFound)
}
