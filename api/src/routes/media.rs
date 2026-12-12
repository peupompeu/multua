use axum::Json;
use axum::body::Body;
use axum::extract::{Path, State};
use axum::http::header;
use axum::response::Response;
use base64::Engine;
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::json;
use uuid::Uuid;

use super::clone::require_clone;
use crate::AppState;
use crate::auth::{self, AuthUser};
use crate::error::{AppError, AppResult};
use crate::media::{self, Inference, Modality, PolicyInput, Reference};

#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct MediaJob {
    pub id: Uuid,
    pub modality: String,
    pub prompt: String,
    pub status: String,
    pub provider: Option<String>,
    pub result_mime: Option<String>,
    pub error: Option<String>,
    pub created_at: DateTime<Utc>,
    pub finished_at: Option<DateTime<Utc>>,
}

const JOB_COLS: &str = "id, modality, prompt, status, provider, result_mime, error, created_at, finished_at";
const MAX_REFERENCE_BYTES: usize = 15 * 1024 * 1024;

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

    let refs = load_references(&st, c.id).await?;
    if let Some(missing) = Inference::missing_references(modality, &refs) {
        return Err(AppError::PolicyBlocked(vec![missing.to_string()]));
    }

    let (status, provider, error) = match &st.inference {
        Some(inf) => ("queued", Some(inf.name().to_string()), None),
        None => ("failed", None, Some("serviço de inferência não configurado (INFERENCE_URL)".to_string())),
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

    if let Some(inf) = st.inference.clone() {
        tokio::spawn(run_job(st.clone(), inf, job.id, c.id, modality, job.prompt.clone(), refs));
    }
    Ok(Json(job))
}

async fn run_job(st: AppState, inf: Inference, job_id: Uuid, clone_id: Uuid, modality: Modality, prompt: String, refs: Vec<Reference>) {
    let _ = sqlx::query("UPDATE media_jobs SET status = 'running', started_at = now() WHERE id = $1")
        .bind(job_id)
        .execute(&st.db)
        .await;
    let result = inf.generate(modality, &prompt, &clone_id.to_string(), &refs).await;
    let q = match result {
        Ok((mime, data)) => sqlx::query(
            "UPDATE media_jobs SET status = 'done', result_mime = $2, result = $3, finished_at = now() WHERE id = $1",
        )
        .bind(job_id)
        .bind(mime)
        .bind(data),
        Err(e) => {
            tracing::warn!(%job_id, error = %e, "geração falhou");
            sqlx::query("UPDATE media_jobs SET status = 'failed', error = $2, finished_at = now() WHERE id = $1")
                .bind(job_id)
                .bind(e.to_string())
        }
    };
    if let Err(e) = q.execute(&st.db).await {
        tracing::error!(%job_id, error = %e, "não consegui salvar o resultado");
    }
}

/// Baixa o arquivo gerado. Só o dono do clone.
pub async fn file(State(st): State<AppState>, AuthUser(u): AuthUser, Path(id): Path<Uuid>) -> AppResult<Response> {
    let c = require_clone(&st, u.id).await?;
    let row: Option<(Option<String>, Option<Vec<u8>>)> =
        sqlx::query_as("SELECT result_mime, result FROM media_jobs WHERE id = $1 AND clone_id = $2")
            .bind(id)
            .bind(c.id)
            .fetch_optional(&st.db)
            .await?;
    let Some((Some(mime), Some(data))) = row else {
        return Err(AppError::NotFound);
    };
    Response::builder()
        .header(header::CONTENT_TYPE, mime)
        .header(header::CACHE_CONTROL, "private, max-age=3600")
        .body(Body::from(data))
        .map_err(|e| AppError::Other(e.into()))
}

// Referências -------------------------------------------------------------

#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct ReferenceMeta {
    pub id: Uuid,
    pub kind: String,
    pub mime: String,
    pub bytes: i32,
    pub transcript: Option<String>,
    pub source: String,
    pub created_at: DateTime<Utc>,
}

async fn load_references(st: &AppState, clone_id: Uuid) -> AppResult<Vec<Reference>> {
    let rows: Vec<(String, Vec<u8>, Option<String>)> = sqlx::query_as(
        "SELECT kind, data, transcript FROM media_references WHERE clone_id = $1 ORDER BY created_at DESC",
    )
    .bind(clone_id)
    .fetch_all(&st.db)
    .await?;
    Ok(rows.into_iter().map(|(kind, data, transcript)| Reference { kind, data, transcript }).collect())
}

pub async fn list_references(State(st): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Vec<ReferenceMeta>>> {
    let c = require_clone(&st, u.id).await?;
    Ok(Json(
        sqlx::query_as(
            "SELECT id, kind, mime, octet_length(data) AS bytes, transcript, source, created_at
             FROM media_references WHERE clone_id = $1 ORDER BY created_at DESC",
        )
        .bind(c.id)
        .fetch_all(&st.db)
        .await?,
    ))
}

#[derive(Deserialize)]
pub struct ReferenceBody {
    pub kind: String,
    pub mime: String,
    pub data_b64: String,
    pub transcript: Option<String>,
}

pub async fn add_reference(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<ReferenceBody>) -> AppResult<Json<ReferenceMeta>> {
    let c = require_clone(&st, u.id).await?;
    let ok_mime = match b.kind.as_str() {
        "voice" => b.mime.starts_with("audio/"),
        "face" => matches!(b.mime.as_str(), "image/png" | "image/jpeg" | "image/webp"),
        _ => return Err(AppError::BadRequest("tipo deve ser voice ou face".into())),
    };
    if !ok_mime {
        return Err(AppError::BadRequest("formato de arquivo não aceito para este tipo".into()));
    }
    let data = base64::engine::general_purpose::STANDARD
        .decode(b.data_b64.trim())
        .map_err(|_| AppError::BadRequest("arquivo inválido".into()))?;
    if data.is_empty() || data.len() > MAX_REFERENCE_BYTES {
        return Err(AppError::BadRequest("arquivo vazio ou maior que 15 MB".into()));
    }
    // Sem transcrição, tenta transcrever a voz (Whisper) para melhorar a clonagem.
    let mut transcript = b.transcript.filter(|t| !t.trim().is_empty());
    if transcript.is_none() && b.kind == "voice"
        && let Some(inf) = &st.inference {
            transcript = inf.transcribe(&data).await.ok().filter(|t| !t.trim().is_empty());
        }
    let meta: ReferenceMeta = sqlx::query_as(
        "INSERT INTO media_references (id, clone_id, kind, mime, data, transcript) VALUES ($1, $2, $3, $4, $5, $6)
         RETURNING id, kind, mime, octet_length(data) AS bytes, transcript, source, created_at",
    )
    .bind(Uuid::new_v4())
    .bind(c.id)
    .bind(&b.kind)
    .bind(&b.mime)
    .bind(data)
    .bind(transcript)
    .fetch_one(&st.db)
    .await?;
    auth::audit(&st.db, Some(u.id), "media.reference.add", Some(meta.id.to_string()), json!({ "kind": meta.kind })).await;
    Ok(Json(meta))
}

pub async fn delete_reference(State(st): State<AppState>, AuthUser(u): AuthUser, Path(id): Path<Uuid>) -> AppResult<Json<serde_json::Value>> {
    let c = require_clone(&st, u.id).await?;
    let r = sqlx::query("DELETE FROM media_references WHERE id = $1 AND clone_id = $2")
        .bind(id)
        .bind(c.id)
        .execute(&st.db)
        .await?;
    if r.rows_affected() == 0 {
        return Err(AppError::NotFound);
    }
    auth::audit(&st.db, Some(u.id), "media.reference.delete", Some(id.to_string()), json!({})).await;
    Ok(Json(json!({ "ok": true })))
}
