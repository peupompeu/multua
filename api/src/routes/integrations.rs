use axum::Json;
use axum::extract::{Path, State};
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use uuid::Uuid;

use super::clone::require_clone;
use crate::AppState;
use crate::auth::{self, AuthUser};
use crate::error::{AppError, AppResult};
use crate::integrations::{self, CHANNELS, Channel};

#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct Integration {
    pub id: Uuid,
    pub channel: String,
    pub status: String,
    pub reply_mode: String,
    pub external_account_id: Option<String>,
    pub last_sync_at: Option<DateTime<Utc>>,
    pub last_error: Option<String>,
    pub pending_drafts: i64,
    pub created_at: DateTime<Utc>,
}

const COLS: &str = "id, channel, status, reply_mode, external_account_id, last_sync_at, last_error,
    (SELECT count(*) FROM drafts d WHERE d.integration_id = integrations.id AND d.status = 'pending') AS pending_drafts, created_at";

pub async fn catalog() -> Json<&'static [Channel]> {
    Json(CHANNELS)
}

pub async fn list(State(st): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Vec<Integration>>> {
    let c = require_clone(&st, u.id).await?;
    Ok(Json(
        sqlx::query_as(&format!("SELECT {COLS} FROM integrations WHERE clone_id = $1 ORDER BY created_at"))
            .bind(c.id)
            .fetch_all(&st.db)
            .await?,
    ))
}

#[derive(Deserialize)]
pub struct ConnectBody {
    pub channel: String,
}

/// Registra a intenção de conectar um canal. O fluxo OAuth/credenciais de cada canal
/// entra quando o adaptador for implementado; até lá fica em `pending_auth`.
pub async fn connect(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<ConnectBody>) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    let channel = integrations::find(&b.channel).ok_or_else(|| AppError::BadRequest("canal desconhecido".into()))?;
    let integ: Integration = sqlx::query_as(&format!(
        "INSERT INTO integrations (id, clone_id, channel) VALUES ($1, $2, $3)
         ON CONFLICT (clone_id, channel) DO UPDATE SET channel = EXCLUDED.channel RETURNING {COLS}"
    ))
    .bind(Uuid::new_v4())
    .bind(c.id)
    .bind(channel.id)
    .fetch_one(&st.db)
    .await?;
    auth::audit(&st.db, Some(u.id), "integration.connect", Some(integ.id.to_string()), json!({ "channel": channel.id })).await;
    Ok(Json(json!({
        "integration": integ,
        "next_step": match channel.id { "whatsapp" => "credentials", _ => "authorize" },
    })))
}

#[derive(Deserialize)]
pub struct UpdateBody {
    pub reply_mode: Option<String>,
    pub enabled: Option<bool>,
}

pub async fn update(
    State(st): State<AppState>,
    AuthUser(u): AuthUser,
    Path(id): Path<Uuid>,
    Json(b): Json<UpdateBody>,
) -> AppResult<Json<Integration>> {
    let c = require_clone(&st, u.id).await?;
    if let Some(m) = &b.reply_mode
        && m != "draft" && m != "auto" {
            return Err(AppError::BadRequest("reply_mode deve ser draft ou auto".into()));
        }
    let status = b.enabled.map(|e| if e { "pending_auth" } else { "disabled" });
    sqlx::query_as(&format!(
        "UPDATE integrations SET reply_mode = COALESCE($3, reply_mode), status = COALESCE($4, status)
         WHERE id = $1 AND clone_id = $2 RETURNING {COLS}"
    ))
    .bind(id)
    .bind(c.id)
    .bind(b.reply_mode)
    .bind(status)
    .fetch_optional(&st.db)
    .await?
    .map(Json)
    .ok_or(AppError::NotFound)
}

/// O que o servidor oferece de modelos (o app usa para escolher entre local e nuvem).
pub async fn runtime(State(st): State<AppState>) -> Json<Value> {
    Json(json!({
        "llm": st.llm.describe(),
        "inference": st.config.inference_url.is_some(),
        "connectors": st.vault.is_configured(),
    }))
}
