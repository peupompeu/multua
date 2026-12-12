//! Microsoft Teams via Microsoft Graph (permissões delegadas da própria pessoa).

use chrono::{DateTime, Utc};
use serde_json::{Value, json};

use super::pipeline::handle_inbound;
use super::{Credentials, Inbound, IntegrationRow, oauth, strip_html};
use crate::AppState;
use crate::config::OAuthApp;
use crate::error::{AppError, AppResult};

pub const SCOPES: &str = "offline_access User.Read Chat.ReadWrite";
const GRAPH: &str = "https://graph.microsoft.com/v1.0";

pub fn token_url(tenant: &str) -> String {
    format!("https://login.microsoftonline.com/{tenant}/oauth2/v2.0/token")
}

pub async fn exchange(st: &AppState, app: &OAuthApp, code: &str, redirect: &str) -> AppResult<(Credentials, String)> {
    let mut creds = oauth::exchange_code(st, &token_url(&st.config.microsoft_tenant), app, code, redirect).await?;
    let me = get(st, &creds, &format!("{GRAPH}/me"), &[]).await?;
    let id = me["id"].as_str().unwrap_or_default().to_string();
    creds.extra = json!({ "user_id": id, "name": me["displayName"] });
    Ok((creds, id))
}

async fn get(st: &AppState, creds: &Credentials, url: &str, query: &[(&str, String)]) -> AppResult<Value> {
    let resp = st.http.get(url).bearer_auth(&creds.access_token).query(query).send().await.map_err(|e| anyhow::anyhow!(e))?;
    let status = resp.status();
    let body: Value = resp.json().await.unwrap_or(Value::Null);
    if !status.is_success() {
        return Err(AppError::Other(anyhow::anyhow!("Graph respondeu {status}: {}", body["error"]["message"])));
    }
    Ok(body)
}

/// Mensagens novas de outras pessoas em um chat, em ordem cronológica.
pub fn new_messages_from_others(messages: &Value, me: &str, after: DateTime<Utc>) -> Vec<Inbound> {
    let mut out: Vec<(DateTime<Utc>, Inbound)> = messages["value"]
        .as_array()
        .into_iter()
        .flatten()
        .filter(|m| m["messageType"] == "message")
        .filter(|m| m["from"]["user"]["id"].as_str().is_some_and(|id| id != me))
        .filter_map(|m| {
            let created: DateTime<Utc> = m["createdDateTime"].as_str()?.parse().ok()?;
            (created > after).then(|| {
                (
                    created,
                    Inbound {
                        thread_id: m["chatId"].as_str().unwrap_or_default().to_string(),
                        message_id: m["id"].as_str().unwrap_or_default().to_string(),
                        sender_name: m["from"]["user"]["displayName"].as_str().unwrap_or("Teams").to_string(),
                        text: strip_html(m["body"]["content"].as_str().unwrap_or_default()),
                        context: Value::Null,
                    },
                )
            })
        })
        .collect();
    out.sort_by_key(|(t, _)| *t);
    out.into_iter().map(|(_, m)| m).collect()
}

pub async fn sync(st: &AppState, integ: &IntegrationRow, creds: &Credentials) -> AppResult<usize> {
    let me = creds.extra["user_id"].as_str().unwrap_or_default().to_string();
    let after = DateTime::from_timestamp(integ.cursor["since"].as_i64().unwrap_or(0), 0).unwrap_or_else(Utc::now);
    let chats = get(st, creds, &format!("{GRAPH}/me/chats"), &[("$top", "20".into()), ("$expand", "lastMessagePreview".into())]).await?;
    let mut handled = 0;
    for chat in chats["value"].as_array().into_iter().flatten() {
        let last: Option<DateTime<Utc>> = chat["lastMessagePreview"]["createdDateTime"].as_str().and_then(|s| s.parse().ok());
        if last.is_none_or(|l| l <= after) {
            continue;
        }
        let chat_id = chat["id"].as_str().unwrap_or_default();
        let msgs = get(st, creds, &format!("{GRAPH}/chats/{chat_id}/messages"), &[("$top", "20".into())]).await?;
        for mut inbound in new_messages_from_others(&msgs, &me, after) {
            if inbound.thread_id.is_empty() {
                inbound.thread_id = chat_id.to_string();
            }
            if handle_inbound(st, integ, inbound).await? {
                handled += 1;
            }
        }
    }
    Ok(handled)
}

pub async fn send(st: &AppState, creds: &Credentials, chat_id: &str, text: &str) -> AppResult<Option<String>> {
    let resp = st
        .http
        .post(format!("{GRAPH}/chats/{chat_id}/messages"))
        .bearer_auth(&creds.access_token)
        .json(&json!({ "body": { "contentType": "text", "content": text } }))
        .send()
        .await
        .map_err(|e| anyhow::anyhow!(e))?;
    let status = resp.status();
    let body: Value = resp.json().await.unwrap_or(Value::Null);
    if !status.is_success() {
        return Err(AppError::Other(anyhow::anyhow!("Teams recusou o envio: {}", body["error"]["message"])));
    }
    Ok(body["id"].as_str().map(String::from))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn filters_and_orders_teams_messages() {
        let msgs = json!({ "value": [
            { "id": "3", "chatId": "c", "messageType": "message", "createdDateTime": "2026-12-12T10:03:00Z",
              "from": { "user": { "id": "eu", "displayName": "Eu" } }, "body": { "content": "minha" } },
            { "id": "2", "chatId": "c", "messageType": "message", "createdDateTime": "2026-12-12T10:02:00Z",
              "from": { "user": { "id": "ana", "displayName": "Ana" } }, "body": { "content": "<p>segunda</p>" } },
            { "id": "1", "chatId": "c", "messageType": "message", "createdDateTime": "2026-12-12T10:01:00Z",
              "from": { "user": { "id": "ana", "displayName": "Ana" } }, "body": { "content": "primeira" } },
            { "id": "0", "chatId": "c", "messageType": "systemEventMessage", "createdDateTime": "2026-12-12T10:04:00Z", "from": null, "body": {} }
        ]});
        let after: DateTime<Utc> = "2026-12-12T10:00:30Z".parse().unwrap();
        let out = new_messages_from_others(&msgs, "eu", after);
        assert_eq!(out.iter().map(|m| m.text.as_str()).collect::<Vec<_>>(), ["primeira", "segunda"]);
    }
}
