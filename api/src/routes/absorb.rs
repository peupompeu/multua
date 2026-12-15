//! Rotas do aprendizado passivo: fontes, importação do Mac, voz e rosto.

use axum::Json;
use axum::extract::{Path, State};
use base64::Engine;
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use uuid::Uuid;

use super::clone::require_clone;
use crate::AppState;
use crate::absorb::{self, Item, SOURCES};
use crate::auth::{self, AuthUser};
use crate::error::{AppError, AppResult};

#[derive(Serialize, sqlx::FromRow)]
struct SourceRow {
    source: String,
    enabled: bool,
    consented_at: Option<DateTime<Utc>>,
    items: i32,
    last_run_at: Option<DateTime<Utc>>,
    last_error: Option<String>,
}

/// Catálogo de fontes com o estado de cada uma para este clone.
pub async fn list(State(st): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    let rows: Vec<SourceRow> = sqlx::query_as(
        "SELECT source, enabled, consented_at, items, last_run_at, last_error FROM absorption_sources WHERE clone_id = $1",
    )
    .bind(c.id)
    .fetch_all(&st.db)
    .await?;
    let connected: Vec<(String,)> =
        sqlx::query_as("SELECT channel FROM integrations WHERE clone_id = $1 AND status = 'connected'")
            .bind(c.id)
            .fetch_all(&st.db)
            .await?;
    let counts: Vec<(String, i64)> = sqlx::query_as("SELECT source, count(*) FROM samples WHERE clone_id = $1 GROUP BY source")
        .bind(c.id)
        .fetch_all(&st.db)
        .await?;
    let refs: Vec<(String, i64)> =
        sqlx::query_as("SELECT source, count(*) FROM media_references WHERE clone_id = $1 GROUP BY source")
            .bind(c.id)
            .fetch_all(&st.db)
            .await?;
    let pending: (i64,) = sqlx::query_as(
        "SELECT count(*) FROM samples WHERE clone_id = $1 AND created_at > COALESCE((SELECT persona_updated_at FROM clones WHERE id = $1), 'epoch')",
    )
    .bind(c.id)
    .fetch_one(&st.db)
    .await?;

    let privacy = c.privacy_consented_at.is_some();
    let sources: Vec<Value> = SOURCES
        .iter()
        .map(|s| {
            let row = rows.iter().find(|r| r.source == s.id);
            let available = s.channel.is_none_or(|ch| connected.iter().any(|(c,)| c == ch));
            let samples = counts.iter().find(|(k, _)| k == s.id).map(|(_, n)| *n).unwrap_or(0);
            let media = refs.iter().find(|(k, _)| k == s.id).map(|(_, n)| *n).unwrap_or(0);
            json!({
                "id": s.id, "group": s.group, "name": s.name, "detail": s.detail, "runs_on": s.runs_on,
                "channel": s.channel, "biometric": s.biometric, "available": available,
                "enabled": available && row.map(|r| r.enabled).unwrap_or(s.default_on || privacy),
                "consented_at": row.and_then(|r| r.consented_at),
                "samples": samples, "media": media,
                "last_run_at": row.and_then(|r| r.last_run_at),
                "last_error": row.and_then(|r| r.last_error.clone()),
            })
        })
        .collect();
    Ok(Json(json!({
        "sources": sources,
        "auto_train": true,
        "pending_samples": pending.0,
        "retrain_at": if c.persona.is_some() { absorb::RETRAIN_EVERY } else { absorb::RETRAIN_FIRST },
    })))
}

#[derive(Deserialize)]
pub struct ToggleBody {
    pub enabled: bool,
    /// Aceite dos termos dessa fonte (obrigatório para ligar fonte biométrica ou do Mac).
    #[serde(default)]
    pub accept: bool,
}

pub async fn toggle(
    State(st): State<AppState>,
    AuthUser(u): AuthUser,
    Path(id): Path<String>,
    Json(b): Json<ToggleBody>,
) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    let src = absorb::find(&id).ok_or_else(|| AppError::BadRequest("fonte desconhecida".into()))?;
    if b.enabled && !src.default_on && !b.accept {
        return Err(AppError::BadRequest("aceite os termos desta fonte para ligá-la".into()));
    }
    sqlx::query(
        "INSERT INTO absorption_sources (clone_id, source, enabled, terms_version, consented_at)
         VALUES ($1, $2, $3, $4, CASE WHEN $3 THEN now() END)
         ON CONFLICT (clone_id, source) DO UPDATE
         SET enabled = $3,
             terms_version = CASE WHEN $3 THEN $4 ELSE absorption_sources.terms_version END,
             consented_at = CASE WHEN $3 THEN now() ELSE absorption_sources.consented_at END",
    )
    .bind(c.id)
    .bind(src.id)
    .bind(b.enabled)
    .bind(&st.config.consent_terms_version)
    .execute(&st.db)
    .await?;
    auth::audit(&st.db, Some(u.id), if b.enabled { "absorb.enable" } else { "absorb.disable" }, Some(c.id.to_string()), json!({ "source": src.id })).await;
    Ok(Json(json!({ "ok": true })))
}

/// Apaga tudo que uma fonte absorveu (amostras e referências).
pub async fn forget(State(st): State<AppState>, AuthUser(u): AuthUser, Path(id): Path<String>) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    let src = absorb::find(&id).ok_or_else(|| AppError::BadRequest("fonte desconhecida".into()))?;
    let s = sqlx::query("DELETE FROM samples WHERE clone_id = $1 AND source = $2").bind(c.id).bind(src.id).execute(&st.db).await?;
    let m = sqlx::query("DELETE FROM media_references WHERE clone_id = $1 AND source = $2").bind(c.id).bind(src.id).execute(&st.db).await?;
    // Esquecer também desliga: sem isso a fonte voltaria a absorver na próxima rodada.
    sqlx::query(
        "INSERT INTO absorption_sources (clone_id, source, enabled, items) VALUES ($1, $2, false, 0)
         ON CONFLICT (clone_id, source) DO UPDATE SET enabled = false, items = 0, last_error = NULL",
    )
    .bind(c.id)
    .bind(src.id)
    .execute(&st.db)
    .await?;
    auth::audit(&st.db, Some(u.id), "absorb.forget", Some(c.id.to_string()), json!({ "source": src.id })).await;
    Ok(Json(json!({ "samples": s.rows_affected(), "media": m.rows_affected() })))
}

async fn require_enabled(st: &AppState, clone_id: Uuid, source: &str) -> AppResult<()> {
    if !absorb::is_enabled(st, clone_id, source).await? {
        return Err(AppError::Forbidden("esta fonte está desligada".into()));
    }
    Ok(())
}

#[derive(Deserialize)]
pub struct ImportItem {
    pub external_id: String,
    pub content: String,
    pub contact: Option<String>,
    pub occurred_at: Option<DateTime<Utc>>,
}

#[derive(Deserialize)]
pub struct ImportBody {
    pub items: Vec<ImportItem>,
}

/// Recebe mensagens enviadas pela pessoa que o app leu no Mac (WhatsApp, iMessage).
pub async fn import(
    State(st): State<AppState>,
    AuthUser(u): AuthUser,
    Path(id): Path<String>,
    Json(b): Json<ImportBody>,
) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    let src = absorb::find(&id).filter(|s| s.runs_on == "mac" && s.group == "escrita");
    let src = src.ok_or_else(|| AppError::BadRequest("fonte não aceita importação".into()))?;
    require_enabled(&st, c.id, src.id).await?;
    if b.items.len() > 2000 {
        return Err(AppError::BadRequest("mande no máximo 2000 mensagens por vez".into()));
    }
    let received = b.items.len();
    let items = b
        .items
        .into_iter()
        .map(|i| Item { external_id: i.external_id, content: i.content, contact: i.contact, occurred_at: i.occurred_at })
        .collect();
    let added = absorb::store(&st, c.id, src.id, "text", items).await?;
    Ok(Json(json!({ "received": received, "added": added })))
}

// Voz ----------------------------------------------------------------------

/// Frases da leitura guiada: cobrem os sons do português, perguntas, exclamações,
/// números e frases longas, para capturar tom, ritmo e sotaque.
pub const READING_SCRIPT: &[(&str, &str)] = &[
    ("r01", "Oi, tudo bem? Sou eu, falando do meu jeito de sempre."),
    ("r02", "Amanhã cedo eu passo na padaria e depois sigo direto para o trabalho."),
    ("r03", "Sério que você não viu? Foi a coisa mais engraçada da semana!"),
    ("r04", "O número é nove, oito, sete, seis, cinco, quatro, três, dois e um."),
    ("r05", "Quando chove em São Paulo, o trânsito fica lento e todo mundo se atrasa."),
    ("r06", "Calma, deixa eu pensar um pouco antes de responder, tá?"),
    ("r07", "Que notícia boa! Fiquei muito feliz por vocês, de verdade."),
    ("r08", "Infelizmente não vou conseguir ir hoje, mas a gente marca outro dia."),
    ("r09", "Joana jogou o jarro de vidro no lixo junto com as folhas secas."),
    ("r10", "Olha, eu acho que essa ideia tem futuro, só precisa de um ajuste ou outro."),
    ("r11", "Você prefere café com leite, chá gelado ou um suco de laranja?"),
    ("r12", "Valeu pela paciência. Qualquer coisa, me chama que eu respondo rapidinho."),
];

pub async fn reading_script(State(st): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    let done: Vec<(String,)> = sqlx::query_as(
        "SELECT external_id FROM media_references WHERE clone_id = $1 AND source = 'voice_reading' AND external_id IS NOT NULL",
    )
    .bind(c.id)
    .fetch_all(&st.db)
    .await?;
    Ok(Json(json!({
        "phrases": READING_SCRIPT.iter().map(|(id, text)| json!({
            "id": id, "text": text, "done": done.iter().any(|(d,)| d == id),
        })).collect::<Vec<_>>(),
    })))
}

#[derive(Deserialize)]
pub struct VoiceBody {
    /// voice_reading ou calls
    pub source: String,
    pub phrase_id: Option<String>,
    pub mime: String,
    pub data_b64: String,
    pub recorded_at: Option<DateTime<Utc>>,
}

/// Recebe uma gravação do microfone da pessoa: leitura de uma frase ou um trecho de
/// ligação. O áudio vira referência de voz; a transcrição de ligações vira amostra
/// de fala (como a pessoa fala, não como escreve).
pub async fn voice(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<VoiceBody>) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    if !matches!(b.source.as_str(), "voice_reading" | "calls") || !b.mime.starts_with("audio/") {
        return Err(AppError::BadRequest("gravação inválida".into()));
    }
    require_enabled(&st, c.id, &b.source).await?;
    let data = base64::engine::general_purpose::STANDARD
        .decode(b.data_b64.trim())
        .map_err(|_| AppError::BadRequest("áudio inválido".into()))?;
    if data.len() < 2000 || data.len() > 15 * 1024 * 1024 {
        return Err(AppError::BadRequest("áudio vazio ou maior que 15 MB".into()));
    }
    let inference = st.inference.as_ref().ok_or_else(|| AppError::Unavailable("serviço de inferência desligado".into()))?;
    let transcript = inference.transcribe(&data).await.map_err(AppError::Other)?;
    let transcript = transcript.trim().to_string();
    if transcript.is_empty() {
        // Silêncio (ex.: o outro lado falando): não guarda nada.
        absorb::mark_run(&st, c.id, &b.source, 0, None).await?;
        return Ok(Json(json!({ "kept": false, "reason": "não ouvi sua voz neste trecho" })));
    }

    let (external_id, expected) = match (&b.source[..], &b.phrase_id) {
        ("voice_reading", Some(pid)) => {
            let text = READING_SCRIPT
                .iter()
                .find(|(id, _)| id == pid)
                .map(|(_, t)| *t)
                .ok_or_else(|| AppError::BadRequest("frase desconhecida".into()))?;
            (Some(pid.clone()), Some(text))
        }
        ("voice_reading", None) => return Err(AppError::BadRequest("informe a frase lida".into())),
        _ => (None, None),
    };
    let score = expected.map(|e| similarity(e, &transcript));
    if score.is_some_and(|s| s < 0.5) {
        return Ok(Json(json!({ "kept": false, "transcript": transcript, "score": score,
            "reason": "a gravação não bateu com a frase; tente de novo num lugar silencioso" })));
    }

    // Leitura: uma referência por frase (regravar substitui). Ligações: mantém as 300 mais recentes.
    if let Some(pid) = &external_id {
        sqlx::query("DELETE FROM media_references WHERE clone_id = $1 AND source = 'voice_reading' AND external_id = $2")
            .bind(c.id)
            .bind(pid)
            .execute(&st.db)
            .await?;
    }
    sqlx::query(
        "INSERT INTO media_references (id, clone_id, kind, mime, data, transcript, source, external_id, meta)
         VALUES ($1, $2, 'voice', $3, $4, $5, $6, $7, $8)",
    )
    .bind(Uuid::new_v4())
    .bind(c.id)
    .bind(&b.mime)
    .bind(&data)
    .bind(&transcript)
    .bind(&b.source)
    .bind(&external_id)
    .bind(json!({ "score": score }))
    .execute(&st.db)
    .await?;
    if b.source == "calls" {
        sqlx::query(
            "DELETE FROM media_references WHERE id IN (
                 SELECT id FROM media_references m WHERE clone_id = $1 AND source = 'calls'
                   AND NOT EXISTS (SELECT 1 FROM voice_versions v WHERE v.clone_id = $1 AND m.id = ANY(v.clip_ids))
                 ORDER BY created_at DESC OFFSET 300)",
        )
        .bind(c.id)
        .execute(&st.db)
        .await?;
        let when = b.recorded_at.unwrap_or_else(Utc::now);
        absorb::store(
            &st,
            c.id,
            "calls",
            "speech",
            vec![Item { external_id: format!("call-{}", when.timestamp_millis()), content: transcript.clone(), contact: None, occurred_at: Some(when) }],
        )
        .await?;
    } else {
        absorb::mark_run(&st, c.id, &b.source, 1, None).await?;
    }
    Ok(Json(json!({ "kept": true, "transcript": transcript, "score": score })))
}

/// Semelhança simples entre o texto esperado e o transcrito (palavras em comum).
/// Ignora acentos e caixa, e lê algarismos por extenso: o Whisper escreve "9, 8, 7"
/// onde a frase diz "nove, oito, sete".
pub(crate) fn similarity(expected: &str, got: &str) -> f32 {
    let e = spoken_words(expected);
    let g = spoken_words(got);
    if e.is_empty() {
        return 0.0;
    }
    let hits = e.iter().filter(|w| g.contains(w)).count();
    hits as f32 / e.len() as f32
}

pub(crate) fn spoken_words(s: &str) -> Vec<String> {
    let mut out = Vec::new();
    for w in s.to_lowercase().split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()) {
        if w.chars().all(|c| c.is_ascii_digit()) {
            match w.parse::<u32>() {
                Ok(n) if w.len() <= 3 && !(w.len() > 1 && w.starts_with('0')) => out.extend(number_words(n)),
                // Quatro dígitos ou mais (telefone, código) são lidos dígito a dígito.
                _ => {
                    for d in w.chars() {
                        out.extend(number_words(d.to_digit(10).unwrap_or(0)));
                    }
                }
            }
        } else {
            out.push(strip_accents(w));
        }
    }
    out
}

fn strip_accents(w: &str) -> String {
    w.chars()
        .map(|c| match c {
            'á' | 'à' | 'â' | 'ã' | 'ä' => 'a',
            'é' | 'ê' | 'è' => 'e',
            'í' | 'ì' | 'î' => 'i',
            'ó' | 'ô' | 'õ' | 'ò' => 'o',
            'ú' | 'ü' | 'ù' => 'u',
            'ç' => 'c',
            c => c,
        })
        .collect()
}

/// Número por extenso em português, palavra a palavra e sem acento (até 999.999).
fn number_words(n: u32) -> Vec<String> {
    const UNITS: [&str; 20] = [
        "zero", "um", "dois", "tres", "quatro", "cinco", "seis", "sete", "oito", "nove", "dez", "onze", "doze", "treze",
        "quatorze", "quinze", "dezesseis", "dezessete", "dezoito", "dezenove",
    ];
    const TENS: [&str; 10] = ["", "", "vinte", "trinta", "quarenta", "cinquenta", "sessenta", "setenta", "oitenta", "noventa"];
    const HUNDREDS: [&str; 10] =
        ["", "cento", "duzentos", "trezentos", "quatrocentos", "quinhentos", "seiscentos", "setecentos", "oitocentos", "novecentos"];
    fn below_1000(n: u32, out: &mut Vec<String>) {
        if n == 100 {
            out.push("cem".into());
            return;
        }
        let (h, r) = (n / 100, n % 100);
        if h > 0 {
            out.push(HUNDREDS[h as usize].into());
            if r > 0 {
                out.push("e".into());
            }
        }
        if r == 0 {
            return;
        }
        if r < 20 {
            out.push(UNITS[r as usize].into());
        } else {
            out.push(TENS[(r / 10) as usize].into());
            if r % 10 > 0 {
                out.push("e".into());
                out.push(UNITS[(r % 10) as usize].into());
            }
        }
    }
    if n == 0 {
        return vec!["zero".into()];
    }
    let mut out = Vec::new();
    let (th, rest) = (n / 1000, n % 1000);
    if th > 0 {
        if th > 1 {
            below_1000(th, &mut out);
        }
        out.push("mil".into());
        if rest > 0 && (rest < 100 || rest % 100 == 0) {
            out.push("e".into());
        }
    }
    if rest > 0 {
        below_1000(rest, &mut out);
    }
    out
}

// Rosto --------------------------------------------------------------------

#[derive(Deserialize)]
pub struct Frame {
    pub pose: String,
    pub mime: String,
    pub data_b64: String,
}

#[derive(Deserialize)]
pub struct ScanBody {
    pub frames: Vec<Frame>,
}

/// Escaneamento guiado: cada quadro precisa ter exatamente um rosto. Substitui o
/// escaneamento anterior. Os vetores servem para achar a pessoa nas fotos.
pub async fn face_scan(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<ScanBody>) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    require_enabled(&st, c.id, "face_scan").await?;
    if b.frames.is_empty() || b.frames.len() > 16 {
        return Err(AppError::BadRequest("mande de 1 a 16 quadros".into()));
    }
    let inference = st.inference.as_ref().ok_or_else(|| AppError::Unavailable("serviço de inferência desligado".into()))?;
    let mut accepted = Vec::new();
    let mut rejected = Vec::new();
    for f in &b.frames {
        let data = base64::engine::general_purpose::STANDARD
            .decode(f.data_b64.trim())
            .map_err(|_| AppError::BadRequest("imagem inválida".into()))?;
        let faces = inference.faces(&data).await.map_err(face_unavailable)?;
        match faces.as_slice() {
            [one] => accepted.push((f, data, one.embedding.clone(), one.yaw)),
            [] => rejected.push(json!({ "pose": f.pose, "reason": "nenhum rosto" })),
            _ => rejected.push(json!({ "pose": f.pose, "reason": "mais de um rosto" })),
        }
    }
    if accepted.len() < 3 {
        return Err(AppError::BadRequest(format!(
            "só {} quadro(s) com o seu rosto sozinho; tente com mais luz e sem outras pessoas atrás",
            accepted.len()
        )));
    }
    // A mesma pessoa em todos os quadros: cada vetor perto da média.
    let dim = accepted[0].2.len();
    let mean: Vec<f32> = (0..dim).map(|i| accepted.iter().map(|a| a.2[i]).sum::<f32>() / accepted.len() as f32).collect();
    let far = accepted.iter().any(|a| a.2.iter().zip(&mean).map(|(x, m)| (x - m).powi(2)).sum::<f32>().sqrt() > 0.45);
    if far {
        return Err(AppError::BadRequest("os quadros parecem de pessoas diferentes; faça o escaneamento de novo".into()));
    }

    let mut tx = st.db.begin().await?;
    sqlx::query("DELETE FROM media_references WHERE clone_id = $1 AND source = 'face_scan'").bind(c.id).execute(&mut *tx).await?;
    let mut yaws = Vec::new();
    for (n, (f, data, emb, yaw)) in accepted.iter().enumerate() {
        let rid = Uuid::new_v4();
        sqlx::query(
            "INSERT INTO media_references (id, clone_id, kind, mime, data, source, external_id, meta)
             VALUES ($1, $2, 'face', $3, $4, 'face_scan', $5, $6)",
        )
        .bind(rid)
        .bind(c.id)
        .bind(&f.mime)
        .bind(data)
        // A mesma pose pode vir mais de uma vez (ex.: frente no começo e no fim).
        .bind(format!("{n}-{}", f.pose))
        .bind(json!({ "yaw": yaw, "pose": f.pose }))
        .execute(&mut *tx)
        .await?;
        sqlx::query("INSERT INTO face_embeddings (id, clone_id, reference_id, vector) VALUES ($1, $2, $3, $4)")
            .bind(Uuid::new_v4())
            .bind(c.id)
            .bind(rid)
            .bind(emb)
            .execute(&mut *tx)
            .await?;
        yaws.push(*yaw);
    }
    tx.commit().await?;
    absorb::mark_run(&st, c.id, "face_scan", accepted.len() as i32, None).await?;
    auth::audit(&st.db, Some(u.id), "absorb.face_scan", Some(c.id.to_string()), json!({ "frames": accepted.len() })).await;
    let span = yaws.iter().cloned().fold(f32::MIN, f32::max) - yaws.iter().cloned().fold(f32::MAX, f32::min);
    Ok(Json(json!({ "accepted": accepted.len(), "rejected": rejected, "yaw_span": span })))
}

#[derive(Deserialize)]
pub struct Photo {
    pub external_id: String,
    pub mime: String,
    pub data_b64: String,
}

#[derive(Deserialize)]
pub struct PhotosBody {
    pub photos: Vec<Photo>,
}

const MAX_PHOTO_REFS: i64 = 60;

/// Recebe miniaturas da biblioteca de fotos e guarda só as em que a pessoa aparece
/// sozinha. As demais (inclusive fotos de outras pessoas) não são gravadas.
pub async fn face_photos(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<PhotosBody>) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    require_enabled(&st, c.id, "photos").await?;
    if b.photos.is_empty() || b.photos.len() > 32 {
        return Err(AppError::BadRequest("mande de 1 a 32 fotos por vez".into()));
    }
    let enrolled: Vec<(Vec<f32>,)> = sqlx::query_as("SELECT vector FROM face_embeddings WHERE clone_id = $1")
        .bind(c.id)
        .fetch_all(&st.db)
        .await?;
    if enrolled.is_empty() {
        return Err(AppError::BadRequest("faça o escaneamento do rosto antes".into()));
    }
    let enrolled: Vec<Vec<f32>> = enrolled.into_iter().map(|(v,)| v).collect();
    let inference = st.inference.as_ref().ok_or_else(|| AppError::Unavailable("serviço de inferência desligado".into()))?;
    let decoded: Vec<Vec<u8>> = b
        .photos
        .iter()
        .map(|p| base64::engine::general_purpose::STANDARD.decode(p.data_b64.trim()))
        .collect::<Result<_, _>>()
        .map_err(|_| AppError::BadRequest("foto inválida".into()))?;
    let refs: Vec<&[u8]> = decoded.iter().map(|d| d.as_slice()).collect();
    let results = inference.match_faces(&enrolled, &refs).await.map_err(face_unavailable)?;

    let mut kept = 0;
    let mut matched = 0;
    for ((photo, data), r) in b.photos.iter().zip(&decoded).zip(&results) {
        if !r.matched {
            continue;
        }
        matched += 1;
        if !r.solo || !matches!(photo.mime.as_str(), "image/jpeg" | "image/png" | "image/webp") {
            continue;
        }
        let ins = sqlx::query(
            "INSERT INTO media_references (id, clone_id, kind, mime, data, source, external_id, meta)
             VALUES ($1, $2, 'face', $3, $4, 'photos', $5, $6)
             ON CONFLICT (clone_id, source, external_id) WHERE external_id IS NOT NULL DO NOTHING",
        )
        .bind(Uuid::new_v4())
        .bind(c.id)
        .bind(&photo.mime)
        .bind(data)
        .bind(&photo.external_id)
        .bind(json!({ "distance": r.distance }))
        .execute(&st.db)
        .await?;
        kept += ins.rows_affected() as i32;
    }
    // Mantém as fotos mais parecidas (menor distância) até o limite.
    sqlx::query(
        "DELETE FROM media_references WHERE id IN (
             SELECT id FROM media_references WHERE clone_id = $1 AND source = 'photos'
             ORDER BY (meta->>'distance')::real ASC NULLS LAST, created_at DESC OFFSET $2)",
    )
    .bind(c.id)
    .bind(MAX_PHOTO_REFS)
    .execute(&st.db)
    .await?;
    absorb::mark_run(&st, c.id, "photos", kept, None).await?;
    Ok(Json(json!({ "checked": b.photos.len(), "matched": matched, "kept": kept })))
}

/// Falha do serviço de rostos vira uma mensagem clara (503), não "erro interno".
fn face_unavailable(e: anyhow::Error) -> AppError {
    tracing::warn!(error = %e, "reconhecimento de rosto falhou");
    AppError::Unavailable(format!("o reconhecimento de rosto não respondeu: {}", e.to_string().chars().take(200).collect::<String>()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn similarity_tolerates_small_errors() {
        let e = "Oi, tudo bem? Sou eu, falando do meu jeito de sempre.";
        assert!(similarity(e, "oi tudo bem sou eu falando do meu jeito de sempre") > 0.95);
        assert!(similarity(e, "oi tudo bem sou eu falando do jeito de sempre") > 0.8);
        assert!(similarity(e, "pizza de calabresa") < 0.2);
    }

    #[test]
    fn similarity_reads_digits_as_words() {
        let e = "O número é nove, oito, sete, seis, cinco, quatro, três, dois e um.";
        assert!(similarity(e, "O número é 9, 8, 7, 6, 5, 4, 3, 2 e 1.") > 0.95);
        assert!(similarity(e, "o numero e 987654321") > 0.95);
        assert!(similarity(e, "O número é 98765-4321") > 0.95);
        assert_eq!(number_words(1234).join(" "), "mil duzentos e trinta e quatro");
        assert_eq!(number_words(100).join(" "), "cem");
    }
}
