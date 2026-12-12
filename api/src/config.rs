use anyhow::Context;

#[derive(Debug, Clone)]
pub struct Config {
    pub database_url: String,
    pub port: u16,
    pub cors_origins: Vec<String>,
    pub anthropic_api_key: Option<String>,
    pub anthropic_base_url: String,
    pub claude_model: String,
    pub bootstrap_admin: Option<(String, String)>,
    /// Versão dos termos de consentimento de voz, imagem e vídeo vigente.
    pub consent_terms_version: String,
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
            bootstrap_admin: match (get("ADMIN_EMAIL"), get("ADMIN_PASSWORD")) {
                (Some(e), Some(p)) => Some((e, p)),
                _ => None,
            },
            consent_terms_version: get("CONSENT_TERMS_VERSION").unwrap_or_else(|| "2026-12-v1".into()),
        })
    }
}
