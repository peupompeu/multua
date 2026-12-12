use std::convert::Infallible;

use axum::Json;
use axum::extract::{Path, State};
use axum::response::sse::{Event, KeepAlive, Sse};
use chrono::{DateTime, Utc};
use futures::{Stream, StreamExt};
use serde::{Deserialize, Serialize};
use serde_json::json;
use uuid::Uuid;

use super::clone::require_clone;
use crate::AppState;
use crate::auth::AuthUser;
use crate::claude::ChatTurn;
use crate::error::{AppError, AppResult};
use crate::persona::{self, Persona};

/// Quantas mensagens anteriores entram no contexto de cada resposta.
const HISTORY_LIMIT: i64 = 60;

#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct Conversation {
    pub id: Uuid,
    pub channel: String,
    pub title: String,
    pub contact_name: Option<String>,
    pub created_at: DateTime<Utc>,
}

#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct Message {
    pub id: Uuid,
    pub role: String,
    pub content: String,
    pub created_at: DateTime<Utc>,
}

pub async fn list_conversations(State(st): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Vec<Conversation>>> {
    let c = require_clone(&st, u.id).await?;
    Ok(Json(
        sqlx::query_as("SELECT id, channel, title, contact_name, created_at FROM conversations WHERE clone_id = $1 AND integration_id IS NULL ORDER BY created_at DESC")
            .bind(c.id)
            .fetch_all(&st.db)
            .await?,
    ))
}

#[derive(Deserialize)]
pub struct NewConversation {
    pub title: Option<String>,
}

pub async fn create_conversation(
    State(st): State<AppState>,
    AuthUser(u): AuthUser,
    Json(b): Json<NewConversation>,
) -> AppResult<Json<Conversation>> {
    let c = require_clone(&st, u.id).await?;
    Ok(Json(
        sqlx::query_as(
            "INSERT INTO conversations (id, clone_id, title) VALUES ($1, $2, $3) RETURNING id, channel, title, contact_name, created_at",
        )
        .bind(Uuid::new_v4())
        .bind(c.id)
        .bind(b.title.unwrap_or_else(|| "Nova conversa".into()))
        .fetch_one(&st.db)
        .await?,
    ))
}

/// Garante que a conversa pertence ao clone do usuário e devolve (clone_id, canal).
async fn owned_conversation(st: &AppState, user_id: Uuid, conv: Uuid) -> AppResult<(Uuid, String)> {
    sqlx::query_as(
        "SELECT c.id, cv.channel FROM conversations cv JOIN clones c ON c.id = cv.clone_id WHERE cv.id = $1 AND c.owner_id = $2",
    )
    .bind(conv)
    .bind(user_id)
    .fetch_optional(&st.db)
    .await?
    .ok_or(AppError::NotFound)
}

pub async fn list_messages(State(st): State<AppState>, AuthUser(u): AuthUser, Path(id): Path<Uuid>) -> AppResult<Json<Vec<Message>>> {
    owned_conversation(&st, u.id, id).await?;
    Ok(Json(
        sqlx::query_as("SELECT id, role, content, created_at FROM messages WHERE conversation_id = $1 ORDER BY created_at")
            .bind(id)
            .fetch_all(&st.db)
            .await?,
    ))
}

#[derive(Deserialize)]
pub struct SendBody {
    pub content: String,
}

/// Grava a mensagem do usuário e responde em SSE com o texto do clone:
/// eventos `delta` ({"text"}), `done` ({"message_id"}) e `error` ({"message"}).
pub async fn send_message(
    State(st): State<AppState>,
    AuthUser(u): AuthUser,
    Path(conv_id): Path<Uuid>,
    Json(b): Json<SendBody>,
) -> AppResult<Sse<impl Stream<Item = Result<Event, Infallible>>>> {
    let (_, channel) = owned_conversation(&st, u.id, conv_id).await?;
    let clone = require_clone(&st, u.id).await?;
    let persona: Persona = clone
        .persona
        .clone()
        .and_then(|p| serde_json::from_value(p).ok())
        .ok_or_else(|| AppError::BadRequest("treine o clone antes de conversar".into()))?;
    if b.content.trim().is_empty() {
        return Err(AppError::BadRequest("mensagem vazia".into()));
    }

    sqlx::query("INSERT INTO messages (id, conversation_id, role, content) VALUES ($1, $2, 'user', $3)")
        .bind(Uuid::new_v4())
        .bind(conv_id)
        .bind(b.content.trim())
        .execute(&st.db)
        .await?;

    let mut history: Vec<Message> = sqlx::query_as(
        "SELECT id, role, content, created_at FROM messages WHERE conversation_id = $1 ORDER BY created_at DESC LIMIT $2",
    )
    .bind(conv_id)
    .bind(HISTORY_LIMIT)
    .fetch_all(&st.db)
    .await?;
    history.reverse();
    let turns = to_turns(&history);

    let system = persona::build_system_prompt(&clone.display_name, &persona, &channel);
    let upstream = st.llm.stream_chat(&system, &turns).await?;
    let db = st.db.clone();

    let stream = async_stream::stream! {
        let mut full = String::new();
        let mut failed = false;
        futures::pin_mut!(upstream);
        while let Some(piece) = upstream.next().await {
            match piece {
                Ok(text) => {
                    full.push_str(&text);
                    yield Ok(Event::default().event("delta").data(json!({ "text": text }).to_string()));
                }
                Err(e) => {
                    failed = true;
                    tracing::warn!(error = ?e, "falha no stream do clone");
                    let msg = match e { AppError::BadRequest(m) => m, _ => "falha ao gerar resposta".into() };
                    yield Ok(Event::default().event("error").data(json!({ "message": msg }).to_string()));
                    break;
                }
            }
        }
        if !failed && !full.is_empty() {
            let id = Uuid::new_v4();
            let saved = sqlx::query("INSERT INTO messages (id, conversation_id, role, content) VALUES ($1, $2, 'clone', $3)")
                .bind(id).bind(conv_id).bind(&full).execute(&db).await;
            match saved {
                Ok(_) => yield Ok(Event::default().event("done").data(json!({ "message_id": id }).to_string())),
                Err(e) => {
                    tracing::error!(error = ?e, "falha ao salvar resposta");
                    yield Ok(Event::default().event("error").data(json!({ "message": "falha ao salvar resposta" }).to_string()));
                }
            }
        }
    };
    Ok(Sse::new(stream).keep_alive(KeepAlive::default()))
}

/// Converte o histórico em turnos da API: "user" para o interlocutor, "assistant" para o clone,
/// juntando mensagens seguidas do mesmo lado e garantindo que comece com "user".
pub fn to_turns(history: &[Message]) -> Vec<ChatTurn> {
    let mut turns: Vec<ChatTurn> = Vec::new();
    for m in history {
        let role = if m.role == "clone" { "assistant" } else { "user" };
        match turns.last_mut() {
            Some(last) if last.role == role => {
                last.content.push_str("\n\n");
                last.content.push_str(&m.content);
            }
            _ => turns.push(ChatTurn { role: role.into(), content: m.content.clone() }),
        }
    }
    while turns.first().is_some_and(|t| t.role != "user") {
        turns.remove(0);
    }
    turns
}

#[cfg(test)]
mod tests {
    use super::*;

    fn msg(role: &str, content: &str) -> Message {
        Message { id: Uuid::new_v4(), role: role.into(), content: content.into(), created_at: Utc::now() }
    }

    #[test]
    fn merges_and_starts_with_user() {
        let h = [msg("clone", "oi"), msg("user", "a"), msg("user", "b"), msg("clone", "c"), msg("user", "d")];
        let t = to_turns(&h);
        assert_eq!(t.len(), 3);
        assert_eq!(t[0], ChatTurn { role: "user".into(), content: "a\n\nb".into() });
        assert_eq!(t[1].role, "assistant");
        assert_eq!(t[2].content, "d");
    }
}
