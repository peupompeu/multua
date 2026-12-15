//! Treino fino da voz no Mac: o serviço de inferência local treina até quatro
//! variantes do Qwen3-TTS com os trechos da própria pessoa (LoRA ou completo, 0.6B
//! ou 1.7B), a pessoa ouve as mesmas frases em cada uma, com a voz atual junto, e
//! escolhe qual a ligação usa. Só a voz do dono: vozes de terceiros ficam de fora.

use axum::Json;
use axum::extract::{Path, State};
use base64::Engine;
use serde::Deserialize;
use serde_json::{Value, json};
use uuid::Uuid;

use super::clone::require_clone;
use super::live::{Clip, pick_clips, pick_profile, wav_seconds};
use crate::AppState;
use crate::auth::{self, AuthUser};
use crate::error::{AppError, AppResult};

pub const VARIANTS: &[&str] = &["0.6b-lora", "0.6b-full", "1.7b-lora", "1.7b-full"];

/// Trecho bom para treino: tem transcrição, é da pessoa, ela não desmarcou, e o
/// ruído está baixo quando foi medido.
const TRAIN_CLIPS_SQL: &str = "SELECT id, data, transcript, source FROM media_references
     WHERE clone_id = $1 AND kind = 'voice'
       AND transcript IS NOT NULL AND length(trim(transcript)) > 0
       AND (meta->>'use')::bool IS NOT FALSE
       AND COALESCE(meta->>'speaker', '') <> 'other'
       AND (meta->>'snr_db' IS NULL OR (meta->>'snr_db')::float8 >= 20)
     ORDER BY created_at ASC";

fn inference(st: &AppState) -> AppResult<&crate::media::Inference> {
    st.inference.as_ref().ok_or_else(|| AppError::Unavailable("serviço de voz desligado".into()))
}

fn unavailable(e: impl std::fmt::Display) -> AppError {
    AppError::Unavailable(format!("o treino de voz não respondeu: {}", e.to_string().chars().take(200).collect::<String>()))
}

/// Passa a resposta do serviço adiante, com o erro dele quando houver.
async fn relay(res: reqwest::Response) -> AppResult<Value> {
    let status = res.status();
    let body: Value = res.json().await.unwrap_or(Value::Null);
    if status.is_success() {
        return Ok(body);
    }
    let msg = body["detail"].as_str().unwrap_or("erro no serviço de voz").to_string();
    Err(match status.as_u16() {
        409 => AppError::Conflict(msg),
        404 => AppError::NotFound,
        400 | 422 => AppError::BadRequest(msg),
        _ => AppError::Unavailable(msg),
    })
}

async fn train_clips(st: &AppState, clone_id: Uuid) -> AppResult<Vec<(Vec<u8>, String)>> {
    let rows: Vec<(Uuid, Vec<u8>, Option<String>, String)> =
        sqlx::query_as(TRAIN_CLIPS_SQL).bind(clone_id).fetch_all(&st.db).await?;
    Ok(rows
        .into_iter()
        .filter_map(|(_, data, t, _)| {
            let secs = wav_seconds(&data);
            ((1.0..=20.0).contains(&secs)).then(|| (data, t.unwrap_or_default()))
        })
        .collect())
}

pub async fn chosen(st: &AppState, clone_id: Uuid) -> AppResult<Option<String>> {
    let v: Option<(Option<String>,)> =
        sqlx::query_as("SELECT voice_tuned FROM clones WHERE id = $1").bind(clone_id).fetch_optional(&st.db).await?;
    Ok(v.and_then(|(t,)| t))
}

async fn status_of(st: &AppState, clone_id: Uuid) -> AppResult<Value> {
    let res = inference(st)?
        .request(reqwest::Method::GET, &format!("/v1/voice/finetune/{clone_id}"))
        .send()
        .await
        .map_err(unavailable)?;
    relay(res).await
}

/// Tudo da tela: variantes (estado, medidas), estimativas, minutos de fala e a escolha.
pub async fn get(State(st): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    let clips = train_clips(&st, c.id).await?;
    let seconds: f32 = clips.iter().map(|(d, _)| wav_seconds(d)).sum();
    let mut v = status_of(&st, c.id).await?;
    v["minutes"] = json!((seconds / 6.0).round() / 10.0);
    v["clips"] = json!(clips.len());
    v["chosen"] = json!(chosen(&st, c.id).await?);
    Ok(Json(v))
}

/// Só o progresso (a tela consulta a cada poucos segundos durante o treino).
pub async fn status(State(st): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    let mut v = status_of(&st, c.id).await?;
    v["chosen"] = json!(chosen(&st, c.id).await?);
    Ok(Json(v))
}

#[derive(Deserialize)]
pub struct TrainBody {
    pub variants: Vec<String>,
}

pub async fn train(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<TrainBody>) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    if b.variants.is_empty() || b.variants.iter().any(|v| !VARIANTS.contains(&v.as_str())) {
        return Err(AppError::BadRequest(format!("escolha entre {}", VARIANTS.join(", "))));
    }
    let clips = train_clips(&st, c.id).await?;
    if clips.is_empty() {
        return Err(AppError::BadRequest("grave algumas frases em Sua voz antes de treinar".into()));
    }
    let b64 = base64::engine::general_purpose::STANDARD;
    let body = json!({
        "voice": c.id.to_string(),
        "variants": b.variants,
        "clips": clips.iter().map(|(d, t)| json!({ "audio_b64": b64.encode(d), "text": t })).collect::<Vec<_>>(),
    });
    let res = inference(&st)?
        .request(reqwest::Method::POST, "/v1/voice/finetune")
        .json(&body)
        .send()
        .await
        .map_err(unavailable)?;
    let v = relay(res).await?;
    auth::audit(&st.db, Some(u.id), "voice.finetune", Some(c.id.to_string()), json!({ "variants": b.variants, "clips": clips.len() })).await;
    Ok(Json(v))
}

/// Cancela o treino ou apaga a voz treinada. Se era a escolhida, volta à voz de sempre.
pub async fn remove(State(st): State<AppState>, AuthUser(u): AuthUser, Path(variant): Path<String>) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    if !VARIANTS.contains(&variant.as_str()) {
        return Err(AppError::NotFound);
    }
    sqlx::query("UPDATE clones SET voice_tuned = NULL WHERE id = $1 AND voice_tuned = $2")
        .bind(c.id)
        .bind(&variant)
        .execute(&st.db)
        .await?;
    let res = inference(&st)?
        .request(reqwest::Method::DELETE, &format!("/v1/voice/finetune/{}/{variant}", c.id))
        .send()
        .await
        .map_err(unavailable)?;
    Ok(Json(relay(res).await?))
}

/// Trechos da voz de hoje: a referência (entonação) e o perfil (timbre médio).
async fn own_voice(st: &AppState, clone_id: Uuid) -> AppResult<(Vec<Clip>, Vec<Vec<u8>>)> {
    type Row = (Uuid, Vec<u8>, Option<String>, String, Option<bool>, Option<bool>);
    let rows: Vec<Row> = sqlx::query_as(
        "SELECT id, data, transcript, source, (meta->>'use')::bool, meta->>'speaker' = 'other' FROM media_references
         WHERE clone_id = $1 AND kind = 'voice'
         ORDER BY (meta->>'use')::bool IS TRUE DESC, created_at ASC
         LIMIT 120",
    )
    .bind(clone_id)
    .fetch_all(&st.db)
    .await?;
    let all: Vec<Clip> = rows
        .into_iter()
        .map(|(id, data, transcript, source, chosen, other)| Clip { id, data, transcript, source, chosen, other: other == Some(true), recent: false })
        .collect();
    let profile = pick_profile(&all);
    Ok((pick_clips(all), profile))
}

#[derive(Deserialize)]
pub struct CompareBody {
    /// Uma das variantes, ou "atual" (a voz de hoje).
    pub variant: String,
}

/// As frases de teste numa variante, com a nota de timbre (parecido com os trechos
/// da pessoa, 0 a 1) e de clareza (palavras que o Whisper errou).
pub async fn compare(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<CompareBody>) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    if b.variant != "atual" && !VARIANTS.contains(&b.variant.as_str()) {
        return Err(AppError::BadRequest("variante desconhecida".into()));
    }
    let (clips, profile) = own_voice(&st, c.id).await?;
    if clips.is_empty() {
        return Err(AppError::BadRequest("grave algumas frases em Sua voz primeiro".into()));
    }
    let b64 = base64::engine::general_purpose::STANDARD;
    let mut body = json!({
        "variant": b.variant,
        "voice_key": format!("ft-{}", c.id),
        "profile_b64": profile.iter().map(|d| b64.encode(d)).collect::<Vec<_>>(),
    });
    if b.variant == "atual" {
        body["refs"] = clips
            .iter()
            .map(|c| json!({ "audio_b64": b64.encode(&c.data), "text": c.transcript.clone().unwrap_or_default() }))
            .collect::<Vec<_>>()
            .into();
    }
    let res = inference(&st)?
        .request(reqwest::Method::POST, &format!("/v1/voice/finetune/{}/compare", c.id))
        .json(&body)
        .send()
        .await
        .map_err(unavailable)?;
    Ok(Json(relay(res).await?))
}

#[derive(Deserialize)]
pub struct ChoiceBody {
    /// A variante que a ligação passa a usar; null volta à voz de sempre.
    pub variant: Option<String>,
}

pub async fn choose(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<ChoiceBody>) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    if let Some(v) = &b.variant {
        if !VARIANTS.contains(&v.as_str()) {
            return Err(AppError::BadRequest("variante desconhecida".into()));
        }
        let s = status_of(&st, c.id).await?;
        if s["variants"][v.as_str()]["status"] != "done" {
            return Err(AppError::Conflict("essa variante ainda não terminou de treinar".into()));
        }
    }
    sqlx::query("UPDATE clones SET voice_tuned = $2 WHERE id = $1").bind(c.id).bind(&b.variant).execute(&st.db).await?;
    auth::audit(&st.db, Some(u.id), "voice.finetune.choose", Some(c.id.to_string()), json!({ "variant": b.variant })).await;
    Ok(Json(json!({ "chosen": b.variant })))
}

/// A frase na voz treinada (ligação). `stream`: PCM 16 bits em pedaços, como /clone/live/stream.
pub async fn live(st: &AppState, clone_id: Uuid, variant: &str, text: &str, stream: bool) -> AppResult<axum::response::Response> {
    use axum::http::header;
    let path = if stream { "/v1/live/stream" } else { "/v1/live/say" };
    let res = inference(st)?
        .request(reqwest::Method::POST, path)
        .json(&json!({ "text": text, "voice_key": format!("ft-{clone_id}"), "clone_id": clone_id.to_string(), "tuned": variant }))
        .send()
        .await
        .map_err(unavailable)?;
    if !res.status().is_success() {
        return Err(relay(res).await.err().unwrap_or_else(|| AppError::Unavailable("a voz treinada falhou".into())));
    }
    if stream {
        let rate = res.headers().get("x-sample-rate").and_then(|v| v.to_str().ok()).unwrap_or("24000").to_string();
        return axum::response::Response::builder()
            .header(header::CONTENT_TYPE, "application/octet-stream")
            .header("x-sample-rate", rate)
            .body(axum::body::Body::from_stream(res.bytes_stream()))
            .map_err(|e| AppError::Other(e.into()));
    }
    let g: crate::media::Generated = res.json().await.map_err(unavailable)?;
    let wav = base64::engine::general_purpose::STANDARD.decode(g.data_b64).map_err(|e| AppError::Other(e.into()))?;
    axum::response::Response::builder()
        .header(header::CONTENT_TYPE, "audio/wav")
        .body(axum::body::Body::from(wav))
        .map_err(|e| AppError::Other(e.into()))
}
