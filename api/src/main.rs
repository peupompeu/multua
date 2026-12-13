//! Multua API: backend do clone digital.

mod absorb;
mod auth;
mod claude;
mod config;
mod connectors;
mod crypto;
mod error;
mod integrations;
mod llm;
mod mail;
mod media;
mod persona;
mod routes;
mod sse;
mod warmup;

use std::sync::Arc;

use axum::http::{HeaderValue, Method, header};
use sqlx::postgres::PgPoolOptions;
use tower_http::cors::CorsLayer;
use tower_http::trace::TraceLayer;
use tracing_subscriber::EnvFilter;

use crate::config::Config;
use crate::crypto::Vault;
use crate::llm::Llm;

#[derive(Clone)]
pub struct AppState {
    pub db: sqlx::PgPool,
    pub llm: Llm,
    pub vault: Vault,
    pub http: reqwest::Client,
    pub inference: Option<media::Inference>,
    pub mailer: Option<mail::Mailer>,
    pub config: Arc<Config>,
}

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let _ = dotenvy::dotenv();
    tracing_subscriber::fmt()
        .with_env_filter(EnvFilter::try_from_default_env().unwrap_or_else(|_| "multua_api=info,tower_http=info".into()))
        .init();

    let config = Arc::new(Config::from_env()?);
    // Conexões ociosas são fechadas logo: o Postgres serverless (Neon) só desliga sem conexões ativas.
    let db = PgPoolOptions::new()
        .max_connections(10)
        .min_connections(0)
        .idle_timeout(std::time::Duration::from_secs(60))
        .connect(&config.database_url)
        .await?;
    sqlx::migrate!("./migrations").run(&db).await?;

    auth::ensure_bootstrap_admin(&db, &config).await?;

    let state = AppState {
        db,
        llm: Llm::from_config(&config),
        vault: Vault::new(config.token_encryption_key.as_deref())?,
        http: reqwest::Client::builder().timeout(std::time::Duration::from_secs(30)).build()?,
        inference: media::Inference::from_config(&config),
        mailer: mail::Mailer::from_config(&config),
        config: config.clone(),
    };

    tracing::info!(llm = %state.llm.describe(), "modelo de texto");
    if state.mailer.is_none() {
        tracing::warn!("RESEND_API_KEY ausente: recuperação de senha por email desativada");
    }
    tokio::spawn(absorb::retrain_loop(state.clone()));
    if state.vault.is_configured() {
        tokio::spawn(connectors::worker::run(state.clone()));
    } else {
        tracing::warn!("TOKEN_ENCRYPTION_KEY ausente: conectores desativados");
    }

    let origins: Vec<HeaderValue> = config
        .cors_origins
        .iter()
        .filter_map(|o| o.parse().ok())
        .collect();
    let cors = CorsLayer::new()
        .allow_origin(origins)
        .allow_methods([Method::GET, Method::POST, Method::PATCH, Method::DELETE])
        .allow_headers([header::AUTHORIZATION, header::CONTENT_TYPE]);

    // Referências de voz e rosto chegam em base64 no corpo JSON.
    let app = routes::router(state)
        .layer(axum::extract::DefaultBodyLimit::max(25 * 1024 * 1024))
        .layer(cors).layer(TraceLayer::new_for_http());

    let addr = format!("0.0.0.0:{}", config.port);
    tracing::info!("Multua API ouvindo em {addr}");
    let listener = tokio::net::TcpListener::bind(&addr).await?;
    axum::serve(listener, app).await?;
    Ok(())
}
