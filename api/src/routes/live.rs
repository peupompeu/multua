//! Conversa ao vivo: a pessoa fala com o próprio clone e ouve a resposta na voz
//! dela. O app manda frase a frase (enquanto o modelo de texto ainda escreve o
//! resto), e cada frase volta como WAV na voz clonada.

use axum::Json;
use axum::extract::State;
use serde::Deserialize;
use serde_json::json;
use uuid::Uuid;

use super::clone::require_clone;
use crate::AppState;
use crate::auth::{self, AuthUser};
use crate::error::{AppError, AppResult};
use crate::media::{self, Modality, PolicyInput};

#[derive(Deserialize)]
pub struct SayBody {
    pub text: String,
}

/// Política de voz e melhor referência da pessoa: (clone, chave, áudio, transcrição).
async fn prepare(st: &AppState, u: &crate::auth::User, text: &str) -> AppResult<(Uuid, String, Vec<u8>, Option<String>)> {
    if text.is_empty() || text.chars().count() > 600 {
        return Err(AppError::BadRequest("frase vazia ou longa demais".into()));
    }
    let c = require_clone(st, u.id).await?;
    let consent: Option<(Uuid,)> = sqlx::query_as(
        "SELECT id FROM consents WHERE clone_id = $1 AND modality = $2 AND revoked_at IS NULL AND terms_version = $3",
    )
    .bind(c.id)
    .bind(Modality::Voice.as_str())
    .bind(&st.config.consent_terms_version)
    .fetch_optional(&st.db)
    .await?;
    if let Err(reasons) = media::check_policy(&PolicyInput {
        identity_status: &u.identity_status,
        has_active_consent: consent.is_some(),
        requester_is_owner: c.owner_id == u.id,
        prompt: text,
    }) {
        return Err(AppError::PolicyBlocked(reasons));
    }
    // Melhor referência: leitura guiada (texto exato) antes da conversa; a mais nova.
    let reference: Option<(Uuid, Vec<u8>, Option<String>)> = sqlx::query_as(
        "SELECT id, data, transcript FROM media_references
         WHERE clone_id = $1 AND kind = 'voice'
         ORDER BY (source = 'voice_reading') DESC, (transcript IS NOT NULL) DESC, created_at DESC
         LIMIT 1",
    )
    .bind(c.id)
    .fetch_optional(&st.db)
    .await?;
    let (ref_id, data, transcript) =
        reference.ok_or_else(|| AppError::PolicyBlocked(vec!["grave algumas frases em Sua voz para o clone falar com ela".into()]))?;
    Ok((c.id, ref_id.to_string(), data, transcript))
}

fn unavailable(e: anyhow::Error) -> AppError {
    AppError::Unavailable(format!("a voz não respondeu: {}", e.to_string().chars().take(160).collect::<String>()))
}

pub async fn say(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<SayBody>) -> AppResult<axum::response::Response> {
    use axum::http::header;
    let text = b.text.trim();
    let (clone_id, key, data, transcript) = prepare(&st, &u, text).await?;
    let inf = st.inference.as_ref().ok_or_else(|| AppError::Unavailable("serviço de voz desligado".into()))?;
    let cid = clone_id.to_string();
    // Primeiro sem a referência (o serviço guarda a voz); se ele não conhece, manda.
    let wav = match inf.live_say(text, &key, None, &cid).await.map_err(unavailable)? {
        Some(w) => w,
        None => inf
            .live_say(text, &key, Some((&data, transcript.as_deref())), &cid)
            .await
            .map_err(unavailable)?
            .ok_or_else(|| AppError::Unavailable("a voz não aceitou a referência".into()))?,
    };
    auth::audit(&st.db, Some(u.id), "live.say", Some(cid), json!({ "chars": text.chars().count() })).await;
    axum::response::Response::builder()
        .header(header::CONTENT_TYPE, "audio/wav")
        .body(axum::body::Body::from(wav))
        .map_err(|e| AppError::Other(e.into()))
}

/// A frase na voz da pessoa em PCM 16 bits mono, em pedaços, à medida que sai
/// (cabeçalho X-Sample-Rate). É o que a ligação usa: o primeiro pedaço chega
/// antes de a frase inteira ficar pronta.
pub async fn stream(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<SayBody>) -> AppResult<axum::response::Response> {
    use axum::http::header;
    let text = b.text.trim();
    let (clone_id, key, data, transcript) = prepare(&st, &u, text).await?;
    let inf = st.inference.as_ref().ok_or_else(|| AppError::Unavailable("serviço de voz desligado".into()))?;
    let cid = clone_id.to_string();
    let res = match inf.live_stream(text, &key, None, &cid).await.map_err(unavailable)? {
        Some(r) => r,
        None => inf
            .live_stream(text, &key, Some((&data, transcript.as_deref())), &cid)
            .await
            .map_err(unavailable)?
            .ok_or_else(|| AppError::Unavailable("a voz não aceitou a referência".into()))?,
    };
    let rate = res.headers().get("x-sample-rate").and_then(|v| v.to_str().ok()).unwrap_or("24000").to_string();
    auth::audit(&st.db, Some(u.id), "live.say", Some(cid), json!({ "chars": text.chars().count(), "stream": true })).await;
    axum::response::Response::builder()
        .header(header::CONTENT_TYPE, "application/octet-stream")
        .header("x-sample-rate", rate)
        .body(axum::body::Body::from_stream(res.bytes_stream()))
        .map_err(|e| AppError::Other(e.into()))
}
