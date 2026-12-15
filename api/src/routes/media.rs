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
    pub options: serde_json::Value,
    pub report: Option<serde_json::Value>,
    pub voice_profile_id: Option<Uuid>,
    pub voice_name: Option<String>,
    pub created_at: DateTime<Utc>,
    pub finished_at: Option<DateTime<Utc>>,
}

const JOB_COLS: &str = "id, modality, prompt, status, provider, result_mime, error, options, report, voice_profile_id,
    (SELECT name FROM voice_profiles vp WHERE vp.id = media_jobs.voice_profile_id) AS voice_name, created_at, finished_at";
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
    #[serde(default)]
    pub options: Option<serde_json::Value>,
    /// Voz de outra pessoa (perfil com consentimento). Só para áudio.
    #[serde(default)]
    pub voice_profile_id: Option<Uuid>,
}

/// Opções aceitas por modalidade. Hoje só a letra à mão tem: acabamento, página e
/// altura da letra em milímetros.
fn clean_options(modality: Modality, raw: Option<serde_json::Value>) -> AppResult<serde_json::Value> {
    let raw = raw.unwrap_or_else(|| json!({}));
    if modality != Modality::Handwriting {
        return Ok(json!({}));
    }
    let mut out = json!({});
    if let Some(f) = raw.get("finish").and_then(|v| v.as_str()) {
        if !["limpo", "papel", "foto", "digitalizacao"].contains(&f) {
            return Err(AppError::BadRequest("acabamento deve ser limpo, papel, foto ou digitalizacao".into()));
        }
        out["finish"] = json!(f);
    }
    if let Some(p) = raw.get("page").and_then(|v| v.as_str()) {
        if !["a4", "a5", "carta"].contains(&p) {
            return Err(AppError::BadRequest("página deve ser a4, a5 ou carta".into()));
        }
        out["page"] = json!(p);
    }
    if let Some(x) = raw.get("xh_mm").and_then(|v| v.as_f64()) {
        if !(1.5..=6.0).contains(&x) {
            return Err(AppError::BadRequest("altura da letra entre 1,5 e 6 mm".into()));
        }
        out["xh_mm"] = json!(x);
    }
    Ok(out)
}

pub async fn generate(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<GenerateBody>) -> AppResult<Json<MediaJob>> {
    let c = require_clone(&st, u.id).await?;
    let modality = Modality::parse(&b.modality).ok_or_else(|| AppError::BadRequest("modalidade inválida".into()))?;
    let options = clean_options(modality, b.options)?;
    if modality == Modality::Handwriting {
        if b.prompt.chars().count() > 4000 {
            return Err(AppError::BadRequest("texto longo demais para escrever à mão (até 4000 caracteres)".into()));
        }
        if media::looks_like_signature(&b.prompt, &[&u.name, &c.display_name]) {
            auth::audit(&st.db, Some(u.id), "media.blocked", Some(c.id.to_string()), json!({ "modality": modality, "reasons": ["assinatura"] })).await;
            return Err(AppError::PolicyBlocked(vec!["o clone de letra não reproduz assinaturas nem o seu nome sozinho".into()]));
        }
    }
    // Voz de outra pessoa: só áudio, só dentro do app, com o consentimento dela.
    let mut third_party = match b.voice_profile_id {
        Some(vid) => {
            let usage = match modality {
                Modality::Voice => super::voices::VoiceUse::StudioAudio,
                Modality::Video => super::voices::VoiceUse::StudioVideo,
                _ => return Err(AppError::BadRequest("a escolha de voz vale só para áudio".into())),
            };
            match super::voices::load_active(&st, c.id, vid, usage).await {
                Ok(v) => Some(v),
                Err(e) => {
                    if let AppError::PolicyBlocked(reasons) = &e {
                        let meta = json!({ "modality": modality, "voice": vid, "reasons": reasons });
                        auth::audit(&st.db, Some(u.id), "media.blocked", Some(c.id.to_string()), meta).await;
                    }
                    return Err(e);
                }
            }
        }
        None => None,
    };
    // Com voz de terceiro, o consentimento que vale é o que a pessoa gravou.
    let has_consent: Option<(Uuid,)> = match &third_party {
        Some(v) => Some((v.id,)),
        None => {
            sqlx::query_as(
                "SELECT id FROM consents WHERE clone_id = $1 AND modality = $2 AND revoked_at IS NULL AND terms_version = $3",
            )
            .bind(c.id)
            .bind(modality.as_str())
            .bind(&st.config.consent_terms_version)
            .fetch_optional(&st.db)
            .await?
        }
    };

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

    let refs = match third_party.as_mut() {
        // A melhor gravação da pessoa vem primeiro (é a que a geração usa).
        Some(v) => super::live::pick_clips(std::mem::take(&mut v.clips))
            .into_iter()
            .map(|c| Reference { kind: "voice".into(), data: c.data, transcript: c.transcript, meta: json!({}) })
            .collect(),
        None => load_references(&st, c.id).await?,
    };
    if let Some(missing) = Inference::missing_references(modality, &refs) {
        return Err(AppError::PolicyBlocked(vec![missing.to_string()]));
    }

    let (status, provider, error) = match &st.inference {
        Some(inf) => ("queued", Some(inf.name().to_string()), None),
        None => ("failed", None, Some("serviço de inferência não configurado (INFERENCE_URL)".to_string())),
    };
    let job: MediaJob = sqlx::query_as(&format!(
        "INSERT INTO media_jobs (id, clone_id, requested_by, modality, prompt, status, provider, error, options, voice_profile_id)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10) RETURNING {JOB_COLS}"
    ))
    .bind(Uuid::new_v4())
    .bind(c.id)
    .bind(u.id)
    .bind(modality.as_str())
    .bind(b.prompt.trim())
    .bind(status)
    .bind(provider)
    .bind(error)
    .bind(&options)
    .bind(third_party.as_ref().map(|v| v.id))
    .fetch_one(&st.db)
    .await?;
    let meta = json!({ "modality": modality, "voice": b.voice_profile_id });
    auth::audit(&st.db, Some(u.id), "media.request", Some(job.id.to_string()), meta).await;

    if let Some(inf) = st.inference.clone() {
        let voice_owner = third_party.map(|v| v.name);
        tokio::spawn(run_job(st.clone(), inf, job.id, c.id, modality, job.prompt.clone(), refs, options, voice_owner));
    }
    Ok(Json(job))
}

#[allow(clippy::too_many_arguments)]
async fn run_job(
    st: AppState,
    inf: Inference,
    job_id: Uuid,
    clone_id: Uuid,
    modality: Modality,
    prompt: String,
    refs: Vec<Reference>,
    options: serde_json::Value,
    voice_owner: Option<String>,
) {
    let _ = sqlx::query("UPDATE media_jobs SET status = 'running', started_at = now() WHERE id = $1")
        .bind(job_id)
        .execute(&st.db)
        .await;
    let result = inf.generate(modality, &prompt, &clone_id.to_string(), &refs, &options, voice_owner.as_deref()).await;
    let q = match result {
        Ok(out) => sqlx::query(
            "UPDATE media_jobs SET status = 'done', result_mime = $2, result = $3, report = $4, finished_at = now() WHERE id = $1",
        )
        .bind(job_id)
        .bind(out.mime)
        .bind(out.data)
        .bind(out.report),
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
    pub meta: serde_json::Value,
    pub created_at: DateTime<Utc>,
}

async fn load_references(st: &AppState, clone_id: Uuid) -> AppResult<Vec<Reference>> {
    let rows: Vec<(String, Vec<u8>, Option<String>, serde_json::Value)> = sqlx::query_as(
        "SELECT kind, data, transcript, meta FROM media_references WHERE clone_id = $1 ORDER BY created_at DESC",
    )
    .bind(clone_id)
    .fetch_all(&st.db)
    .await?;
    Ok(rows.into_iter().map(|(kind, data, transcript, meta)| Reference { kind, data, transcript, meta }).collect())
}

pub async fn list_references(State(st): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Vec<ReferenceMeta>>> {
    let c = require_clone(&st, u.id).await?;
    Ok(Json(
        sqlx::query_as(
            "SELECT id, kind, mime, octet_length(data) AS bytes, transcript, source, meta, created_at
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
    /// Letra à mão: "corrido" (texto normal) ou "isolado" (folha de letras soltas).
    pub sample_kind: Option<String>,
}

pub async fn add_reference(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<ReferenceBody>) -> AppResult<Json<ReferenceMeta>> {
    let c = require_clone(&st, u.id).await?;
    let image = matches!(b.mime.as_str(), "image/png" | "image/jpeg" | "image/webp");
    let ok_mime = match b.kind.as_str() {
        "voice" => b.mime.starts_with("audio/"),
        "face" | "handwriting" | "paper" => image,
        _ => return Err(AppError::BadRequest("tipo deve ser voice, face, handwriting ou paper".into())),
    };
    let mut meta = json!({});
    let mut source = "upload";
    if b.kind == "handwriting" || b.kind == "paper" {
        // Amostra de letra só com a fonte "Letra à mão" ligada (consentimento próprio).
        if !crate::absorb::is_enabled(&st, c.id, "handwriting").await? {
            return Err(AppError::PolicyBlocked(vec!["ligue \"Letra à mão\" em Privacidade antes de enviar páginas".into()]));
        }
        source = "handwriting";
    }
    if b.kind == "handwriting" {
        let t = b.transcript.as_deref().unwrap_or("").trim();
        if t.chars().filter(|c| c.is_alphanumeric()).count() < 3 {
            return Err(AppError::BadRequest("copie o texto da página, com as mesmas quebras de linha".into()));
        }
        let k = b.sample_kind.as_deref().unwrap_or("corrido");
        if k != "corrido" && k != "isolado" {
            return Err(AppError::BadRequest("amostra deve ser corrido ou isolado".into()));
        }
        meta = json!({ "sample_kind": k });
    }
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
        "INSERT INTO media_references (id, clone_id, kind, mime, data, transcript, source, meta) VALUES ($1, $2, $3, $4, $5, $6, $7, $8)
         RETURNING id, kind, mime, octet_length(data) AS bytes, transcript, source, meta, created_at",
    )
    .bind(Uuid::new_v4())
    .bind(c.id)
    .bind(&b.kind)
    .bind(&b.mime)
    .bind(data)
    .bind(transcript)
    .bind(source)
    .bind(&meta)
    .fetch_one(&st.db)
    .await?;
    auth::audit(&st.db, Some(u.id), "media.reference.add", Some(meta.id.to_string()), json!({ "kind": meta.kind })).await;
    Ok(Json(meta))
}

#[derive(Deserialize)]
pub struct ChooseBody {
    /// true: usar na voz; false: nunca usar; null: o app escolhe.
    #[serde(rename = "use")]
    pub chosen: Option<bool>,
}

/// Marca um trecho de voz para usar (ou não) na voz clonada.
pub async fn choose_reference(
    State(st): State<AppState>,
    AuthUser(u): AuthUser,
    Path(id): Path<Uuid>,
    Json(b): Json<ChooseBody>,
) -> AppResult<Json<ReferenceMeta>> {
    let c = require_clone(&st, u.id).await?;
    let meta: Option<ReferenceMeta> = sqlx::query_as(
        "UPDATE media_references
         SET meta = CASE WHEN $3::bool IS NULL THEN meta - 'use' ELSE meta || jsonb_build_object('use', $3::bool) END
         WHERE id = $1 AND clone_id = $2 AND kind = 'voice'
         RETURNING id, kind, mime, octet_length(data) AS bytes, transcript, source, meta, created_at",
    )
    .bind(id)
    .bind(c.id)
    .bind(b.chosen)
    .fetch_optional(&st.db)
    .await?;
    let meta = meta.ok_or(AppError::NotFound)?;
    auth::audit(&st.db, Some(u.id), "media.reference.choose", Some(id.to_string()), json!({ "use": b.chosen })).await;
    Ok(Json(meta))
}

/// O arquivo de uma referência (para ouvir o trecho no Estúdio).
pub async fn reference_data(State(st): State<AppState>, AuthUser(u): AuthUser, Path(id): Path<Uuid>) -> AppResult<Response> {
    let c = require_clone(&st, u.id).await?;
    let row: Option<(String, Vec<u8>)> = sqlx::query_as("SELECT mime, data FROM media_references WHERE id = $1 AND clone_id = $2")
        .bind(id)
        .bind(c.id)
        .fetch_optional(&st.db)
        .await?;
    let (mime, data) = row.ok_or(AppError::NotFound)?;
    Response::builder()
        .header(header::CONTENT_TYPE, mime)
        .header(header::CACHE_CONTROL, "private, max-age=3600")
        .body(Body::from(data))
        .map_err(|e| AppError::Other(e.into()))
}

/// Separa as vozes: compara cada trecho ainda não visto com a voz da pessoa (os
/// trechos marcados, ou a voz que domina). O de outra pessoa sai da voz clonada; no
/// misturado, o áudio guardado passa a ter só as partes dela.
pub async fn sort_voices(State(st): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<serde_json::Value>> {
    let c = require_clone(&st, u.id).await?;
    let Sorted { own, other, mixed } = sort_new(&st, c.id, 40).await?;
    let out = json!({ "own": own, "other": other, "mixed": mixed });
    auth::audit(&st.db, Some(u.id), "media.voice.sort", Some(c.id.to_string()), out.clone()).await;
    Ok(Json(out))
}

#[derive(Default)]
pub struct Sorted {
    pub own: i32,
    pub other: i32,
    pub mixed: i32,
}

impl Sorted {
    pub fn total(&self) -> i32 {
        self.own + self.other + self.mixed
    }
}

/// Confere até `limit` trechos ainda não medidos: de quem é a voz e quanto ruído há.
pub async fn sort_new(st: &AppState, clone_id: Uuid, limit: i64) -> AppResult<Sorted> {
    let inf = st.inference.as_ref().ok_or_else(|| AppError::Unavailable("serviço de voz desligado".into()))?;
    let mut n = Sorted::default();
    // Como é a voz da pessoa: o que ela marcou, a leitura guiada (que ela gravou
    // sozinha) e o que já passou na conferência, nesta ordem.
    let owner: Vec<(Vec<u8>,)> = sqlx::query_as(
        "SELECT data FROM media_references WHERE clone_id = $1 AND kind = 'voice' AND (meta->>'use')::bool IS NOT FALSE
           AND ((meta->>'use')::bool IS TRUE OR source = 'voice_reading' OR meta->>'speaker' = 'own')
           AND meta->>'speaker' IS DISTINCT FROM 'other'
         ORDER BY (meta->>'use')::bool IS TRUE DESC, source = 'voice_reading' DESC, created_at DESC LIMIT 8",
    )
    .bind(clone_id)
    .fetch_all(&st.db)
    .await?;
    let rows: Vec<(Uuid, Vec<u8>)> = sqlx::query_as(
        "SELECT id, data FROM media_references WHERE clone_id = $1 AND kind = 'voice' AND NOT meta ? 'snr_db'
         ORDER BY created_at DESC LIMIT $2",
    )
    .bind(clone_id)
    .bind(limit)
    .fetch_all(&st.db)
    .await?;
    if rows.is_empty() {
        return Ok(n);
    }
    let owner: Vec<Vec<u8>> = owner.into_iter().map(|(d,)| d).collect();
    let clips: Vec<Vec<u8>> = rows.iter().map(|(_, d)| d.clone()).collect();
    let results = inf
        .voice_speakers(&owner, &clips)
        .await
        .map_err(|e| AppError::Unavailable(format!("a separação de vozes não respondeu: {}", e.to_string().chars().take(160).collect::<String>())))?;
    for ((id, _), r) in rows.iter().zip(results) {
        let score = r["score"].as_f64().unwrap_or(0.0);
        let own_wav = r["own_wav_b64"].as_str().and_then(|b| base64::engine::general_purpose::STANDARD.decode(b).ok());
        let speaker = if r["other"].as_bool() == Some(true) {
            n.other += 1;
            "other"
        } else if own_wav.is_some() {
            n.mixed += 1;
            "mixed"
        } else {
            n.own += 1;
            "own"
        };
        let mut meta = json!({ "speaker": speaker, "speaker_score": (score * 1000.0).round() / 1000.0, "trimmed": own_wav.is_some() });
        if r["snr_db"].is_f64() {
            meta["snr_db"] = r["snr_db"].clone();
        }
        sqlx::query(
            "UPDATE media_references SET meta = meta || $3, data = coalesce($4, data), mime = CASE WHEN $4 IS NULL THEN mime ELSE 'audio/wav' END
             WHERE id = $1 AND clone_id = $2",
        )
        .bind(id)
        .bind(clone_id)
        .bind(meta)
        .bind(own_wav)
        .execute(&st.db)
        .await?;
    }
    Ok(n)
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
