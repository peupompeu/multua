//! Slack: o clone responde mensagens diretas com o token de usuário da pessoa.
//! Recebe eventos pela Events API (`POST /webhooks/slack`).

use serde_json::{Value, json};

use super::{Credentials, Inbound};
use crate::AppState;
use crate::config::OAuthApp;
use crate::error::{AppError, AppResult};

pub const USER_SCOPES: &str = "im:history,im:read,chat:write,users:read";

pub async fn exchange(st: &AppState, app: &OAuthApp, code: &str, redirect: &str) -> AppResult<(Credentials, String)> {
    let resp: Value = st
        .http
        .post("https://slack.com/api/oauth.v2.access")
        .form(&[
            ("client_id", app.client_id.as_str()),
            ("client_secret", app.client_secret.as_str()),
            ("code", code),
            ("redirect_uri", redirect),
        ])
        .send()
        .await
        .map_err(|e| anyhow::anyhow!(e))?
        .json()
        .await
        .map_err(|e| anyhow::anyhow!(e))?;
    if resp["ok"] != true {
        return Err(AppError::BadRequest(format!("Slack recusou: {}", resp["error"])));
    }
    let token = resp["authed_user"]["access_token"].as_str().ok_or_else(|| AppError::BadRequest("Slack não devolveu token de usuário".into()))?;
    let account = account_id(resp["team"]["id"].as_str().unwrap_or_default(), resp["authed_user"]["id"].as_str().unwrap_or_default());
    Ok((
        Credentials { access_token: token.to_string(), extra: json!({ "team": resp["team"]["name"] }), ..Default::default() },
        account,
    ))
}

pub fn account_id(team: &str, user: &str) -> String {
    format!("{team}:{user}")
}

/// O que fazer com um payload da Events API.
#[derive(Debug, PartialEq)]
pub enum SlackEvent {
    Challenge(String),
    Message { account: String, inbound: Inbound },
    /// Mensagem da própria pessoa numa DM: não é respondida, mas ensina o estilo.
    Own { account: String, ts: String, text: String },
    Ignore,
}

pub fn parse_event(payload: &Value) -> SlackEvent {
    match payload["type"].as_str() {
        Some("url_verification") => SlackEvent::Challenge(payload["challenge"].as_str().unwrap_or_default().to_string()),
        Some("event_callback") => {
            let ev = &payload["event"];
            let is_dm = ev["type"] == "message" && ev["channel_type"] == "im";
            if !is_dm || ev.get("subtype").is_some() || ev.get("bot_id").is_some() {
                return SlackEvent::Ignore;
            }
            let team = payload["team_id"].as_str().unwrap_or_default();
            let sender = ev["user"].as_str().unwrap_or_default();
            // O dono do token aparece em `authorizations`; mensagens dele mesmo não são respondidas.
            let owner = payload["authorizations"][0]["user_id"].as_str().unwrap_or_default();
            if sender.is_empty() {
                return SlackEvent::Ignore;
            }
            if sender == owner {
                return SlackEvent::Own {
                    account: account_id(team, owner),
                    ts: ev["ts"].as_str().unwrap_or_default().to_string(),
                    text: ev["text"].as_str().unwrap_or_default().to_string(),
                };
            }
            SlackEvent::Message {
                account: account_id(team, owner),
                inbound: Inbound {
                    thread_id: ev["channel"].as_str().unwrap_or_default().to_string(),
                    message_id: ev["client_msg_id"].as_str().or(ev["ts"].as_str()).unwrap_or_default().to_string(),
                    sender_name: sender.to_string(),
                    text: ev["text"].as_str().unwrap_or_default().to_string(),
                    context: json!({ "ts": ev["ts"] }),
                },
            }
        }
        _ => SlackEvent::Ignore,
    }
}

/// Nome legível de quem mandou (users.info), com o id como alternativa.
pub async fn display_name(st: &AppState, creds: &Credentials, user_id: &str) -> String {
    let resp: Option<Value> = async {
        st.http
            .get("https://slack.com/api/users.info")
            .bearer_auth(&creds.access_token)
            .query(&[("user", user_id)])
            .send()
            .await
            .ok()?
            .json()
            .await
            .ok()
    }
    .await;
    resp.and_then(|r| r["user"]["real_name"].as_str().map(String::from)).unwrap_or_else(|| user_id.to_string())
}

pub async fn send(st: &AppState, creds: &Credentials, channel: &str, text: &str) -> AppResult<Option<String>> {
    let resp: Value = st
        .http
        .post("https://slack.com/api/chat.postMessage")
        .bearer_auth(&creds.access_token)
        .json(&json!({ "channel": channel, "text": text }))
        .send()
        .await
        .map_err(|e| anyhow::anyhow!(e))?
        .json()
        .await
        .map_err(|e| anyhow::anyhow!(e))?;
    if resp["ok"] != true {
        return Err(AppError::Other(anyhow::anyhow!("Slack recusou o envio: {}", resp["error"])));
    }
    Ok(resp["ts"].as_str().map(String::from))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_dm_own_and_ignores_bots() {
        let payload = json!({
            "type": "event_callback", "team_id": "T1",
            "authorizations": [{ "user_id": "U_DONO" }],
            "event": { "type": "message", "channel_type": "im", "user": "U_AMIGO", "text": "bora?", "channel": "D1", "ts": "1.2", "client_msg_id": "m1" }
        });
        match parse_event(&payload) {
            SlackEvent::Message { account, inbound } => {
                assert_eq!(account, "T1:U_DONO");
                assert_eq!(inbound.thread_id, "D1");
                assert_eq!(inbound.message_id, "m1");
            }
            other => panic!("esperava mensagem, veio {other:?}"),
        }
        let mut own = payload.clone();
        own["event"]["user"] = json!("U_DONO");
        assert_eq!(parse_event(&own), SlackEvent::Own { account: "T1:U_DONO".into(), ts: "1.2".into(), text: "bora?".into() });
        let mut bot = payload.clone();
        bot["event"]["bot_id"] = json!("B1");
        assert_eq!(parse_event(&bot), SlackEvent::Ignore);
        assert_eq!(parse_event(&json!({"type":"url_verification","challenge":"abc"})), SlackEvent::Challenge("abc".into()));
    }
}
