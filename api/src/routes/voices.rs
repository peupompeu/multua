//! Várias vozes por conta: além da própria, a pessoa cadastra a voz de amigos,
//! namorada ou família para conversar e demonstrar o app.
//!
//! Regras (valem para toda voz que não é do dono da conta):
//! - a voz só fica ativa depois que a PRÓPRIA pessoa grava, na voz dela, a frase
//!   de consentimento, com o nome dela, o nome do dono da conta e um código de
//!   duas palavras sorteado para este perfil (uma gravação antiga não serve);
//! - o consentimento fica registrado (texto, transcrição, nota, data e áudio);
//! - a voz serve só dentro do app: ligação com o clone e Estúdio (áudio). Nunca
//!   sai pelos canais externos, nunca vira vídeo com o rosto do dono, e as falas
//!   de uma ligação com voz de terceiro não entram no treino do clone;
//! - apagar a voz apaga as amostras, o áudio do consentimento e os áudios gerados.

use axum::Json;
use axum::extract::{Path, State};
use base64::Engine;
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use uuid::Uuid;

use super::absorb::{READING_SCRIPT, similarity, spoken_words};
use super::clone::require_clone;
use super::live::{Clip, wav_seconds};
use crate::AppState;
use crate::auth::{self, AuthUser};
use crate::error::{AppError, AppResult};

/// Onde uma voz pode ser usada.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VoiceUse {
    /// Ligação com o clone, dentro do app.
    InAppCall,
    /// Áudio gerado no Estúdio, dentro do app.
    StudioAudio,
    /// Vídeo com o rosto do dono.
    StudioVideo,
    /// Mensagens, rascunhos e respostas em WhatsApp, email, Slack, Teams, Meet...
    /// Hoje nenhum canal manda áudio; quando mandar, passa por aqui e é recusado.
    #[allow(dead_code)]
    ExternalChannel,
}

/// Voz de terceiro: só dentro do app, e só em áudio. Nunca em canal externo (o
/// clone se passaria pela pessoa) nem em vídeo com o rosto de outra pessoa.
pub fn third_party_allows(u: VoiceUse) -> bool {
    matches!(u, VoiceUse::InAppCall | VoiceUse::StudioAudio)
}

pub const RELATIONS: &[&str] = &["amigo", "namorada", "namorado", "familia", "colega", "outro"];

/// Mínimo para a voz ficar ativa: o consentimento e mais duas frases, somando 15 s.
const MIN_CLIPS: i64 = 3;
const MIN_SECONDS: f64 = 15.0;
/// Nota mínima da leitura do consentimento (palavras do texto reconhecidas).
const CONSENT_MIN_SCORE: f32 = 0.8;
const MAX_PROFILES: i64 = 12;

/// Palavras do código: comuns, fáceis de ler e que o Whisper não confunde.
const CODE_WORDS: &[&str] = &[
    "laranja",
    "janela",
    "cavalo",
    "bicicleta",
    "girassol",
    "tomate",
    "piano",
    "farol",
    "caneca",
    "montanha",
    "pipoca",
    "sapato",
    "foguete",
    "abacaxi",
    "tartaruga",
    "chocolate",
    "coruja",
    "travesseiro",
    "melancia",
    "baleia",
    "canela",
    "violino",
    "morango",
    "biscoito",
    "lanterna",
    "pinguim",
    "cenoura",
    "caderno",
    "tesoura",
    "girafa",
    "pera",
    "vulcão",
    "almofada",
    "relógio",
    "planeta",
    "sorvete",
];

fn consent_code() -> String {
    let r = Uuid::new_v4().as_u128();
    let a = (r % CODE_WORDS.len() as u128) as usize;
    let mut b = ((r >> 64) % (CODE_WORDS.len() as u128 - 1)) as usize;
    if b >= a {
        b += 1;
    }
    format!("{} {}", CODE_WORDS[a], CODE_WORDS[b])
}

/// A frase que a própria pessoa lê em voz alta.
pub fn consent_text(person: &str, owner: &str, code: &str) -> String {
    format!(
        "Eu, {person}, autorizo {owner} a criar uma cópia da minha voz no Multua, \
         só para conversar e mostrar o app dentro da conta de {owner}. \
         Sei que posso pedir para apagar a qualquer momento. Código: {code}."
    )
}

/// Confere a gravação do consentimento: o texto quase todo, o código inteiro e
/// o nome da pessoa. Devolve a nota ou o motivo da recusa.
pub fn check_consent(expected: &str, code: &str, person: &str, heard: &str) -> Result<f32, String> {
    let score = similarity(expected, heard);
    let words = spoken_words(heard);
    let missing_code = spoken_words(code).into_iter().any(|w| !words.contains(&w));
    let first_name = spoken_words(person).into_iter().find(|w| w.len() > 1);
    let missing_name = first_name.is_some_and(|n| !words.contains(&n));
    if missing_code {
        return Err("o código no fim da frase não foi reconhecido; leia de novo, devagar".into());
    }
    if missing_name {
        return Err("não reconheci o nome da pessoa na gravação; ela precisa dizer o próprio nome".into());
    }
    if score < CONSENT_MIN_SCORE {
        return Err("a gravação não bateu com o texto do consentimento; leia de novo, inteiro".into());
    }
    Ok(score)
}

/// Estado do perfil depois de uma amostra nova.
pub fn next_status(consented: bool, clips: i64, seconds: f64) -> &'static str {
    if !consented {
        "pending_consent"
    } else if clips >= MIN_CLIPS && seconds >= MIN_SECONDS {
        "active"
    } else {
        "collecting"
    }
}

#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct VoiceProfile {
    pub id: Uuid,
    pub name: String,
    pub relation: String,
    pub status: String,
    pub scope: String,
    pub consent_text: String,
    pub consent_score: Option<f32>,
    pub consented_at: Option<DateTime<Utc>>,
    pub created_at: DateTime<Utc>,
    pub clips: i64,
    pub seconds: f64,
}

const PROFILE_SELECT: &str = "SELECT p.id, p.name, p.relation, p.status, p.scope, p.consent_text, p.consent_score,
        p.consented_at, p.created_at,
        (SELECT count(*) FROM voice_profile_samples s WHERE s.profile_id = p.id) AS clips,
        COALESCE((SELECT sum(s.seconds)::float8 FROM voice_profile_samples s WHERE s.profile_id = p.id), 0) AS seconds
     FROM voice_profiles p";

async fn find(st: &AppState, clone_id: Uuid, id: Uuid) -> AppResult<VoiceProfile> {
    sqlx::query_as(&format!("{PROFILE_SELECT} WHERE p.id = $1 AND p.clone_id = $2 AND p.status <> 'revoked'"))
        .bind(id)
        .bind(clone_id)
        .fetch_optional(&st.db)
        .await?
        .ok_or(AppError::NotFound)
}

/// Lista as vozes: a do dono (sempre primeiro) e as de outras pessoas.
pub async fn list(State(st): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    let own: (i64,) = sqlx::query_as("SELECT count(*) FROM media_references WHERE clone_id = $1 AND kind = 'voice'")
        .bind(c.id)
        .fetch_one(&st.db)
        .await?;
    let profiles: Vec<VoiceProfile> = sqlx::query_as(&format!(
        "{PROFILE_SELECT} WHERE p.clone_id = $1 AND p.status <> 'revoked' ORDER BY p.created_at"
    ))
    .bind(c.id)
    .fetch_all(&st.db)
    .await?;
    Ok(Json(json!({
        "own": { "name": c.display_name, "clips": own.0 },
        "profiles": profiles,
        "min_clips": MIN_CLIPS,
        "min_seconds": MIN_SECONDS,
    })))
}

#[derive(Deserialize)]
pub struct CreateBody {
    pub name: String,
    #[serde(default)]
    pub relation: Option<String>,
}

pub async fn create(
    State(st): State<AppState>,
    AuthUser(u): AuthUser,
    Json(b): Json<CreateBody>,
) -> AppResult<Json<VoiceProfile>> {
    let c = require_clone(&st, u.id).await?;
    let name = b.name.split_whitespace().collect::<Vec<_>>().join(" ");
    if name.is_empty() || name.chars().count() > 60 {
        return Err(AppError::BadRequest("informe o nome da pessoa (até 60 letras)".into()));
    }
    if !name.chars().any(|ch| ch.is_alphabetic()) {
        return Err(AppError::BadRequest("o nome precisa ter letras".into()));
    }
    let relation = b.relation.unwrap_or_else(|| "amigo".into());
    if !RELATIONS.contains(&relation.as_str()) {
        return Err(AppError::BadRequest("relação inválida".into()));
    }
    let count: (i64,) =
        sqlx::query_as("SELECT count(*) FROM voice_profiles WHERE clone_id = $1 AND status <> 'revoked'")
            .bind(c.id)
            .fetch_one(&st.db)
            .await?;
    if count.0 >= MAX_PROFILES {
        return Err(AppError::Conflict(format!("até {MAX_PROFILES} vozes por conta; apague uma para cadastrar outra")));
    }
    let code = consent_code();
    let text = consent_text(&name, &u.name, &code);
    let id = Uuid::new_v4();
    sqlx::query(
        "INSERT INTO voice_profiles (id, clone_id, owner_id, name, relation, consent_code, consent_text, consent_terms_version)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8)",
    )
    .bind(id)
    .bind(c.id)
    .bind(u.id)
    .bind(&name)
    .bind(&relation)
    .bind(&code)
    .bind(&text)
    .bind(&st.config.consent_terms_version)
    .execute(&st.db)
    .await?;
    auth::audit(
        &st.db,
        Some(u.id),
        "voice_profile.create",
        Some(id.to_string()),
        json!({ "name": name, "relation": relation }),
    )
    .await;
    Ok(Json(find(&st, c.id, id).await?))
}

/// Roteiro da gravação: primeiro o consentimento, depois as frases de leitura.
pub async fn script(State(st): State<AppState>, AuthUser(u): AuthUser, Path(id): Path<Uuid>) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    let p = find(&st, c.id, id).await?;
    let done: Vec<(Option<String>,)> =
        sqlx::query_as("SELECT phrase_id FROM voice_profile_samples WHERE profile_id = $1")
            .bind(p.id)
            .fetch_all(&st.db)
            .await?;
    let is_done = |pid: &str| done.iter().any(|(d,)| d.as_deref() == Some(pid));
    let mut phrases =
        vec![json!({ "id": "consent", "text": p.consent_text, "done": p.consented_at.is_some(), "consent": true })];
    phrases.extend(READING_SCRIPT.iter().map(|(pid, text)| json!({ "id": pid, "text": text, "done": is_done(pid) })));
    Ok(Json(json!({ "profile": p, "phrases": phrases })))
}

#[derive(Deserialize)]
pub struct SampleBody {
    /// "consent" para a frase de consentimento; senão, o id da frase de leitura.
    pub phrase_id: String,
    pub mime: String,
    pub data_b64: String,
}

pub async fn add_sample(
    State(st): State<AppState>,
    AuthUser(u): AuthUser,
    Path(id): Path<Uuid>,
    Json(b): Json<SampleBody>,
) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    let p = find(&st, c.id, id).await?;
    if !b.mime.starts_with("audio/") {
        return Err(AppError::BadRequest("gravação inválida".into()));
    }
    let data = base64::engine::general_purpose::STANDARD
        .decode(b.data_b64.trim())
        .map_err(|_| AppError::BadRequest("áudio inválido".into()))?;
    if data.len() < 2000 || data.len() > 15 * 1024 * 1024 {
        return Err(AppError::BadRequest("áudio vazio ou maior que 15 MB".into()));
    }
    let consent = b.phrase_id == "consent";
    let expected = if consent {
        p.consent_text.clone()
    } else {
        if p.consented_at.is_none() {
            return Err(AppError::PolicyBlocked(vec![format!(
                "{} precisa gravar o consentimento antes das outras frases",
                p.name
            )]));
        }
        READING_SCRIPT
            .iter()
            .find(|(pid, _)| *pid == b.phrase_id)
            .map(|(_, t)| t.to_string())
            .ok_or_else(|| AppError::BadRequest("frase desconhecida".into()))?
    };
    let inference =
        st.inference.as_ref().ok_or_else(|| AppError::Unavailable("serviço de inferência desligado".into()))?;
    let transcript = inference.transcribe(&data).await.map_err(AppError::Other)?.trim().to_string();
    if transcript.is_empty() {
        return Ok(Json(json!({ "kept": false, "reason": "não ouvi nenhuma voz nesta gravação" })));
    }
    let score = if consent {
        let code: (String,) = sqlx::query_as("SELECT consent_code FROM voice_profiles WHERE id = $1")
            .bind(p.id)
            .fetch_one(&st.db)
            .await?;
        match check_consent(&expected, &code.0, &p.name, &transcript) {
            Ok(s) => s,
            Err(reason) => {
                auth::audit(
                    &st.db,
                    Some(u.id),
                    "voice_profile.consent_rejected",
                    Some(p.id.to_string()),
                    json!({ "transcript": transcript }),
                )
                .await;
                return Ok(Json(json!({ "kept": false, "transcript": transcript, "reason": reason })));
            }
        }
    } else {
        let s = similarity(&expected, &transcript);
        if s < 0.5 {
            return Ok(Json(json!({ "kept": false, "transcript": transcript, "score": s,
                "reason": "a gravação não bateu com a frase; tente de novo num lugar silencioso" })));
        }
        s
    };
    let secs = wav_seconds(&data);
    let mut tx = st.db.begin().await?;
    sqlx::query("DELETE FROM voice_profile_samples WHERE profile_id = $1 AND phrase_id = $2")
        .bind(p.id)
        .bind(&b.phrase_id)
        .execute(&mut *tx)
        .await?;
    sqlx::query(
        "INSERT INTO voice_profile_samples (id, profile_id, kind, phrase_id, mime, data, transcript, seconds)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8)",
    )
    .bind(Uuid::new_v4())
    .bind(p.id)
    .bind(if consent { "consent" } else { "reading" })
    .bind(&b.phrase_id)
    .bind(&b.mime)
    .bind(&data)
    .bind(&transcript)
    .bind(secs)
    .execute(&mut *tx)
    .await?;
    if consent {
        // O registro do consentimento: o áudio, o que foi ouvido, a nota e quando.
        sqlx::query(
            "UPDATE voice_profiles SET consent_audio = $2, consent_transcript = $3, consent_score = $4,
                 consented_at = now(), updated_at = now() WHERE id = $1",
        )
        .bind(p.id)
        .bind(&data)
        .bind(&transcript)
        .bind(score)
        .execute(&mut *tx)
        .await?;
    }
    let (clips, seconds): (i64, f64) = sqlx::query_as(
        "SELECT count(*), COALESCE(sum(seconds)::float8, 0) FROM voice_profile_samples WHERE profile_id = $1",
    )
    .bind(p.id)
    .fetch_one(&mut *tx)
    .await?;
    let status = next_status(consent || p.consented_at.is_some(), clips, seconds);
    sqlx::query("UPDATE voice_profiles SET status = $2, updated_at = now() WHERE id = $1")
        .bind(p.id)
        .bind(status)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    if consent {
        auth::audit(
            &st.db,
            Some(u.id),
            "voice_profile.consent",
            Some(p.id.to_string()),
            json!({ "name": p.name, "score": score, "terms_version": st.config.consent_terms_version }),
        )
        .await;
    }
    if status == "active" && p.status != "active" {
        auth::audit(
            &st.db,
            Some(u.id),
            "voice_profile.active",
            Some(p.id.to_string()),
            json!({ "clips": clips, "seconds": seconds }),
        )
        .await;
    }
    Ok(Json(
        json!({ "kept": true, "transcript": transcript, "score": score, "status": status, "clips": clips, "seconds": seconds }),
    ))
}

/// Apaga a voz: amostras, áudio do consentimento e tudo o que foi gerado com ela.
/// O registro do perfil fica (sem áudio) para a trilha de auditoria.
pub async fn remove(State(st): State<AppState>, AuthUser(u): AuthUser, Path(id): Path<Uuid>) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    let p = find(&st, c.id, id).await?;
    let mut tx = st.db.begin().await?;
    sqlx::query("DELETE FROM voice_profile_samples WHERE profile_id = $1").bind(p.id).execute(&mut *tx).await?;
    let jobs = sqlx::query("DELETE FROM media_jobs WHERE voice_profile_id = $1").bind(p.id).execute(&mut *tx).await?;
    sqlx::query(
        "UPDATE voice_profiles SET status = 'revoked', revoked_at = now(), revoke_reason = 'apagada pelo dono da conta',
             consent_audio = NULL, updated_at = now() WHERE id = $1",
    )
    .bind(p.id)
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    auth::audit(
        &st.db,
        Some(u.id),
        "voice_profile.delete",
        Some(p.id.to_string()),
        json!({ "name": p.name, "media_deleted": jobs.rows_affected() }),
    )
    .await;
    Ok(Json(json!({ "ok": true })))
}

/// Voz de terceiro pronta para usar: nome e trechos de referência.
pub struct ActiveVoice {
    pub id: Uuid,
    pub name: String,
    pub clips: Vec<Clip>,
}

/// Carrega uma voz de terceiro para um uso. Recusa voz inexistente, sem
/// consentimento, incompleta ou num uso proibido (canal externo, vídeo).
pub async fn load_active(st: &AppState, clone_id: Uuid, id: Uuid, usage: VoiceUse) -> AppResult<ActiveVoice> {
    if !third_party_allows(usage) {
        return Err(AppError::PolicyBlocked(vec![
            "vozes de outras pessoas só podem ser usadas em conversas e áudios dentro do app".into(),
        ]));
    }
    let row: Option<(String, String, Option<DateTime<Utc>>)> = sqlx::query_as(
        "SELECT name, status, consented_at FROM voice_profiles WHERE id = $1 AND clone_id = $2 AND status <> 'revoked'",
    )
    .bind(id)
    .bind(clone_id)
    .fetch_optional(&st.db)
    .await?;
    let Some((name, status, consented_at)) = row else {
        return Err(AppError::NotFound);
    };
    if consented_at.is_none() {
        return Err(AppError::PolicyBlocked(vec![format!("{name} ainda não gravou o consentimento")]));
    }
    if status != "active" {
        return Err(AppError::PolicyBlocked(vec![format!("a voz de {name} ainda precisa de mais frases gravadas")]));
    }
    let rows: Vec<(Uuid, Vec<u8>, Option<String>)> = sqlx::query_as(
        "SELECT id, data, transcript FROM voice_profile_samples WHERE profile_id = $1 ORDER BY created_at DESC LIMIT 40",
    )
    .bind(id)
    .fetch_all(&st.db)
    .await?;
    let clips = rows
        .into_iter()
        // Para a nota da referência, o consentimento conta como leitura, igual às frases.
        .map(|(id, data, transcript)| Clip { id, data, transcript, source: "voice_reading".into(), chosen: None, other: false, recent: false })
        .collect();
    Ok(ActiveVoice { id, name, clips })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn third_party_voice_never_leaves_the_app() {
        assert!(third_party_allows(VoiceUse::InAppCall));
        assert!(third_party_allows(VoiceUse::StudioAudio));
        assert!(!third_party_allows(VoiceUse::ExternalChannel));
        assert!(!third_party_allows(VoiceUse::StudioVideo));
    }

    #[test]
    fn consent_code_has_two_different_words() {
        for _ in 0..200 {
            let c = consent_code();
            let w: Vec<_> = c.split(' ').collect();
            assert_eq!(w.len(), 2);
            assert_ne!(w[0], w[1]);
            assert!(CODE_WORDS.contains(&w[0]) && CODE_WORDS.contains(&w[1]));
        }
    }

    #[test]
    fn consent_needs_text_code_and_name() {
        let code = "girassol pipoca";
        let text = consent_text("Ana Souza", "Pedro", code);
        let heard = "Eu, Ana Souza, autorizo Pedro a criar uma cópia da minha voz no Multua, só para conversar e mostrar o app dentro da conta de Pedro. Sei que posso pedir para apagar a qualquer momento. Código: girassol, pipoca.";
        assert!(check_consent(&text, code, "Ana Souza", heard).unwrap() > 0.95);
        // Whisper erra uma palavra ou outra: passa.
        let sloppy = "eu ana souza autorizo pedro a criar uma copia da minha voz no mutua so pra conversar e mostrar o app dentro da conta do pedro sei que posso pedir pra apagar a qualquer momento codigo girassol pipoca";
        assert!(check_consent(&text, code, "Ana Souza", sloppy).is_ok());
        // Sem o código (gravação reaproveitada de outro perfil): recusa.
        let old = heard.replace("girassol, pipoca", "laranja, janela");
        assert!(check_consent(&text, code, "Ana Souza", &old).unwrap_err().contains("código"));
        // Outra pessoa dizendo outro nome: recusa.
        let other = heard.replace("Ana Souza", "Pedro");
        assert!(check_consent(&text, code, "Ana Souza", &other).unwrap_err().contains("nome"));
        // Só o código, sem o texto: recusa.
        assert!(check_consent(&text, code, "Ana Souza", "Ana girassol pipoca").is_err());
    }

    #[test]
    fn status_follows_consent_and_samples() {
        assert_eq!(next_status(false, 10, 60.0), "pending_consent");
        assert_eq!(next_status(true, 1, 8.0), "collecting");
        assert_eq!(next_status(true, 3, 12.0), "collecting");
        assert_eq!(next_status(true, 3, 16.0), "active");
    }
}
