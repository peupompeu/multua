//! Microsoft Teams via Microsoft Graph (permissões delegadas da própria pessoa).

use chrono::{DateTime, Utc};
use serde_json::{Value, json};

use super::pipeline::handle_inbound;
use super::{Credentials, Inbound, IntegrationRow, oauth, strip_html};
use crate::absorb::{self, Item};
use crate::AppState;
use crate::config::OAuthApp;
use crate::error::{AppError, AppResult};

/// Mail.Read: só para ler a pasta de enviados e aprender o estilo dos emails.
pub const SCOPES: &str = "offline_access User.Read Chat.ReadWrite Mail.Read";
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

/// Mensagens da própria pessoa num chat: não são respondidas, mas ensinam o estilo.
pub fn own_messages(messages: &Value, me: &str, after: DateTime<Utc>) -> Vec<Item> {
    messages["value"]
        .as_array()
        .into_iter()
        .flatten()
        .filter(|m| m["messageType"] == "message" && m["from"]["user"]["id"].as_str() == Some(me))
        .filter_map(|m| {
            let created: DateTime<Utc> = m["createdDateTime"].as_str()?.parse().ok()?;
            (created > after).then(|| Item {
                external_id: m["id"].as_str().unwrap_or_default().to_string(),
                content: strip_html(m["body"]["content"].as_str().unwrap_or_default()),
                contact: None,
                occurred_at: Some(created),
            })
        })
        .collect()
}

/// Um email da pasta de enviados do Outlook como amostra.
pub fn sent_mail_item(m: &Value) -> Option<Item> {
    let raw = m["body"]["content"].as_str().unwrap_or_default();
    let text = if m["body"]["contentType"] == "html" { strip_html(raw) } else { raw.to_string() };
    let body = super::google::strip_quoted(&text);
    if body.is_empty() {
        return None;
    }
    let subject = m["subject"].as_str().unwrap_or_default();
    let to = m["toRecipients"][0]["emailAddress"]["address"].as_str().map(String::from);
    Some(Item {
        external_id: m["id"].as_str()?.to_string(),
        content: if subject.is_empty() { body } else { format!("Assunto: {subject}\n\n{body}") },
        contact: to,
        occurred_at: m["sentDateTime"].as_str().and_then(|t| t.parse().ok()),
    })
}

/// Pasta de enviados: 6 meses na primeira vez (até 500), depois só os novos.
async fn absorb_sent_mail(st: &AppState, integ: &IntegrationRow, creds: &Credentials) -> AppResult<usize> {
    if !absorb::is_enabled(st, integ.clone_id, "outlook_sent").await? {
        return Ok(0);
    }
    let started = Utc::now();
    let after = integ.cursor["sent_since"]
        .as_i64()
        .and_then(|t| DateTime::from_timestamp(t, 0))
        .unwrap_or(started - chrono::Duration::days(180));
    let mut url = format!("{GRAPH}/me/mailFolders/sentitems/messages");
    let mut query = vec![
        ("$filter", format!("sentDateTime ge {}", after.to_rfc3339_opts(chrono::SecondsFormat::Secs, true))),
        ("$select", "id,subject,body,toRecipients,sentDateTime".into()),
        ("$top", "50".into()),
    ];
    let mut items = Vec::new();
    while items.len() < 500 {
        let page = get(st, creds, &url, &query).await?;
        items.extend(page["value"].as_array().into_iter().flatten().filter_map(sent_mail_item));
        match page["@odata.nextLink"].as_str() {
            Some(next) => {
                url = next.to_string();
                query.clear();
            }
            None => break,
        }
    }
    items.truncate(500);
    let added = absorb::store(st, integ.clone_id, "outlook_sent", "text", items).await?;
    sqlx::query("UPDATE integrations SET cursor = cursor || $2 WHERE id = $1")
        .bind(integ.id)
        .bind(json!({ "sent_since": started.timestamp() - 60 }))
        .execute(&st.db)
        .await?;
    Ok(added)
}

pub async fn sync(st: &AppState, integ: &IntegrationRow, creds: &Credentials) -> AppResult<usize> {
    let me = creds.extra["user_id"].as_str().unwrap_or_default().to_string();
    let after = DateTime::from_timestamp(integ.cursor["since"].as_i64().unwrap_or(0), 0).unwrap_or_else(Utc::now);
    let chats = get(st, creds, &format!("{GRAPH}/me/chats"), &[("$top", "20".into()), ("$expand", "lastMessagePreview".into())]).await?;
    let learn = absorb::is_enabled(st, integ.clone_id, "teams_sent").await?;
    let mut own = Vec::new();
    let mut handled = 0;
    for chat in chats["value"].as_array().into_iter().flatten() {
        let last: Option<DateTime<Utc>> = chat["lastMessagePreview"]["createdDateTime"].as_str().and_then(|s| s.parse().ok());
        if last.is_none_or(|l| l <= after) {
            continue;
        }
        let chat_id = chat["id"].as_str().unwrap_or_default();
        let msgs = get(st, creds, &format!("{GRAPH}/chats/{chat_id}/messages"), &[("$top", "20".into())]).await?;
        if learn {
            own.extend(own_messages(&msgs, &me, after));
        }
        for mut inbound in new_messages_from_others(&msgs, &me, after) {
            if inbound.thread_id.is_empty() {
                inbound.thread_id = chat_id.to_string();
            }
            if handle_inbound(st, integ, inbound).await? {
                handled += 1;
            }
        }
    }
    if learn {
        absorb::store(st, integ.clone_id, "teams_sent", "text", own).await?;
    }
    if let Err(e) = absorb_sent_mail(st, integ, creds).await {
        // Contas conectadas antes do Mail.Read não têm a permissão: fica o aviso na fonte.
        absorb::mark_run(st, integ.clone_id, "outlook_sent", 0, Some(e.to_string())).await?;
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

    #[test]
    fn keeps_only_own_teams_messages_and_sent_mail() {
        let after: DateTime<Utc> = "2026-01-01T00:00:00Z".parse().unwrap();
        let msgs = json!({ "value": [
            { "id": "1", "messageType": "message", "createdDateTime": "2026-02-01T10:00:00Z", "from": { "user": { "id": "eu" } }, "body": { "content": "<p>Bora!</p>" } },
            { "id": "2", "messageType": "message", "createdDateTime": "2026-02-01T10:01:00Z", "from": { "user": { "id": "outro" } }, "body": { "content": "oi" } },
            { "id": "3", "messageType": "message", "createdDateTime": "2025-12-01T10:00:00Z", "from": { "user": { "id": "eu" } }, "body": { "content": "velha" } }
        ]});
        let own = own_messages(&msgs, "eu", after);
        assert_eq!(own.len(), 1);
        assert_eq!(own[0].content, "Bora!");
        let mail = json!({ "id": "m1", "subject": "Oi", "sentDateTime": "2026-02-01T10:00:00Z",
            "body": { "contentType": "html", "content": "<div>Pode ser às 15h.</div>" },
            "toRecipients": [{ "emailAddress": { "address": "a@b.com" } }] });
        let it = sent_mail_item(&mail).unwrap();
        assert_eq!(it.content, "Assunto: Oi\n\nPode ser às 15h.");
        assert_eq!(it.contact.as_deref(), Some("a@b.com"));
    }
}
