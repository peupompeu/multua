//! Fluxo comum dos canais: mensagem recebida -> resposta do clone -> rascunho ou envio.

use serde_json::Value;
use uuid::Uuid;

use super::{Credentials, INTEGRATION_COLS, Inbound, IntegrationRow, google, microsoft, oauth, slack, whatsapp};
use crate::AppState;
use crate::error::{AppError, AppResult};
use crate::persona::{self, Persona};
use crate::routes::chat::{Message, to_turns};

const HISTORY_LIMIT: i64 = 30;

pub async fn load_integration(st: &AppState, id: Uuid) -> AppResult<IntegrationRow> {
    sqlx::query_as(&format!("SELECT {INTEGRATION_COLS} FROM integrations WHERE id = $1"))
        .bind(id)
        .fetch_optional(&st.db)
        .await?
        .ok_or(AppError::NotFound)
}

/// Lê as credenciais, renovando o token de acesso quando está para vencer.
pub async fn credentials(st: &AppState, integ: &IntegrationRow) -> AppResult<Credentials> {
    let sealed = integ.credentials.as_deref().ok_or_else(|| AppError::BadRequest("canal sem credenciais".into()))?;
    let mut creds: Credentials = serde_json::from_str(&st.vault.open(sealed)?).map_err(|e| anyhow::anyhow!(e))?;
    if creds.needs_refresh() {
        creds = oauth::refresh(st, &integ.channel, creds).await?;
        save_credentials(st, integ.id, &creds).await?;
    }
    Ok(creds)
}

pub async fn save_credentials(st: &AppState, integration_id: Uuid, creds: &Credentials) -> AppResult<()> {
    let sealed = st.vault.seal(&serde_json::to_string(creds).map_err(|e| anyhow::anyhow!(e))?)?;
    sqlx::query("UPDATE integrations SET credentials = $2 WHERE id = $1")
        .bind(integration_id)
        .bind(sealed)
        .execute(&st.db)
        .await?;
    Ok(())
}

/// Processa uma mensagem recebida. Devolve `false` se ela já tinha sido processada.
pub async fn handle_inbound(st: &AppState, integ: &IntegrationRow, inbound: Inbound) -> AppResult<bool> {
    let (conv_id,): (Uuid,) = sqlx::query_as(
        "INSERT INTO conversations (id, clone_id, channel, title, integration_id, external_id, contact_name)
         VALUES ($1, $2, $3, $4, $5, $6, $4)
         ON CONFLICT (integration_id, external_id) WHERE integration_id IS NOT NULL
         DO UPDATE SET contact_name = EXCLUDED.contact_name
         RETURNING id",
    )
    .bind(Uuid::new_v4())
    .bind(integ.clone_id)
    .bind(&integ.channel)
    .bind(&inbound.sender_name)
    .bind(integ.id)
    .bind(&inbound.thread_id)
    .fetch_one(&st.db)
    .await?;

    let inserted: Option<(Uuid,)> = sqlx::query_as(
        "INSERT INTO messages (id, conversation_id, role, content, sender_name, external_id)
         VALUES ($1, $2, 'user', $3, $4, $5)
         ON CONFLICT (conversation_id, external_id) WHERE external_id IS NOT NULL DO NOTHING
         RETURNING id",
    )
    .bind(Uuid::new_v4())
    .bind(conv_id)
    .bind(&inbound.text)
    .bind(&inbound.sender_name)
    .bind(&inbound.message_id)
    .fetch_optional(&st.db)
    .await?;
    let Some((message_id,)) = inserted else { return Ok(false) };

    let (display_name, persona): (String, Option<Value>) =
        sqlx::query_as("SELECT display_name, persona FROM clones WHERE id = $1")
            .bind(integ.clone_id)
            .fetch_one(&st.db)
            .await?;
    let Some(persona) = persona.and_then(|p| serde_json::from_value::<Persona>(p).ok()) else {
        tracing::info!(integration = %integ.id, "clone ainda não treinado; mensagem guardada sem resposta");
        return Ok(true);
    };

    let mut history: Vec<Message> = sqlx::query_as(
        "SELECT id, role, content, created_at FROM messages WHERE conversation_id = $1 ORDER BY created_at DESC LIMIT $2",
    )
    .bind(conv_id)
    .bind(HISTORY_LIMIT)
    .fetch_all(&st.db)
    .await?;
    history.reverse();
    let system = format!(
        "{}\n\nVocê está respondendo {} no canal {}. Escreva só a resposta, sem saudação de assinatura de IA.",
        persona::build_system_prompt(&display_name, &persona, &integ.channel),
        inbound.sender_name,
        integ.channel
    );
    let reply = st.llm.complete_text(&system, &to_turns(&history)).await?;
    if reply.trim().is_empty() {
        return Ok(true);
    }

    let draft_id = Uuid::new_v4();
    sqlx::query(
        "INSERT INTO drafts (id, integration_id, conversation_id, reply_to_id, content, context) VALUES ($1, $2, $3, $4, $5, $6)",
    )
    .bind(draft_id)
    .bind(integ.id)
    .bind(conv_id)
    .bind(message_id)
    .bind(&reply)
    .bind(&inbound.context)
    .execute(&st.db)
    .await?;

    if integ.reply_mode == "auto"
        && let Err(e) = send_draft(st, draft_id, None).await {
            tracing::warn!(error = ?e, draft = %draft_id, "envio automático falhou; fica para aprovação");
        }
    Ok(true)
}

/// Envia um rascunho (aprovado pela pessoa ou no modo automático), opcionalmente editado.
pub async fn send_draft(st: &AppState, draft_id: Uuid, edited: Option<String>) -> AppResult<()> {
    let (integration_id, conv_id, content, context, status): (Uuid, Uuid, String, Value, String) = sqlx::query_as(
        "SELECT integration_id, conversation_id, content, context, status FROM drafts WHERE id = $1",
    )
    .bind(draft_id)
    .fetch_optional(&st.db)
    .await?
    .ok_or(AppError::NotFound)?;
    if status != "pending" && status != "failed" {
        return Err(AppError::Conflict("rascunho já foi decidido".into()));
    }
    let text = edited.filter(|t| !t.trim().is_empty()).unwrap_or(content);
    let integ = load_integration(st, integration_id).await?;
    let (thread_id,): (String,) = sqlx::query_as("SELECT external_id FROM conversations WHERE id = $1")
        .bind(conv_id)
        .fetch_one(&st.db)
        .await?;

    let result = async {
        let creds = credentials(st, &integ).await?;
        send(st, &integ, &creds, &thread_id, &context, &text).await
    }
    .await;

    match result {
        Ok(external_id) => {
            sqlx::query("UPDATE drafts SET status = 'sent', content = $2, decided_at = now(), error = NULL WHERE id = $1")
                .bind(draft_id)
                .bind(&text)
                .execute(&st.db)
                .await?;
            sqlx::query("INSERT INTO messages (id, conversation_id, role, content, external_id) VALUES ($1, $2, 'clone', $3, $4)")
                .bind(Uuid::new_v4())
                .bind(conv_id)
                .bind(&text)
                .bind(external_id)
                .execute(&st.db)
                .await?;
            Ok(())
        }
        Err(e) => {
            sqlx::query("UPDATE drafts SET status = 'failed', error = $2 WHERE id = $1")
                .bind(draft_id)
                .bind(e.to_string())
                .execute(&st.db)
                .await?;
            Err(e)
        }
    }
}

/// Envia a mensagem pelo canal. Devolve o id da mensagem enviada, quando o canal informa.
async fn send(
    st: &AppState,
    integ: &IntegrationRow,
    creds: &Credentials,
    thread_id: &str,
    context: &Value,
    text: &str,
) -> AppResult<Option<String>> {
    match integ.channel.as_str() {
        "slack" => slack::send(st, creds, thread_id, text).await,
        "whatsapp" => whatsapp::send(st, creds, thread_id, text).await,
        "email" => google::gmail_send(st, creds, thread_id, context, text).await,
        "google_chat" => google::chat_send(st, creds, thread_id, text).await,
        "teams" => microsoft::send(st, creds, thread_id, text).await,
        other => Err(AppError::BadRequest(format!("o canal {other} não envia mensagens"))),
    }
}

pub fn context_str<'a>(ctx: &'a Value, key: &str) -> &'a str {
    ctx.get(key).and_then(Value::as_str).unwrap_or_default()
}
