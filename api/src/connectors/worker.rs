//! Sincronização periódica dos canais por polling.

use chrono::Utc;
use serde_json::json;

use super::pipeline::credentials;
use super::{INTEGRATION_COLS, IntegrationRow, POLLED_CHANNELS, google, microsoft};
use crate::AppState;
use crate::error::AppResult;

pub async fn run(st: AppState) {
    let mut tick = tokio::time::interval(std::time::Duration::from_secs(st.config.sync_interval_secs));
    loop {
        tick.tick().await;
        if let Err(e) = sync_all(&st).await {
            tracing::warn!(error = ?e, "falha na rodada de sincronização");
        }
    }
}

async fn sync_all(st: &AppState) -> AppResult<()> {
    let rows: Vec<IntegrationRow> = sqlx::query_as(&format!(
        "SELECT {INTEGRATION_COLS} FROM integrations WHERE status = 'connected' AND channel = ANY($1)"
    ))
    .bind(POLLED_CHANNELS)
    .fetch_all(&st.db)
    .await?;
    for integ in rows {
        sync_one(st, &integ).await;
    }
    Ok(())
}

/// Sincroniza um canal e registra o resultado (também usado pelo botão "sincronizar agora").
pub async fn sync_one(st: &AppState, integ: &IntegrationRow) -> Option<usize> {
    let started = Utc::now().timestamp();
    let result = async {
        let creds = credentials(st, integ).await?;
        match integ.channel.as_str() {
            "email" => google::gmail_sync(st, integ, &creds).await,
            "google_chat" => google::chat_sync(st, integ, &creds).await,
            "google_meet" => google::meet_sync(st, integ, &creds).await,
            "teams" => microsoft::sync(st, integ, &creds).await,
            _ => Ok(0),
        }
    }
    .await;
    let (error, count) = match result {
        Ok(n) => (None, Some(n)),
        Err(e) => {
            tracing::warn!(integration = %integ.id, channel = %integ.channel, error = ?e, "sincronização falhou");
            (Some(e.to_string()), None)
        }
    };
    // Só avança o cursor quando a rodada deu certo, para não perder mensagens.
    let res = sqlx::query(
        "UPDATE integrations SET last_sync_at = now(), last_error = $2,
                cursor = CASE WHEN $2::text IS NULL THEN cursor || $3 ELSE cursor END
         WHERE id = $1",
    )
    .bind(integ.id)
    .bind(&error)
    .bind(json!({ "since": started - 5 }))
    .execute(&st.db)
    .await;
    if let Err(e) = res {
        tracing::warn!(error = ?e, "falha ao gravar resultado da sincronização");
    }
    count
}
