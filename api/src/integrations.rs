//! Catálogo de canais. Cada canal vira um adaptador que (a) recebe mensagens por webhook
//! ou polling, (b) pede uma resposta ao clone e (c) envia a resposta, ou guarda como
//! rascunho para a pessoa aprovar (reply_mode = draft, o padrão).

use serde::Serialize;

#[derive(Debug, Clone, Serialize)]
pub struct Channel {
    pub id: &'static str,
    pub name: &'static str,
    /// Como a conexão é feita.
    pub auth: &'static str,
    /// O que o clone faz nesse canal.
    pub capabilities: &'static [&'static str],
    /// Já existe adaptador funcional?
    pub implemented: bool,
    pub notes: &'static str,
}

pub const CHANNELS: &[Channel] = &[
    Channel {
        id: "whatsapp",
        name: "WhatsApp",
        auth: "WhatsApp Business Platform (Cloud API), número dedicado",
        capabilities: &["ler mensagens", "responder texto", "enviar áudio com a voz do clone"],
        implemented: false,
        notes: "A API oficial exige número business; não conecta no WhatsApp pessoal.",
    },
    Channel {
        id: "email",
        name: "Email (Gmail / Outlook)",
        auth: "OAuth Google ou Microsoft",
        capabilities: &["ler emails", "criar rascunhos", "enviar respostas"],
        implemented: false,
        notes: "",
    },
    Channel {
        id: "google_chat",
        name: "Google Chat",
        auth: "App do Google Chat no Workspace + OAuth",
        capabilities: &["responder mensagens diretas e em espaços"],
        implemented: false,
        notes: "",
    },
    Channel {
        id: "teams",
        name: "Microsoft Teams",
        auth: "Bot do Azure + Microsoft Graph",
        capabilities: &["responder chats", "participar de reuniões"],
        implemented: false,
        notes: "",
    },
    Channel {
        id: "slack",
        name: "Slack",
        auth: "Slack App (OAuth, Events API)",
        capabilities: &["responder DMs e menções"],
        implemented: false,
        notes: "",
    },
    Channel {
        id: "google_meet",
        name: "Google Meet",
        auth: "Bot participante (Meet Media API) + Calendar",
        capabilities: &["entrar em reuniões", "transcrever", "falar com a voz do clone"],
        implemented: false,
        notes: "Exige voz verificada e aviso aos participantes de que é um clone.",
    },
];

pub fn find(id: &str) -> Option<&'static Channel> {
    CHANNELS.iter().find(|c| c.id == id)
}
