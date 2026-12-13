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

pub async fn say(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<SayBody>) -> AppResult<axum::response::Response> {
    use axum::http::header;
    let text = b.text.trim();
    if text.is_empty() || text.chars().count() > 600 {
        return Err(AppError::BadRequest("frase vazia ou longa demais".into()));
    }
    let c = require_clone(&st, u.id).await?;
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
    let inf = st.inference.as_ref().ok_or_else(|| AppError::Unavailable("serviço de voz desligado".into()))?;
    let key = ref_id.to_string();
    let clone_id = c.id.to_string();
    let unavailable = |e: anyhow::Error| AppError::Unavailable(format!("a voz não respondeu: {}", e.to_string().chars().take(160).collect::<String>()));
    // Primeiro sem a referência (o serviço guarda a voz); se ele não conhece, manda.
    let wav = match inf.live_say(text, &key, None, &clone_id).await.map_err(unavailable)? {
        Some(w) => w,
        None => inf
            .live_say(text, &key, Some((&data, transcript.as_deref())), &clone_id)
            .await
            .map_err(unavailable)?
            .ok_or_else(|| AppError::Unavailable("a voz não aceitou a referência".into()))?,
    };
    auth::audit(&st.db, Some(u.id), "live.say", Some(c.id.to_string()), json!({ "chars": text.chars().count() })).await;
    axum::response::Response::builder()
        .header(header::CONTENT_TYPE, "audio/wav")
        .body(axum::body::Body::from(wav))
        .map_err(|e| AppError::Other(e.into()))
}
