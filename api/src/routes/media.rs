use axum::Json;
use axum::extract::State;
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::json;
use uuid::Uuid;

use super::clone::require_clone;
use crate::AppState;
use crate::auth::{self, AuthUser};
use crate::error::{AppError, AppResult};
use crate::media::{self, Modality, PolicyInput};

#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct MediaJob {
    pub id: Uuid,
    pub modality: String,
    pub prompt: String,
    pub status: String,
    pub provider: Option<String>,
    pub result_url: Option<String>,
    pub error: Option<String>,
    pub created_at: DateTime<Utc>,
}

const JOB_COLS: &str = "id, modality, prompt, status, provider, result_url, error, created_at";

pub async fn list(State(st): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Vec<MediaJob>>> {
    let c = require_clone(&st, u.id).await?;
    Ok(Json(
        sqlx::query_as(&format!("SELECT {JOB_COLS} FROM media_jobs WHERE clone_id = $1 ORDER BY created_at DESC"))
            .bind(c.id)
            .fetch_all(&st.db)
            .await?,
    ))
}

#[derive(Deserialize)]
pub struct GenerateBody {
    pub modality: String,
    pub prompt: String,
}

pub async fn generate(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<GenerateBody>) -> AppResult<Json<MediaJob>> {
    let c = require_clone(&st, u.id).await?;
    let modality = Modality::parse(&b.modality).ok_or_else(|| AppError::BadRequest("modalidade inválida".into()))?;
    let has_consent: Option<(Uuid,)> = sqlx::query_as(
        "SELECT id FROM consents WHERE clone_id = $1 AND modality = $2 AND revoked_at IS NULL AND terms_version = $3",
    )
    .bind(c.id)
    .bind(modality.as_str())
    .bind(&st.config.consent_terms_version)
    .fetch_optional(&st.db)
    .await?;

    let policy = media::check_policy(&PolicyInput {
        identity_status: &u.identity_status,
        has_active_consent: has_consent.is_some(),
        requester_is_owner: c.owner_id == u.id,
        prompt: &b.prompt,
    });
    if let Err(reasons) = policy {
        auth::audit(&st.db, Some(u.id), "media.blocked", Some(c.id.to_string()), json!({ "modality": modality, "reasons": reasons })).await;
        return Err(AppError::PolicyBlocked(reasons));
    }

    let (status, provider, error) = match media::provider_for(modality) {
        Some(p) => ("queued", Some(p.to_string()), None),
        None => ("failed", None, Some("nenhum provedor de geração configurado ainda".to_string())),
    };
    let job: MediaJob = sqlx::query_as(&format!(
        "INSERT INTO media_jobs (id, clone_id, requested_by, modality, prompt, status, provider, error)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8) RETURNING {JOB_COLS}"
    ))
    .bind(Uuid::new_v4())
    .bind(c.id)
    .bind(u.id)
    .bind(modality.as_str())
    .bind(b.prompt.trim())
    .bind(status)
    .bind(provider)
    .bind(error)
    .fetch_one(&st.db)
    .await?;
    auth::audit(&st.db, Some(u.id), "media.request", Some(job.id.to_string()), json!({ "modality": modality })).await;
    Ok(Json(job))
}
