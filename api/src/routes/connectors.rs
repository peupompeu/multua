//! Rotas dos conectores: autorização, webhooks, sincronização e fila de aprovação.

use axum::Json;
use axum::body::Bytes;
use axum::extract::{Path, Query, State};
use axum::http::{HeaderMap, StatusCode};
use axum::response::{IntoResponse, Redirect, Response};
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use uuid::Uuid;

use super::clone::require_clone;
use crate::AppState;
use crate::auth::{self, AuthUser};
use crate::connectors::slack::SlackEvent;
use crate::connectors::{
    Credentials, INTEGRATION_COLS, IntegrationRow, oauth, pipeline, signature, slack, whatsapp, worker,
};
use crate::error::{AppError, AppResult};

fn require_vault(st: &AppState) -> AppResult<()> {
    if st.vault.is_configured() {
        Ok(())
    } else {
        Err(AppError::Unavailable("conectores desativados no servidor (TOKEN_ENCRYPTION_KEY)".into()))
    }
}

async fn owned_integration(st: &AppState, user_id: Uuid, id: Uuid) -> AppResult<IntegrationRow> {
    let c = require_clone(st, user_id).await?;
    let integ = pipeline::load_integration(st, id).await?;
    if integ.clone_id != c.id {
        return Err(AppError::NotFound);
    }
    Ok(integ)
}

pub async fn authorize(State(st): State<AppState>, AuthUser(u): AuthUser, Path(channel): Path<String>) -> AppResult<Json<Value>> {
    require_vault(&st)?;
    let c = require_clone(&st, u.id).await?;
    let url = oauth::authorize_url(&st, u.id, c.id, &channel).await?;
    Ok(Json(json!({ "url": url })))
}

#[derive(Deserialize)]
pub struct CallbackQuery {
    pub code: Option<String>,
    pub state: Option<String>,
    pub error: Option<String>,
}

/// Volta do OAuth: troca o código e devolve a pessoa para o app.
pub async fn oauth_callback(State(st): State<AppState>, Path(provider): Path<String>, Query(q): Query<CallbackQuery>) -> Response {
    let back = |ok: bool, detail: &str| {
        Redirect::to(&format!("{}/#/connected?ok={ok}&detail={}", st.config.app_url, url_escape(detail))).into_response()
    };
    if let Some(err) = q.error {
        return back(false, &err);
    }
    let (Some(code), Some(state)) = (q.code, q.state) else { return back(false, "resposta incompleta") };
    match oauth::complete(&st, &provider, &code, &state).await {
        Ok(channel) => back(true, &channel),
        Err(e) => {
            tracing::warn!(error = ?e, provider, "OAuth falhou");
            back(false, &e.to_string())
        }
    }
}

fn url_escape(s: &str) -> String {
    url::form_urlencoded::byte_serialize(s.as_bytes()).collect()
}

#[derive(Deserialize)]
pub struct WhatsAppCredentials {
    pub phone_number_id: String,
    pub access_token: String,
}

/// WhatsApp não usa OAuth do usuário: a pessoa informa o número business e o token.
pub async fn whatsapp_credentials(
    State(st): State<AppState>,
    AuthUser(u): AuthUser,
    Json(b): Json<WhatsAppCredentials>,
) -> AppResult<Json<Value>> {
    require_vault(&st)?;
    let c = require_clone(&st, u.id).await?;
    let display = whatsapp::validate(&st, b.phone_number_id.trim(), b.access_token.trim()).await?;
    let creds = Credentials {
        access_token: b.access_token.trim().to_string(),
        extra: json!({ "phone_number_id": b.phone_number_id.trim(), "display_phone_number": display }),
        ..Default::default()
    };
    let sealed = st.vault.seal(&serde_json::to_string(&creds).map_err(|e| anyhow::anyhow!(e))?)?;
    sqlx::query(
        "INSERT INTO integrations (id, clone_id, channel, status, credentials, external_account_id)
         VALUES ($1, $2, 'whatsapp', 'connected', $3, $4)
         ON CONFLICT (clone_id, channel) DO UPDATE
         SET status = 'connected', credentials = EXCLUDED.credentials, external_account_id = EXCLUDED.external_account_id, last_error = NULL",
    )
    .bind(Uuid::new_v4())
    .bind(c.id)
    .bind(sealed)
    .bind(b.phone_number_id.trim())
    .execute(&st.db)
    .await?;
    auth::audit(&st.db, Some(u.id), "integration.authorized", Some("whatsapp".into()), json!({ "number": display })).await;
    Ok(Json(json!({ "ok": true, "number": display })))
}

pub async fn sync_now(State(st): State<AppState>, AuthUser(u): AuthUser, Path(id): Path<Uuid>) -> AppResult<Json<Value>> {
    let integ = owned_integration(&st, u.id, id).await?;
    if integ.status != "connected" {
        return Err(AppError::BadRequest("canal não está conectado".into()));
    }
    let n = worker::sync_one(&st, &integ).await;
    Ok(Json(json!({ "ok": n.is_some(), "new_messages": n })))
}

pub async fn disconnect(State(st): State<AppState>, AuthUser(u): AuthUser, Path(id): Path<Uuid>) -> AppResult<Json<Value>> {
    let integ = owned_integration(&st, u.id, id).await?;
    sqlx::query("UPDATE integrations SET status = 'disabled', credentials = NULL WHERE id = $1")
        .bind(integ.id)
        .execute(&st.db)
        .await?;
    auth::audit(&st.db, Some(u.id), "integration.disconnect", Some(integ.channel), json!({})).await;
    Ok(Json(json!({ "ok": true })))
}

// ---------- Fila de aprovação ----------

#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct DraftRow {
    pub id: Uuid,
    pub channel: String,
    pub contact_name: Option<String>,
    pub incoming: Option<String>,
    pub content: String,
    pub status: String,
    pub error: Option<String>,
    pub created_at: DateTime<Utc>,
}

#[derive(Deserialize)]
pub struct DraftQuery {
    pub status: Option<String>,
}

pub async fn list_drafts(State(st): State<AppState>, AuthUser(u): AuthUser, Query(q): Query<DraftQuery>) -> AppResult<Json<Vec<DraftRow>>> {
    let c = require_clone(&st, u.id).await?;
    Ok(Json(
        sqlx::query_as(
            "SELECT d.id, i.channel, cv.contact_name, m.content AS incoming, d.content, d.status, d.error, d.created_at
             FROM drafts d
             JOIN integrations i ON i.id = d.integration_id
             JOIN conversations cv ON cv.id = d.conversation_id
             LEFT JOIN messages m ON m.id = d.reply_to_id
             WHERE i.clone_id = $1 AND d.status = COALESCE($2, d.status)
             ORDER BY d.created_at DESC LIMIT 100",
        )
        .bind(c.id)
        .bind(q.status.unwrap_or_else(|| "pending".into()))
        .fetch_all(&st.db)
        .await?,
    ))
}

async fn owned_draft(st: &AppState, user_id: Uuid, id: Uuid) -> AppResult<()> {
    let c = require_clone(st, user_id).await?;
    let ok: Option<(Uuid,)> = sqlx::query_as(
        "SELECT d.id FROM drafts d JOIN integrations i ON i.id = d.integration_id WHERE d.id = $1 AND i.clone_id = $2",
    )
    .bind(id)
    .bind(c.id)
    .fetch_optional(&st.db)
    .await?;
    ok.map(|_| ()).ok_or(AppError::NotFound)
}

#[derive(Deserialize)]
pub struct ApproveBody {
    pub content: Option<String>,
}

pub async fn approve_draft(
    State(st): State<AppState>,
    AuthUser(u): AuthUser,
    Path(id): Path<Uuid>,
    Json(b): Json<ApproveBody>,
) -> AppResult<Json<Value>> {
    owned_draft(&st, u.id, id).await?;
    pipeline::send_draft(&st, id, b.content).await?;
    auth::audit(&st.db, Some(u.id), "draft.approve", Some(id.to_string()), json!({})).await;
    Ok(Json(json!({ "ok": true })))
}

pub async fn discard_draft(State(st): State<AppState>, AuthUser(u): AuthUser, Path(id): Path<Uuid>) -> AppResult<Json<Value>> {
    owned_draft(&st, u.id, id).await?;
    sqlx::query("UPDATE drafts SET status = 'discarded', decided_at = now() WHERE id = $1 AND status IN ('pending', 'failed')")
        .bind(id)
        .execute(&st.db)
        .await?;
    Ok(Json(json!({ "ok": true })))
}

// ---------- Webhooks ----------

async fn integration_by_account(st: &AppState, channel: &str, account: &str) -> AppResult<Option<IntegrationRow>> {
    Ok(sqlx::query_as(&format!(
        "SELECT {INTEGRATION_COLS} FROM integrations WHERE channel = $1 AND external_account_id = $2 AND status = 'connected'"
    ))
    .bind(channel)
    .bind(account)
    .fetch_optional(&st.db)
    .await?)
}

pub async fn slack_webhook(State(st): State<AppState>, headers: HeaderMap, body: Bytes) -> AppResult<Response> {
    let secret = st.config.slack_signing_secret.clone().ok_or_else(|| AppError::Unavailable("Slack não configurado".into()))?;
    let h = |k: &str| headers.get(k).and_then(|v| v.to_str().ok()).unwrap_or_default().to_string();
    if !signature::verify_slack(&secret, &h("x-slack-request-timestamp"), &body, &h("x-slack-signature"), Utc::now().timestamp()) {
        return Err(AppError::Unauthorized);
    }
    let payload: Value = serde_json::from_slice(&body).map_err(|_| AppError::BadRequest("JSON inválido".into()))?;
    match slack::parse_event(&payload) {
        SlackEvent::Challenge(c) => Ok(Json(json!({ "challenge": c })).into_response()),
        SlackEvent::Message { account, mut inbound } => {
            if let Some(integ) = integration_by_account(&st, "slack", &account).await? {
                // O Slack exige resposta em até 3 s: o processamento segue em segundo plano.
                let st2 = st.clone();
                tokio::spawn(async move {
                    if let Ok(creds) = pipeline::credentials(&st2, &integ).await {
                        inbound.sender_name = slack::display_name(&st2, &creds, &inbound.sender_name).await;
                    }
                    if let Err(e) = pipeline::handle_inbound(&st2, &integ, inbound).await {
                        tracing::warn!(error = ?e, "falha ao processar mensagem do Slack");
                    }
                });
            }
            Ok(StatusCode::OK.into_response())
        }
        SlackEvent::Own { account, ts, text } => {
            if let Some(integ) = integration_by_account(&st, "slack", &account).await? {
                let st2 = st.clone();
                tokio::spawn(async move {
                    let item = crate::absorb::Item { external_id: ts, content: text, contact: None, occurred_at: Some(Utc::now()) };
                    let res = async {
                        if crate::absorb::is_enabled(&st2, integ.clone_id, "slack_sent").await? {
                            crate::absorb::store(&st2, integ.clone_id, "slack_sent", "text", vec![item]).await?;
                        }
                        Ok::<_, AppError>(())
                    }
                    .await;
                    if let Err(e) = res {
                        tracing::warn!(error = ?e, "falha ao absorver mensagem do Slack");
                    }
                });
            }
            Ok(StatusCode::OK.into_response())
        }
        SlackEvent::Ignore => Ok(StatusCode::OK.into_response()),
    }
}

#[derive(Deserialize)]
pub struct MetaVerify {
    #[serde(rename = "hub.mode")]
    pub mode: Option<String>,
    #[serde(rename = "hub.verify_token")]
    pub verify_token: Option<String>,
    #[serde(rename = "hub.challenge")]
    pub challenge: Option<String>,
}

pub async fn whatsapp_verify(State(st): State<AppState>, Query(q): Query<MetaVerify>) -> AppResult<String> {
    let expected = st.config.whatsapp_verify_token.as_deref().ok_or_else(|| AppError::Unavailable("WhatsApp não configurado".into()))?;
    if q.mode.as_deref() == Some("subscribe") && q.verify_token.as_deref() == Some(expected) {
        return Ok(q.challenge.unwrap_or_default());
    }
    Err(AppError::Forbidden("token de verificação inválido".into()))
}

pub async fn whatsapp_webhook(State(st): State<AppState>, headers: HeaderMap, body: Bytes) -> AppResult<StatusCode> {
    let secret = st.config.whatsapp_app_secret.clone().ok_or_else(|| AppError::Unavailable("WhatsApp não configurado".into()))?;
    let sig = headers.get("x-hub-signature-256").and_then(|v| v.to_str().ok()).unwrap_or_default();
    if !signature::verify_meta(&secret, &body, sig) {
        return Err(AppError::Unauthorized);
    }
    let payload: Value = serde_json::from_slice(&body).map_err(|_| AppError::BadRequest("JSON inválido".into()))?;
    let msgs = whatsapp::parse_webhook(&payload);
    let st2 = st.clone();
    tokio::spawn(async move {
        for (phone_id, inbound) in msgs {
            match integration_by_account(&st2, "whatsapp", &phone_id).await {
                Ok(Some(integ)) => {
                    if let Err(e) = pipeline::handle_inbound(&st2, &integ, inbound).await {
                        tracing::warn!(error = ?e, "falha ao processar mensagem do WhatsApp");
                    }
                }
                Ok(None) => tracing::info!(phone_id, "mensagem para número sem clone conectado"),
                Err(e) => tracing::warn!(error = ?e, "falha ao buscar integração"),
            }
        }
    });
    Ok(StatusCode::OK)
}
