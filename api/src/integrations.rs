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
        auth: "WhatsApp Business Platform: número business e token",
        capabilities: &["ler mensagens", "responder texto"],
        implemented: true,
        notes: "A API oficial exige número business; não conecta no WhatsApp pessoal.",
    },
    Channel {
        id: "email",
        name: "Gmail",
        auth: "OAuth Google",
        capabilities: &["ler emails novos", "sugerir respostas", "responder na mesma conversa"],
        implemented: true,
        notes: "Newsletters e emails automáticos são ignorados.",
    },
    Channel {
        id: "google_chat",
        name: "Google Chat",
        auth: "OAuth Google (Workspace)",
        capabilities: &["responder mensagens diretas"],
        implemented: true,
        notes: "",
    },
    Channel {
        id: "teams",
        name: "Microsoft Teams",
        auth: "OAuth Microsoft (Graph)",
        capabilities: &["responder chats"],
        implemented: true,
        notes: "",
    },
    Channel {
        id: "slack",
        name: "Slack",
        auth: "Slack App (OAuth, Events API)",
        capabilities: &["responder DMs e menções"],
        implemented: true,
        notes: "",
    },
    Channel {
        id: "google_meet",
        name: "Google Meet",
        auth: "OAuth Google",
        capabilities: &["aprender com as transcrições das suas reuniões"],
        implemented: true,
        notes: "Entrar ao vivo nas reuniões vem com a voz e o vídeo em tempo real.",
    },
];

pub fn find(id: &str) -> Option<&'static Channel> {
    CHANNELS.iter().find(|c| c.id == id)
}
