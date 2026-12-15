//! Conversa de apresentação (onboarding por voz). O Multua conversa em voz com a
//! pessoa; cada resposta falada já vira amostra de voz e de fala, e no fim a
//! conversa vira a bio e o questionário do clone.

use axum::Json;
use axum::extract::State;
use base64::Engine;
use serde::Deserialize;
use serde_json::{Value, json};
use uuid::Uuid;

use super::clone::{Clone, find_clone_of, train_clone};
use crate::AppState;
use crate::absorb::{self, Item};
use crate::auth::{self, AuthUser};
use crate::claude::ChatTurn;
use crate::error::{AppError, AppResult};
use crate::media::Modality;

pub const SOURCE: &str = "interview";
/// Quantas respostas da pessoa antes de encerrar.
pub const TURNS: usize = 7;
const KEEP_AUDIO: i64 = 20;

/// Temas que a conversa cobre, nesta ordem, com a pergunta de reserva quando o
/// modelo de texto não responde.
pub const TOPICS: &[(&str, &str)] = &[
    ("como_se_apresenta", "Pra começar: como você se apresenta pra alguém que acabou de conhecer?"),
    ("trabalho", "E o que você faz da vida? Me conta do seu trabalho do jeito que contaria pra um amigo."),
    ("rotina", "Como é um dia normal seu, do começo ao fim?"),
    ("jeito_de_falar", "Como você costuma falar com os amigos? Tem alguma expressão ou mania que você usa muito?"),
    ("assuntos", "Sobre o que você mais gosta de conversar? Aquilo que te faz falar sem parar."),
    ("trabalho_tom", "E no trabalho, você muda o jeito de falar? Como responde uma mensagem de cliente ou do chefe?"),
    ("nao_faria", "Pra fechar: tem alguma coisa que você nunca diria ou faria numa conversa?"),
];

pub fn opening(name: &str) -> String {
    let first = name.split_whitespace().next().unwrap_or(name);
    format!(
        "Oi, {first}! Eu sou o Multua. Em vez de formulário, vamos bater um papo rápido: enquanto você fala, eu já vou aprendendo o seu jeito. {}",
        TOPICS[0].1
    )
}

fn interviewer_system(name: &str, answered: usize) -> String {
    let remaining: Vec<&str> = TOPICS.iter().skip(answered).map(|t| t.1).collect();
    let last = answered >= TURNS;
    format!(
        "Você é o Multua, conversando EM VOZ com {name} para conhecer o jeito dessa pessoa e criar a Aura dela, a versão digital dessa pessoa. \
         Fale em português do Brasil, num tom leve e curioso, como num papo de café. \
         Responda com no máximo duas frases curtas, sem listas, sem emojis, sem markdown: o texto vai ser lido em voz alta. \
         Comente em poucas palavras algo específico do que a pessoa acabou de dizer e faça UMA pergunta. \
         {}",
        if last {
            "Esta é a última resposta: agradeça de forma calorosa, diga que já dá para sentir o jeito da pessoa e que a Aura dela está pronta para começar. Não faça pergunta.".to_string()
        } else {
            format!(
                "Assuntos que ainda faltam, em ordem: {}. Puxe o primeiro que a pessoa AINDA NÃO contou na conversa \
                 (se já falou de trabalho, por exemplo, não pergunte de novo; aprofunde ou passe ao seguinte). \
                 Adapte as palavras ao que foi dito.",
                remaining.join(" | ")
            )
        }
    )
}

#[derive(Deserialize)]
pub struct Turn {
    pub role: String,
    pub content: String,
}

fn turns(history: &[Turn]) -> Vec<ChatTurn> {
    history
        .iter()
        .filter(|t| !t.content.trim().is_empty())
        .map(|t| ChatTurn {
            // O Multua é o "assistant"; a pessoa é o "user".
            role: if t.role == "user" { "user".into() } else { "assistant".into() },
            content: t.content.chars().take(2000).collect(),
        })
        .collect()
}

async fn clone_for_interview(st: &AppState, u: &auth::User) -> AppResult<Clone> {
    find_clone_of(st, u.id).await?.ok_or_else(|| AppError::BadRequest("comece a conversa primeiro".into()))
}

/// Começa a conversa: cria o clone (ainda sem onboarding), liga a fonte com o
/// aceite da pessoa e devolve a primeira fala.
#[derive(Deserialize)]
pub struct StartBody {
    pub accept: bool,
    pub display_name: Option<String>,
    /// Autorização única de privacidade do onboarding: libera de uma vez todas as
    /// mídias sintéticas e todas as fontes de aprendizado. A pessoa desliga o que
    /// quiser depois, em Privacidade.
    #[serde(default)]
    pub privacy: bool,
}

pub async fn start(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<StartBody>) -> AppResult<Json<Value>> {
    if !b.accept {
        return Err(AppError::BadRequest("é preciso aceitar a gravação da conversa".into()));
    }
    let name = b.display_name.filter(|n| !n.trim().is_empty()).unwrap_or_else(|| u.name.clone());
    let c = match find_clone_of(&st, u.id).await? {
        Some(c) => c,
        None => {
            sqlx::query_as::<_, Clone>(&format!(
                "INSERT INTO clones (id, owner_id, display_name) VALUES ($1, $2, $3) RETURNING {}",
                super::clone::CLONE_COLS
            ))
            .bind(Uuid::new_v4())
            .bind(u.id)
            .bind(name.trim())
            .fetch_one(&st.db)
            .await?
        }
    };
    sqlx::query(
        "INSERT INTO absorption_sources (clone_id, source, enabled, terms_version, consented_at)
         VALUES ($1, $2, true, $3, now())
         ON CONFLICT (clone_id, source) DO UPDATE SET enabled = true, terms_version = $3, consented_at = now()",
    )
    .bind(c.id)
    .bind(SOURCE)
    .bind(&st.config.consent_terms_version)
    .execute(&st.db)
    .await?;
    if b.privacy {
        accept_all(&st, u.id, c.id).await?;
        auth::audit(&st.db, Some(u.id), "privacy.accept_all", Some(c.id.to_string()), json!({})).await;
    }
    auth::audit(&st.db, Some(u.id), "interview.start", Some(c.id.to_string()), json!({})).await;
    Ok(Json(json!({ "clone_id": c.id, "reply": opening(&c.display_name), "turns": TURNS })))
}

/// Grava, numa transação, o consentimento de cada mídia e liga todas as fontes de
/// aprendizado (as de canal já nascem ligadas). Repetir não duplica: só cria o
/// consentimento que ainda não está ativo na versão atual dos termos.
pub async fn accept_all(st: &AppState, user_id: Uuid, clone_id: Uuid) -> AppResult<()> {
    let terms = &st.config.consent_terms_version;
    let mut tx = st.db.begin().await?;
    for m in [Modality::Voice, Modality::Image, Modality::Video, Modality::Handwriting] {
        sqlx::query(
            "INSERT INTO consents (id, user_id, clone_id, modality, terms_version)
             SELECT $1, $2, $3, $4, $5
             WHERE NOT EXISTS (
                 SELECT 1 FROM consents WHERE clone_id = $3 AND modality = $4 AND terms_version = $5 AND revoked_at IS NULL
             )",
        )
        .bind(Uuid::new_v4())
        .bind(user_id)
        .bind(clone_id)
        .bind(m.as_str())
        .bind(terms)
        .execute(&mut *tx)
        .await?;
    }
    for src in absorb::SOURCES.iter().filter(|s| !s.default_on) {
        sqlx::query(
            "INSERT INTO absorption_sources (clone_id, source, enabled, terms_version, consented_at)
             VALUES ($1, $2, true, $3, now())
             ON CONFLICT (clone_id, source) DO UPDATE SET enabled = true, terms_version = $3, consented_at = now()",
        )
        .bind(clone_id)
        .bind(src.id)
        .bind(terms)
        .execute(&mut *tx)
        .await?;
    }
    sqlx::query("UPDATE clones SET privacy_consented_at = COALESCE(privacy_consented_at, now()) WHERE id = $1")
        .bind(clone_id)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(())
}

/// A mesma autorização única, para quem já tem clone (Privacidade, "Autorizar tudo").
pub async fn privacy(State(st): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Value>> {
    let c = super::clone::require_clone(&st, u.id).await?;
    accept_all(&st, u.id, c.id).await?;
    auth::audit(&st.db, Some(u.id), "privacy.accept_all", Some(c.id.to_string()), json!({})).await;
    Ok(Json(json!({ "ok": true })))
}

#[derive(Deserialize)]
pub struct TurnBody {
    /// Conversa até aqui, sem a resposta nova.
    #[serde(default)]
    pub history: Vec<Turn>,
    /// A resposta em áudio (WAV), que vira amostra de voz.
    pub audio_b64: Option<String>,
    pub mime: Option<String>,
    /// Transcrição feita no aparelho; sem ela, a API transcreve com o Whisper.
    pub transcript: Option<String>,
}

/// Uma resposta da pessoa: guarda a voz e a fala e devolve a próxima fala do Multua.
pub async fn turn(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<TurnBody>) -> AppResult<Json<Value>> {
    let c = clone_for_interview(&st, &u).await?;
    if !absorb::is_enabled(&st, c.id, SOURCE).await? {
        return Err(AppError::Forbidden("a conversa de apresentação está desligada".into()));
    }
    let audio = match &b.audio_b64 {
        Some(a) => Some(
            base64::engine::general_purpose::STANDARD
                .decode(a.trim())
                .map_err(|_| AppError::BadRequest("áudio inválido".into()))?,
        ),
        None => None,
    };
    if audio.as_ref().is_some_and(|a| a.len() > 15 * 1024 * 1024) {
        return Err(AppError::BadRequest("áudio maior que 15 MB".into()));
    }
    let mut transcript = b.transcript.clone().unwrap_or_default().trim().to_string();
    if transcript.is_empty()
        && let (Some(a), Some(inf)) = (&audio, &st.inference)
    {
        transcript = inf.transcribe(a).await.map_err(AppError::Other)?.trim().to_string();
    }
    if transcript.is_empty() {
        return Ok(Json(json!({ "heard": false, "reply": "Acho que não te ouvi. Pode falar de novo, um pouco mais perto do microfone?" })));
    }

    let n = b.history.iter().filter(|t| t.role == "user").count();
    let key = format!("interview-{}-{n}", c.id);
    absorb::store(
        &st,
        c.id,
        SOURCE,
        "speech",
        vec![Item { external_id: key.clone(), content: transcript.clone(), contact: None, occurred_at: Some(chrono::Utc::now()) }],
    )
    .await?;
    if let Some(a) = audio.filter(|a| a.len() > 8000) {
        sqlx::query(
            "INSERT INTO media_references (id, clone_id, kind, mime, data, transcript, source, external_id)
             VALUES ($1, $2, 'voice', $3, $4, $5, $6, $7)
             ON CONFLICT (clone_id, source, external_id) WHERE external_id IS NOT NULL
             DO UPDATE SET data = EXCLUDED.data, transcript = EXCLUDED.transcript",
        )
        .bind(Uuid::new_v4())
        .bind(c.id)
        .bind(b.mime.as_deref().unwrap_or("audio/wav"))
        .bind(a)
        .bind(&transcript)
        .bind(SOURCE)
        .bind(&key)
        .execute(&st.db)
        .await?;
        sqlx::query(
            "DELETE FROM media_references WHERE id IN (
                 SELECT id FROM media_references m WHERE clone_id = $1 AND source = $2
                   AND NOT EXISTS (SELECT 1 FROM voice_versions v WHERE v.clone_id = $1 AND m.id = ANY(v.clip_ids))
                 ORDER BY created_at DESC OFFSET $3)",
        )
        .bind(c.id)
        .bind(SOURCE)
        .bind(KEEP_AUDIO)
        .execute(&st.db)
        .await?;
    }
    absorb::mark_run(&st, c.id, SOURCE, 1, None).await?;

    let answered = n + 1;
    let done = answered >= TURNS;
    let mut convo = turns(&b.history);
    convo.push(ChatTurn { role: "user".into(), content: transcript.clone() });
    let reply = match st.llm.complete_text(&interviewer_system(&c.display_name, answered), &convo).await {
        Ok(r) if !r.trim().is_empty() => clean_spoken(&r),
        Ok(_) | Err(_) => fallback(answered),
    };
    Ok(Json(json!({ "heard": true, "transcript": transcript, "reply": reply, "done": done, "answered": answered, "turns": TURNS })))
}

#[derive(Deserialize)]
pub struct SpeakBody {
    pub text: String,
    pub voice: Option<String>,
}

/// Fala do Multua em voz neural (Kokoro pt-BR), para o app tocar.
pub async fn speak(State(st): State<AppState>, AuthUser(_u): AuthUser, Json(b): Json<SpeakBody>) -> AppResult<axum::response::Response> {
    use axum::http::header;
    let text = b.text.trim();
    if text.is_empty() || text.chars().count() > 1200 {
        return Err(AppError::BadRequest("texto vazio ou longo demais".into()));
    }
    let inf = st.inference.as_ref().ok_or_else(|| AppError::Unavailable("serviço de voz desligado".into()))?;
    let wav = inf
        .speak(text, b.voice.as_deref().unwrap_or("pf_dora"))
        .await
        .map_err(|e| AppError::Unavailable(format!("a voz não respondeu: {}", e.to_string().chars().take(160).collect::<String>())))?;
    axum::response::Response::builder()
        .header(header::CONTENT_TYPE, "audio/wav")
        .body(axum::body::Body::from(wav))
        .map_err(|e| AppError::Other(e.into()))
}

fn fallback(answered: usize) -> String {
    match TOPICS.get(answered) {
        Some((_, q)) if answered < TURNS => format!("Legal. {q}"),
        _ => "Valeu demais pela conversa! Já dá pra sentir o seu jeito. Sua Aura está pronta para começar.".into(),
    }
}

/// Tira marcações que não fazem sentido em voz alta.
fn clean_spoken(s: &str) -> String {
    let t: String = s.chars().filter(|c| !matches!(c, '*' | '#' | '`' | '_')).collect();
    t.split_whitespace().collect::<Vec<_>>().join(" ")
}

#[derive(Deserialize)]
pub struct FinishBody {
    #[serde(default)]
    pub history: Vec<Turn>,
}

const SUMMARY_SYSTEM: &str = "Você lê a transcrição de uma conversa de apresentação e resume a pessoa \
para criar a Aura dela, a versão digital da pessoa. Use só o que ela disse; não invente. Escreva em português do Brasil, \
na primeira pessoa, curto e no jeito dela de falar. Deixe vazio o que não apareceu.";

/// Fim da conversa: vira bio e questionário, marca o onboarding e treina a persona.
pub async fn finish(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<FinishBody>) -> AppResult<Json<Clone>> {
    let c = clone_for_interview(&st, &u).await?;
    let said: Vec<&str> = b.history.iter().filter(|t| t.role == "user").map(|t| t.content.trim()).filter(|t| !t.is_empty()).collect();
    let transcript: String = b
        .history
        .iter()
        .map(|t| format!("{}: {}", if t.role == "user" { "Pessoa" } else { "Multua" }, t.content.trim()))
        .collect::<Vec<_>>()
        .join("\n");
    let mut q = serde_json::Map::new();
    let mut bio = String::new();
    if !said.is_empty() {
        let schema = json!({
            "type": "object",
            "properties": {
                "bio": { "type": "string", "description": "Uma frase: quem a pessoa é" },
                "como_se_apresenta": { "type": "string" },
                "trabalho": { "type": "string" },
                "jeito_de_falar": { "type": "string", "description": "Tom, expressões e manias ao falar" },
                "assuntos": { "type": "string" },
                "nao_faria": { "type": "string" }
            },
            "required": ["bio", "como_se_apresenta", "trabalho", "jeito_de_falar", "assuntos", "nao_faria"]
        });
        match st.llm.complete_json(SUMMARY_SYSTEM, &transcript, schema).await {
            Ok(v) => {
                bio = v["bio"].as_str().unwrap_or_default().trim().to_string();
                for k in ["como_se_apresenta", "trabalho", "jeito_de_falar", "assuntos", "nao_faria"] {
                    if let Some(s) = v[k].as_str().map(str::trim).filter(|s| !s.is_empty()) {
                        q.insert(k.into(), json!(s));
                    }
                }
            }
            Err(e) => tracing::warn!(error = %e, "resumo da conversa falhou; uso as respostas cruas"),
        }
        if q.is_empty() {
            // Sem modelo: cada resposta fica no tema em que foi dada.
            for (i, s) in said.iter().enumerate() {
                if let Some((k, _)) = TOPICS.get(i) {
                    q.insert((*k).into(), json!(s));
                }
            }
        }
    }
    q.insert("conversa".into(), json!(transcript.chars().take(12000).collect::<String>()));
    let clone: Clone = sqlx::query_as(&format!(
        "UPDATE clones SET bio = CASE WHEN $2 = '' THEN bio ELSE $2 END, questionnaire = questionnaire || $3,
                onboarded_at = COALESCE(onboarded_at, now()), updated_at = now()
         WHERE id = $1 RETURNING {}",
        super::clone::CLONE_COLS
    ))
    .bind(c.id)
    .bind(&bio)
    .bind(Value::Object(q))
    .fetch_one(&st.db)
    .await?;
    auth::audit(&st.db, Some(u.id), "interview.finish", Some(c.id.to_string()), json!({ "answers": said.len() })).await;
    // A persona sai em segundo plano: a pessoa já entra no app.
    let st2 = st.clone();
    tokio::spawn(async move {
        if let Err(e) = train_clone(&st2, c.id).await {
            tracing::warn!(error = %e, "treino depois da conversa falhou");
        }
    });
    Ok(Json(clone))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn opening_uses_first_name_and_first_topic() {
        let o = opening("Pedro Pompeu");
        assert!(o.starts_with("Oi, Pedro!"));
        assert!(o.contains(TOPICS[0].1));
    }

    #[test]
    fn fallback_walks_topics_then_closes() {
        assert!(fallback(1).contains(TOPICS[1].1));
        assert!(fallback(TURNS).contains("pronta"));
    }

    #[test]
    fn spoken_text_has_no_markdown() {
        assert_eq!(clean_spoken("**Legal!**  E   você?"), "Legal! E você?");
    }
}
