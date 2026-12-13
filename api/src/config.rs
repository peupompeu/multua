use anyhow::Context;

#[derive(Debug, Clone)]
pub struct Config {
    pub database_url: String,
    pub port: u16,
    pub cors_origins: Vec<String>,
    pub anthropic_api_key: Option<String>,
    pub anthropic_base_url: String,
    pub claude_model: String,
    /// open_source (padrão: servidor compatível com OpenAI) ou claude.
    pub llm_provider: String,
    pub llm_base_url: String,
    pub llm_model: String,
    pub llm_api_key: Option<String>,
    /// Serviço de inferência com GPU (voz, imagem, vídeo).
    pub inference_url: Option<String>,
    pub inference_token: Option<String>,
    pub bootstrap_admin: Option<(String, String)>,
    /// Versão dos termos de consentimento de voz, imagem e vídeo vigente.
    pub consent_terms_version: String,
    /// URL pública da API (usada nos redirects de OAuth e webhooks).
    pub public_api_url: String,
    /// Para onde o navegador volta depois de conectar um canal.
    pub app_url: String,
    pub token_encryption_key: Option<String>,
    pub slack: Option<OAuthApp>,
    pub slack_signing_secret: Option<String>,
    pub google: Option<OAuthApp>,
    pub microsoft: Option<OAuthApp>,
    pub microsoft_tenant: String,
    pub whatsapp_app_secret: Option<String>,
    pub whatsapp_verify_token: Option<String>,
    /// Intervalo da sincronização dos canais por polling (Gmail, Google Chat, Teams, Meet).
    pub sync_interval_secs: u64,
    /// Chave do Resend (envio de email). Sem ela a recuperação de senha fica desligada.
    pub resend_api_key: Option<String>,
    /// Remetente dos emails, ex.: "Multua <conta@multua.app>" (domínio verificado no Resend).
    pub email_from: String,
}

#[derive(Debug, Clone)]
pub struct OAuthApp {
    pub client_id: String,
    pub client_secret: String,
}

impl Config {
    pub fn from_env() -> anyhow::Result<Self> {
        let get = |k: &str| std::env::var(k).ok().filter(|v| !v.trim().is_empty());
        Ok(Self {
            database_url: get("DATABASE_URL").context("DATABASE_URL não definido")?,
            port: get("PORT").and_then(|p| p.parse().ok()).unwrap_or(8787),
            cors_origins: get("CORS_ORIGINS")
                .unwrap_or_else(|| "http://localhost:5173".into())
                .split(',')
                .map(|s| s.trim().to_string())
                .collect(),
            anthropic_api_key: get("ANTHROPIC_API_KEY"),
            anthropic_base_url: get("ANTHROPIC_BASE_URL").unwrap_or_else(|| "https://api.anthropic.com".into()),
            claude_model: get("CLAUDE_MODEL").unwrap_or_else(|| "claude-opus-5-5".into()),
            llm_provider: get("LLM_PROVIDER").unwrap_or_else(|| "open_source".into()),
            llm_base_url: get("LLM_BASE_URL").unwrap_or_else(|| "http://localhost:11434".into()),
            llm_model: get("LLM_MODEL").unwrap_or_else(|| "qwen3.5:9b".into()),
            llm_api_key: get("LLM_API_KEY"),
            inference_url: get("INFERENCE_URL").map(|u| u.trim_end_matches('/').to_string()),
            inference_token: get("INFERENCE_TOKEN"),
            bootstrap_admin: match (get("ADMIN_EMAIL"), get("ADMIN_PASSWORD")) {
                (Some(e), Some(p)) => Some((e, p)),
                _ => None,
            },
            consent_terms_version: get("CONSENT_TERMS_VERSION").unwrap_or_else(|| "2026-12-v1".into()),
            public_api_url: get("PUBLIC_API_URL").unwrap_or_else(|| "http://localhost:8787".into()).trim_end_matches('/').into(),
            app_url: get("APP_URL").unwrap_or_else(|| "http://localhost:8080".into()).trim_end_matches('/').into(),
            token_encryption_key: get("TOKEN_ENCRYPTION_KEY"),
            slack: oauth_app(&get, "SLACK"),
            slack_signing_secret: get("SLACK_SIGNING_SECRET"),
            google: oauth_app(&get, "GOOGLE"),
            microsoft: oauth_app(&get, "MICROSOFT"),
            microsoft_tenant: get("MICROSOFT_TENANT").unwrap_or_else(|| "common".into()),
            whatsapp_app_secret: get("WHATSAPP_APP_SECRET"),
            whatsapp_verify_token: get("WHATSAPP_VERIFY_TOKEN"),
            sync_interval_secs: get("SYNC_INTERVAL_SECS").and_then(|v| v.parse().ok()).unwrap_or(60),
            resend_api_key: get("RESEND_API_KEY"),
            email_from: get("EMAIL_FROM").unwrap_or_else(|| "Multua <onboarding@resend.dev>".into()),
        })
    }
}

fn oauth_app(get: &impl Fn(&str) -> Option<String>, prefix: &str) -> Option<OAuthApp> {
    Some(OAuthApp {
        client_id: get(&format!("{prefix}_CLIENT_ID"))?,
        client_secret: get(&format!("{prefix}_CLIENT_SECRET"))?,
    })
}
