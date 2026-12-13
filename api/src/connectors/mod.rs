//! Conectores dos canais. Cada canal sabe: montar a URL de autorização (OAuth), trocar o
//! código por tokens, receber mensagens (webhook ou polling) e enviar respostas.
//! O fluxo comum (gerar resposta, rascunho ou envio automático) fica em `pipeline`.

pub mod google;
pub mod microsoft;
pub mod oauth;
pub mod pipeline;
pub mod signature;
pub mod slack;
pub mod whatsapp;
pub mod worker;

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use uuid::Uuid;

/// Credenciais guardadas (criptografadas) em `integrations.credentials`.
#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct Credentials {
    pub access_token: String,
    #[serde(default)]
    pub refresh_token: Option<String>,
    #[serde(default)]
    pub expires_at: Option<DateTime<Utc>>,
    /// Dados do canal (ex.: id do usuário no Google, phone_number_id do WhatsApp).
    #[serde(default)]
    pub extra: Value,
}

impl Credentials {
    pub fn needs_refresh(&self) -> bool {
        self.refresh_token.is_some() && self.expires_at.is_some_and(|e| e < Utc::now() + chrono::Duration::seconds(120))
    }
}

#[derive(Debug, Clone, sqlx::FromRow)]
pub struct IntegrationRow {
    pub id: Uuid,
    pub clone_id: Uuid,
    pub channel: String,
    pub status: String,
    pub reply_mode: String,
    pub credentials: Option<String>,
    pub cursor: Value,
}

pub const INTEGRATION_COLS: &str =
    "id, clone_id, channel, status, reply_mode, credentials, cursor";

/// Mensagem recebida num canal, já normalizada.
#[derive(Debug, Clone, PartialEq)]
pub struct Inbound {
    /// Conversa no canal (canal do Slack, thread do Gmail, chat do Teams, número no WhatsApp).
    pub thread_id: String,
    /// Id da mensagem no canal, para não processar duas vezes.
    pub message_id: String,
    pub sender_name: String,
    pub text: String,
    /// O que o canal precisa para responder (ex.: assunto e Message-ID no email).
    pub context: Value,
}

/// Provedor de OAuth de cada canal.
pub fn provider_of(channel: &str) -> Option<&'static str> {
    match channel {
        "slack" => Some("slack"),
        "email" | "google_chat" | "google_meet" => Some("google"),
        "teams" => Some("microsoft"),
        _ => None,
    }
}

/// Canais sincronizados por polling pelo worker.
pub const POLLED_CHANNELS: &[&str] = &["email", "google_chat", "teams", "google_meet"];

/// Remove tags HTML simples (Teams manda o corpo em HTML).
pub fn strip_html(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut in_tag = false;
    for c in s.chars() {
        match c {
            '<' => in_tag = true,
            '>' => in_tag = false,
            _ if !in_tag => out.push(c),
            _ => {}
        }
    }
    out.replace("&nbsp;", " ").replace("&amp;", "&").replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", "\"").trim().to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn strips_html() {
        assert_eq!(strip_html("<p>Oi&nbsp;<b>Pedro</b></p>"), "Oi Pedro");
    }

    #[test]
    fn refresh_window() {
        let mut c = Credentials { access_token: "a".into(), refresh_token: Some("r".into()), ..Default::default() };
        c.expires_at = Some(Utc::now() + chrono::Duration::seconds(30));
        assert!(c.needs_refresh());
        c.expires_at = Some(Utc::now() + chrono::Duration::hours(1));
        assert!(!c.needs_refresh());
    }
}
