use axum::Json;
use axum::extract::{Path, State};
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use uuid::Uuid;

use crate::AppState;
use crate::auth::{self, AuthUser};
use crate::error::{AppError, AppResult};
use crate::persona::{self, Persona, SampleRef};

#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct Clone {
    pub id: Uuid,
    pub owner_id: Uuid,
    pub display_name: String,
    pub bio: String,
    pub questionnaire: Value,
    pub persona: Option<Value>,
    pub persona_updated_at: Option<DateTime<Utc>>,
    pub status: String,
    pub onboarded_at: Option<DateTime<Utc>>,
    pub privacy_consented_at: Option<DateTime<Utc>>,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
}

#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct Sample {
    pub id: Uuid,
    pub source: String,
    pub content: String,
    pub created_at: DateTime<Utc>,
}

pub const CLONE_COLS: &str = "id, owner_id, display_name, bio, questionnaire, persona, persona_updated_at, status, onboarded_at, privacy_consented_at, created_at, updated_at";

pub async fn find_clone_of(st: &AppState, owner: Uuid) -> AppResult<Option<Clone>> {
    Ok(sqlx::query_as(&format!("SELECT {CLONE_COLS} FROM clones WHERE owner_id = $1"))
        .bind(owner)
        .fetch_optional(&st.db)
        .await?)
}

pub async fn require_clone(st: &AppState, owner: Uuid) -> AppResult<Clone> {
    find_clone_of(st, owner)
        .await?
        .ok_or_else(|| AppError::BadRequest("crie seu clone primeiro".into()))
}

pub async fn get_mine(State(st): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Option<Clone>>> {
    Ok(Json(find_clone_of(&st, u.id).await?))
}

/// Reset completo: apaga o clone, e as tabelas dele caem em cascata (conversas,
/// amostras, mídia, fontes, consentimentos). A conta e a identidade verificada ficam.
pub async fn remove(State(st): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Value>> {
    let r = sqlx::query("DELETE FROM clones WHERE owner_id = $1").bind(u.id).execute(&st.db).await?;
    auth::audit(&st.db, Some(u.id), "clone.delete", None, json!({ "deleted": r.rows_affected() })).await;
    Ok(Json(json!({ "deleted": r.rows_affected() > 0 })))
}

#[derive(Deserialize)]
pub struct CloneBody {
    pub display_name: Option<String>,
    pub bio: Option<String>,
    pub questionnaire: Option<Value>,
    /// false: o clone nasce no começo da conversa de apresentação e só termina o
    /// onboarding quando ela acaba. Padrão true (criação direta).
    #[serde(default)]
    pub onboarded: Option<bool>,
}

pub async fn create(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<CloneBody>) -> AppResult<Json<Clone>> {
    if find_clone_of(&st, u.id).await?.is_some() {
        return Err(AppError::Conflict("você já tem um clone".into()));
    }
    let name = b.display_name.unwrap_or_else(|| u.name.clone());
    let clone: Clone = sqlx::query_as(&format!(
        "INSERT INTO clones (id, owner_id, display_name, bio, questionnaire, onboarded_at)
         VALUES ($1, $2, $3, $4, $5, CASE WHEN $6 THEN now() END) RETURNING {CLONE_COLS}"
    ))
    .bind(Uuid::new_v4())
    .bind(u.id)
    .bind(name.trim())
    .bind(b.bio.unwrap_or_default())
    .bind(b.questionnaire.unwrap_or_else(|| json!({})))
    .bind(b.onboarded.unwrap_or(true))
    .fetch_one(&st.db)
    .await?;
    auth::audit(&st.db, Some(u.id), "clone.create", Some(clone.id.to_string()), json!({})).await;
    Ok(Json(clone))
}

pub async fn update(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<CloneBody>) -> AppResult<Json<Clone>> {
    let c = require_clone(&st, u.id).await?;
    let clone: Clone = sqlx::query_as(&format!(
        "UPDATE clones SET display_name = $2, bio = $3, questionnaire = $4, updated_at = now() WHERE id = $1 RETURNING {CLONE_COLS}"
    ))
    .bind(c.id)
    .bind(b.display_name.unwrap_or(c.display_name))
    .bind(b.bio.unwrap_or(c.bio))
    .bind(b.questionnaire.unwrap_or(c.questionnaire))
    .fetch_one(&st.db)
    .await?;
    Ok(Json(clone))
}

#[derive(Deserialize)]
pub struct SampleBody {
    pub source: Option<String>,
    pub content: String,
}

pub async fn add_sample(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<SampleBody>) -> AppResult<Json<Sample>> {
    let c = require_clone(&st, u.id).await?;
    if b.content.trim().is_empty() {
        return Err(AppError::BadRequest("a amostra está vazia".into()));
    }
    let s: Sample = sqlx::query_as(
        "INSERT INTO samples (id, clone_id, source, content) VALUES ($1, $2, $3, $4) RETURNING id, source, content, created_at",
    )
    .bind(Uuid::new_v4())
    .bind(c.id)
    .bind(b.source.unwrap_or_else(|| "manual".into()))
    .bind(b.content.trim())
    .fetch_one(&st.db)
    .await?;
    Ok(Json(s))
}

pub async fn list_samples(State(st): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Vec<Sample>>> {
    let c = require_clone(&st, u.id).await?;
    Ok(Json(
        sqlx::query_as("SELECT id, source, content, created_at FROM samples WHERE clone_id = $1 ORDER BY created_at DESC LIMIT 200")
            .bind(c.id)
            .fetch_all(&st.db)
            .await?,
    ))
}

pub async fn delete_sample(State(st): State<AppState>, AuthUser(u): AuthUser, Path(id): Path<Uuid>) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    let r = sqlx::query("DELETE FROM samples WHERE id = $1 AND clone_id = $2")
        .bind(id)
        .bind(c.id)
        .execute(&st.db)
        .await?;
    if r.rows_affected() == 0 {
        return Err(AppError::NotFound);
    }
    Ok(Json(json!({ "ok": true })))
}

/// Extrai a persona a partir do questionário e das amostras, usando o Claude.
pub async fn train(State(st): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Clone>> {
    let c = require_clone(&st, u.id).await?;
    let clone = train_clone(&st, c.id).await?;
    auth::audit(&st.db, Some(u.id), "clone.train", Some(c.id.to_string()), json!({})).await;
    Ok(Json(clone))
}

/// Amostras por fonte usadas no treino: as mais recentes de cada fonte, para uma
/// fonte volumosa (ex.: WhatsApp) não abafar as outras.
const PER_SOURCE: i64 = 400;

/// Gera a persona a partir do questionário e das amostras. Usado pelo botão e pelo
/// retreino automático.
pub async fn train_clone(st: &AppState, clone_id: Uuid) -> AppResult<Clone> {
    let c: Clone = sqlx::query_as(&format!("SELECT {CLONE_COLS} FROM clones WHERE id = $1"))
        .bind(clone_id)
        .fetch_one(&st.db)
        .await?;
    let samples: Vec<(String, String, String)> = sqlx::query_as(
        "SELECT source, kind, content FROM (
             SELECT source, kind, content, created_at,
                    row_number() OVER (PARTITION BY source ORDER BY created_at DESC) AS n
             FROM samples WHERE clone_id = $1
         ) s WHERE n <= $2 ORDER BY source, created_at DESC",
    )
    .bind(c.id)
    .bind(PER_SOURCE)
    .fetch_all(&st.db)
    .await?;
    if samples.is_empty() && c.questionnaire.as_object().is_none_or(|o| o.is_empty()) {
        return Err(AppError::BadRequest("ainda não há nada absorvido nem questionário para treinar".into()));
    }
    sqlx::query("UPDATE clones SET status = 'training' WHERE id = $1").bind(c.id).execute(&st.db).await?;

    let labels: Vec<String> = samples
        .iter()
        .map(|(source, kind, _)| if kind == "speech" { format!("{source} (fala transcrita)") } else { source.clone() })
        .collect();
    let refs: Vec<SampleRef> = samples
        .iter()
        .zip(&labels)
        .map(|((_, _, content), label)| SampleRef { source: label, content })
        .collect();
    let prompt = persona::build_training_prompt(&c.display_name, &c.bio, &c.questionnaire, &refs);
    let result = st
        .llm
        .complete_json(persona::TRAINING_SYSTEM, &prompt, persona::persona_schema())
        .await
        .and_then(|v| {
            serde_json::from_value::<Persona>(v)
                .map_err(|e| AppError::Other(anyhow::anyhow!("persona fora do formato: {e}")))
        });

    let persona = match result {
        Ok(p) => p,
        Err(e) => {
            let back = if c.persona.is_some() { "ready" } else { "draft" };
            sqlx::query("UPDATE clones SET status = $2 WHERE id = $1").bind(c.id).bind(back).execute(&st.db).await?;
            return Err(e);
        }
    };
    Ok(sqlx::query_as(&format!(
        "UPDATE clones SET persona = $2, persona_updated_at = now(), status = 'ready', updated_at = now() WHERE id = $1 RETURNING {CLONE_COLS}"
    ))
    .bind(c.id)
    .bind(serde_json::to_value(&persona).map_err(|e| anyhow::anyhow!(e))?)
    .fetch_one(&st.db)
    .await?)
}

/// Prompt de sistema do clone, para o app rodar a conversa num modelo local (no Mac)
/// sem que as mensagens passem pelo servidor.
pub async fn system_prompt(State(st): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Value>> {
    let clone = require_clone(&st, u.id).await?;
    let persona: Persona = clone
        .persona
        .clone()
        .and_then(|p| serde_json::from_value(p).ok())
        .ok_or_else(|| AppError::BadRequest("treine o clone antes de conversar".into()))?;
    Ok(Json(json!({
        "system": persona::build_system_prompt(&clone.display_name, &persona, "local"),
        "persona_updated_at": clone.persona_updated_at,
    })))
}
