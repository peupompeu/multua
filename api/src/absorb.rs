//! Aprendizado passivo: fontes de onde o clone absorve o jeito da pessoa sem que ela
//! precise escrever nada para ele. Texto enviado nos canais e no Mac, fala (leitura
//! guiada e ligações, só o microfone da pessoa) e rosto (escaneamento e fotos).

use serde::Serialize;
use serde_json::json;
use uuid::Uuid;

use crate::AppState;
use crate::error::AppResult;

#[derive(Debug, Clone, Copy, Serialize)]
pub struct Source {
    pub id: &'static str,
    pub group: &'static str,
    pub name: &'static str,
    pub detail: &'static str,
    /// Onde acontece: no servidor (canal conectado) ou no Mac da pessoa.
    pub runs_on: &'static str,
    /// Canal que precisa estar conectado, quando a fonte vem de um canal.
    pub channel: Option<&'static str>,
    /// Liga sozinha quando o canal é conectado (a pessoa vê e pode desligar).
    pub default_on: bool,
    /// Dado biométrico (voz ou rosto): exige aceite específico.
    pub biometric: bool,
}

const fn channel(id: &'static str, name: &'static str, detail: &'static str, ch: &'static str) -> Source {
    Source { id, group: "escrita", name, detail, runs_on: "servidor", channel: Some(ch), default_on: true, biometric: false }
}

pub const SOURCES: &[Source] = &[
    channel("email_sent", "Gmail enviados", "Emails que você mandou nos últimos 6 meses e os novos", "email"),
    channel("outlook_sent", "Outlook enviados", "Emails enviados pela conta Microsoft conectada", "teams"),
    channel("slack_sent", "Slack", "Mensagens que você manda no Slack", "slack"),
    channel("teams_sent", "Teams", "Mensagens que você manda nos chats do Teams", "teams"),
    channel("google_chat_sent", "Google Chat", "Mensagens que você manda no Google Chat", "google_chat"),
    Source {
        id: "google_meet",
        group: "fala",
        name: "Reuniões do Meet",
        detail: "Só as suas falas nas transcrições",
        runs_on: "servidor",
        channel: Some("google_meet"),
        default_on: true,
        biometric: false,
    },
    Source {
        id: "whatsapp_mac",
        group: "escrita",
        name: "WhatsApp",
        detail: "Mensagens enviadas por você, lidas do WhatsApp do Mac",
        runs_on: "mac",
        channel: None,
        default_on: false,
        biometric: false,
    },
    Source {
        id: "imessage_mac",
        group: "escrita",
        name: "iMessage",
        detail: "Mensagens enviadas por você no app Mensagens",
        runs_on: "mac",
        channel: None,
        default_on: false,
        biometric: false,
    },
    Source {
        id: "interview",
        group: "fala",
        name: "Conversa de apresentação",
        detail: "O papo por voz do começo: suas respostas viram amostras de voz e de fala",
        runs_on: "servidor",
        channel: None,
        default_on: false,
        biometric: true,
    },
    Source {
        id: "voice_reading",
        group: "fala",
        name: "Leitura guiada",
        detail: "Frases curtas que capturam seu tom, ritmo e sotaque",
        runs_on: "mac",
        channel: None,
        default_on: false,
        biometric: true,
    },
    Source {
        id: "calls",
        group: "fala",
        name: "Ligações",
        detail: "Grava só o seu microfone durante chamadas no Mac",
        runs_on: "mac",
        channel: None,
        default_on: false,
        biometric: true,
    },
    Source {
        id: "face_scan",
        group: "rosto",
        name: "Escaneamento do rosto",
        detail: "Vire a cabeça devagar, como no Face ID",
        runs_on: "mac",
        channel: None,
        default_on: false,
        biometric: true,
    },
    Source {
        id: "photos",
        group: "rosto",
        name: "Fotos",
        detail: "Acha você na sua biblioteca de fotos; as outras são descartadas",
        runs_on: "mac",
        channel: None,
        default_on: false,
        biometric: true,
    },
    Source {
        id: "handwriting",
        group: "letra",
        name: "Letra à mão",
        detail: "Fotos de páginas que você escreveu, com o texto copiado; nunca assinaturas",
        runs_on: "mac",
        channel: None,
        default_on: false,
        biometric: true,
    },
];

pub fn find(id: &str) -> Option<&'static Source> {
    SOURCES.iter().find(|s| s.id == id)
}

/// A fonte está liberada para este clone? Fontes de canal valem por padrão quando o
/// canal está conectado; as demais só depois do aceite.
pub async fn is_enabled(st: &AppState, clone_id: Uuid, source: &str) -> AppResult<bool> {
    let Some(def) = find(source) else { return Ok(false) };
    let row: Option<(bool,)> = sqlx::query_as("SELECT enabled FROM absorption_sources WHERE clone_id = $1 AND source = $2")
        .bind(clone_id)
        .bind(source)
        .fetch_optional(&st.db)
        .await?;
    if let Some((enabled,)) = row {
        return Ok(enabled);
    }
    Ok(def.default_on || privacy_accepted(st, clone_id).await?)
}

/// A pessoa deu a autorização única do onboarding? Então tudo vale por padrão.
pub async fn privacy_accepted(st: &AppState, clone_id: Uuid) -> AppResult<bool> {
    let r: Option<(Option<chrono::DateTime<chrono::Utc>>,)> =
        sqlx::query_as("SELECT privacy_consented_at FROM clones WHERE id = $1").bind(clone_id).fetch_optional(&st.db).await?;
    Ok(matches!(r, Some((Some(_),))))
}

pub struct Item {
    pub external_id: String,
    pub content: String,
    pub contact: Option<String>,
    pub occurred_at: Option<chrono::DateTime<chrono::Utc>>,
}

/// Limpa uma mensagem para virar amostra. Descarta o que não ensina estilo:
/// vazio, só link, só emoji curto demais, códigos de verificação.
pub fn clean(text: &str) -> Option<String> {
    let t = text.trim();
    if t.chars().count() < 4 {
        return None;
    }
    let lower = t.to_lowercase();
    if (lower.starts_with("http://") || lower.starts_with("https://")) && !t.contains(' ') {
        return None;
    }
    if looks_like_code(&lower) {
        return None;
    }
    Some(t.chars().take(4000).collect())
}

/// Mensagens automáticas com código de acesso (OTP, PIN) não dizem nada do estilo
/// e não devem ser guardadas.
fn looks_like_code(lower: &str) -> bool {
    const WORDS: [&str; 7] = ["código", "codigo", "code", "otp", "senha", "pin", "token"];
    if !WORDS.iter().any(|w| lower.contains(w)) {
        return false;
    }
    lower
        .split(|c: char| !c.is_ascii_digit())
        .any(|run| (4..=8).contains(&run.len()))
}

/// Guarda amostras de uma fonte, sem duplicar (mesmo external_id). Devolve quantas entraram.
/// O que o próprio clone mandou pelo canal aparece como "enviado pela pessoa"; isso é
/// descartado aqui, senão o clone aprenderia com ele mesmo.
pub async fn store(st: &AppState, clone_id: Uuid, source: &str, kind: &str, items: Vec<Item>) -> AppResult<usize> {
    let mut added = 0;
    for it in items {
        let Some(content) = clean(&it.content) else { continue };
        let r = sqlx::query(
            "INSERT INTO samples (id, clone_id, source, kind, content, external_id, contact, occurred_at)
             SELECT $1, $2, $3, $4, $5, $6, $7, $8
             WHERE NOT EXISTS (
                 SELECT 1 FROM messages m JOIN conversations c ON c.id = m.conversation_id
                 WHERE c.clone_id = $2 AND m.role = 'clone' AND m.external_id = $6
             )
             ON CONFLICT (clone_id, source, external_id) WHERE external_id IS NOT NULL DO NOTHING",
        )
        .bind(Uuid::new_v4())
        .bind(clone_id)
        .bind(source)
        .bind(kind)
        .bind(content)
        .bind(&it.external_id)
        .bind(&it.contact)
        .bind(it.occurred_at)
        .execute(&st.db)
        .await?;
        added += r.rows_affected() as usize;
    }
    mark_run(st, clone_id, source, added as i32, None).await?;
    Ok(added)
}

pub async fn mark_run(st: &AppState, clone_id: Uuid, source: &str, added: i32, error: Option<String>) -> AppResult<()> {
    let default_on = find(source).is_some_and(|s| s.default_on);
    sqlx::query(
        "INSERT INTO absorption_sources (clone_id, source, enabled, items, last_run_at, last_error)
         VALUES ($1, $2, $3, $4, now(), $5)
         ON CONFLICT (clone_id, source) DO UPDATE
         SET items = absorption_sources.items + EXCLUDED.items, last_run_at = now(), last_error = EXCLUDED.last_error",
    )
    .bind(clone_id)
    .bind(source)
    .bind(default_on)
    .bind(added)
    .bind(error)
    .execute(&st.db)
    .await?;
    Ok(())
}

/// Retreino automático: quando entram amostras novas suficientes, a persona é refeita.
pub async fn retrain_loop(st: AppState) {
    let mut tick = tokio::time::interval(std::time::Duration::from_secs(600));
    loop {
        tick.tick().await;
        if let Err(e) = retrain_due(&st).await {
            tracing::warn!(error = ?e, "falha no retreino automático");
        }
    }
}

pub const RETRAIN_FIRST: i64 = 10;
pub const RETRAIN_EVERY: i64 = 25;

async fn retrain_due(st: &AppState) -> AppResult<()> {
    let due: Vec<(Uuid,)> = sqlx::query_as(
        "SELECT c.id FROM clones c
         WHERE c.auto_train AND c.status <> 'training'
           AND (SELECT count(*) FROM samples s
                WHERE s.clone_id = c.id AND s.created_at > COALESCE(c.persona_updated_at, 'epoch'))
               >= CASE WHEN c.persona IS NULL THEN $1 ELSE $2 END",
    )
    .bind(RETRAIN_FIRST)
    .bind(RETRAIN_EVERY)
    .fetch_all(&st.db)
    .await?;
    for (id,) in due {
        match crate::routes::clone::train_clone(st, id).await {
            Ok(_) => crate::auth::audit(&st.db, None, "clone.auto_train", Some(id.to_string()), json!({})).await,
            Err(e) => tracing::warn!(clone = %id, error = ?e, "retreino automático falhou"),
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clean_drops_noise() {
        assert!(clean("ok").is_none());
        assert!(clean("https://x.com/abc").is_none());
        assert!(clean("Seu código de verificação é 1234").is_none());
        assert!(clean("Seu código é 482913").is_none());
        assert!(clean("Your code: 55-1234").is_none());
        assert!(clean("Chego às 1930, pode ser?").is_some());
        assert_eq!(clean("  bora tomar um café?  ").as_deref(), Some("bora tomar um café?"));
    }

    #[test]
    fn catalog_ids_unique() {
        let mut ids: Vec<_> = SOURCES.iter().map(|s| s.id).collect();
        ids.sort();
        ids.dedup();
        assert_eq!(ids.len(), SOURCES.len());
    }
}
