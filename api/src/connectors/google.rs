//! Google: Gmail (responder emails), Google Chat (mensagens diretas) e Google Meet
//! (aprender com as transcrições das reuniões). Sincronizados por polling.

use base64::Engine;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64URL;
use chrono::{DateTime, Utc};
use serde_json::{Value, json};

use super::pipeline::{context_str, handle_inbound};
use super::{Credentials, Inbound, IntegrationRow, oauth};
use crate::absorb::{self, Item};
use crate::AppState;
use crate::config::OAuthApp;
use crate::error::{AppError, AppResult};

pub const TOKEN_URL: &str = "https://oauth2.googleapis.com/token";
const GMAIL: &str = "https://gmail.googleapis.com/gmail/v1/users/me";
const CHAT: &str = "https://chat.googleapis.com/v1";
const MEET: &str = "https://meet.googleapis.com/v2";

pub fn scopes(channel: &str) -> String {
    let specific = match channel {
        "email" => "https://www.googleapis.com/auth/gmail.modify",
        "google_chat" => "https://www.googleapis.com/auth/chat.messages https://www.googleapis.com/auth/chat.spaces.readonly",
        _ => "https://www.googleapis.com/auth/meetings.space.readonly",
    };
    format!("openid email profile {specific}")
}

pub async fn exchange(st: &AppState, app: &OAuthApp, code: &str, redirect: &str) -> AppResult<(Credentials, String)> {
    let mut creds = oauth::exchange_code(st, TOKEN_URL, app, code, redirect).await?;
    let me: Value = get(st, &creds, "https://openidconnect.googleapis.com/v1/userinfo", &[]).await?;
    let email = me["email"].as_str().unwrap_or_default().to_string();
    creds.extra = json!({ "sub": me["sub"], "email": email, "name": me["name"] });
    Ok((creds, email))
}

async fn get(st: &AppState, creds: &Credentials, url: &str, query: &[(&str, String)]) -> AppResult<Value> {
    let resp = st.http.get(url).bearer_auth(&creds.access_token).query(query).send().await.map_err(|e| anyhow::anyhow!(e))?;
    let status = resp.status();
    let body: Value = resp.json().await.unwrap_or(Value::Null);
    if !status.is_success() {
        return Err(AppError::Other(anyhow::anyhow!("Google respondeu {status}: {}", body["error"]["message"])));
    }
    Ok(body)
}

async fn post(st: &AppState, creds: &Credentials, url: &str, body: &Value) -> AppResult<Value> {
    let resp = st.http.post(url).bearer_auth(&creds.access_token).json(body).send().await.map_err(|e| anyhow::anyhow!(e))?;
    let status = resp.status();
    let out: Value = resp.json().await.unwrap_or(Value::Null);
    if !status.is_success() {
        return Err(AppError::Other(anyhow::anyhow!("Google respondeu {status}: {}", out["error"]["message"])));
    }
    Ok(out)
}

fn since(integ: &IntegrationRow) -> i64 {
    integ.cursor["since"].as_i64().unwrap_or_else(|| Utc::now().timestamp())
}

// ---------- Gmail ----------

/// Email parseado do formato `full` da Gmail API.
#[derive(Debug, PartialEq)]
pub struct ParsedEmail {
    pub from: String,
    pub from_address: String,
    pub subject: String,
    pub message_id_header: String,
    pub body: String,
    /// Newsletters e emails automáticos não recebem resposta.
    pub automated: bool,
}

pub fn parse_gmail_message(msg: &Value) -> ParsedEmail {
    let headers = msg["payload"]["headers"].as_array().cloned().unwrap_or_default();
    let header = |name: &str| {
        headers
            .iter()
            .find(|h| h["name"].as_str().is_some_and(|n| n.eq_ignore_ascii_case(name)))
            .and_then(|h| h["value"].as_str())
            .unwrap_or_default()
            .to_string()
    };
    let from = header("From");
    let from_address = from
        .rsplit_once('<')
        .map(|(_, a)| a.trim_end_matches('>').to_string())
        .unwrap_or_else(|| from.clone());
    let lower = from_address.to_lowercase();
    let automated = !header("List-Unsubscribe").is_empty()
        || header("Precedence").eq_ignore_ascii_case("bulk")
        || !header("Auto-Submitted").is_empty() && !header("Auto-Submitted").eq_ignore_ascii_case("no")
        || lower.contains("noreply")
        || lower.contains("no-reply");
    ParsedEmail {
        from,
        from_address,
        subject: header("Subject"),
        message_id_header: header("Message-ID"),
        body: find_text_part(&msg["payload"]).unwrap_or_else(|| msg["snippet"].as_str().unwrap_or_default().to_string()),
        automated,
    }
}

fn find_text_part(part: &Value) -> Option<String> {
    if part["mimeType"] == "text/plain" {
        let data = part["body"]["data"].as_str()?;
        let bytes = B64URL.decode(data.trim_end_matches('=')).ok()?;
        return Some(String::from_utf8_lossy(&bytes).to_string());
    }
    part["parts"].as_array()?.iter().find_map(find_text_part)
}

/// Remove o histórico citado ("Em ... escreveu:", linhas com ">") do corpo.
pub fn strip_quoted(body: &str) -> String {
    let mut out = Vec::new();
    for line in body.lines() {
        let t = line.trim_start();
        if t.starts_with('>') || (t.starts_with("Em ") && t.ends_with("escreveu:")) || (t.starts_with("On ") && t.ends_with("wrote:")) {
            break;
        }
        out.push(line);
    }
    out.join("\n").trim().to_string()
}

pub async fn gmail_sync(st: &AppState, integ: &IntegrationRow, creds: &Credentials) -> AppResult<usize> {
    let q = format!("in:inbox -from:me after:{}", since(integ));
    let list = get(st, creds, &format!("{GMAIL}/messages"), &[("q", q), ("maxResults", "20".into())]).await?;
    let mut handled = 0;
    for item in list["messages"].as_array().into_iter().flatten().rev() {
        let id = item["id"].as_str().unwrap_or_default();
        let msg = get(st, creds, &format!("{GMAIL}/messages/{id}"), &[("format", "full".into())]).await?;
        let email = parse_gmail_message(&msg);
        if email.automated {
            continue;
        }
        let body: String = strip_quoted(&email.body).chars().take(8000).collect();
        let inbound = Inbound {
            thread_id: msg["threadId"].as_str().unwrap_or_default().to_string(),
            message_id: id.to_string(),
            sender_name: email.from.clone(),
            text: format!("Assunto: {}\n\n{}", email.subject, body),
            context: json!({ "to": email.from_address, "subject": email.subject, "in_reply_to": email.message_id_header }),
        };
        if handle_inbound(st, integ, inbound).await? {
            handled += 1;
        }
    }
    if let Err(e) = gmail_absorb_sent(st, integ, creds).await {
        absorb::mark_run(st, integ.clone_id, "email_sent", 0, Some(e.to_string())).await?;
    }
    Ok(handled)
}

/// Quanto do passado absorver na primeira vez: 6 meses, até 500 emails.
const SENT_BACKFILL_DAYS: i64 = 180;
const SENT_MAX: usize = 500;

/// Cursor próprio dos enviados, gravado na hora (independe do cursor das respostas).
async fn save_cursor(st: &AppState, integ: &IntegrationRow, key: &str, value: i64) -> AppResult<()> {
    sqlx::query("UPDATE integrations SET cursor = cursor || $2 WHERE id = $1")
        .bind(integ.id)
        .bind(json!({ key: value }))
        .execute(&st.db)
        .await?;
    Ok(())
}

/// Emails que a pessoa mandou viram amostras de estilo (sem a parte citada).
pub fn sent_email_item(id: &str, msg: &Value) -> Option<Item> {
    let email = parse_gmail_message(msg);
    let body = strip_quoted(&email.body);
    if body.is_empty() {
        return None;
    }
    let headers = msg["payload"]["headers"].as_array().cloned().unwrap_or_default();
    let to = headers
        .iter()
        .find(|h| h["name"].as_str().is_some_and(|n| n.eq_ignore_ascii_case("To")))
        .and_then(|h| h["value"].as_str())
        .map(String::from);
    let at = msg["internalDate"].as_str().and_then(|d| d.parse::<i64>().ok()).and_then(DateTime::from_timestamp_millis);
    let content = if email.subject.is_empty() { body } else { format!("Assunto: {}\n\n{body}", email.subject) };
    Some(Item { external_id: id.to_string(), content, contact: to, occurred_at: at })
}

/// Absorve os emails enviados: na primeira vez busca os últimos 6 meses, depois só os novos.
pub async fn gmail_absorb_sent(st: &AppState, integ: &IntegrationRow, creds: &Credentials) -> AppResult<usize> {
    if !absorb::is_enabled(st, integ.clone_id, "email_sent").await? {
        return Ok(0);
    }
    let started = Utc::now().timestamp();
    let after = integ.cursor["sent_since"].as_i64().unwrap_or(started - SENT_BACKFILL_DAYS * 86_400);
    let q = format!("in:sent after:{after}");
    let (mut items, mut page): (Vec<Item>, Option<String>) = (Vec::new(), None);
    'pages: loop {
        let mut query = vec![("q", q.clone()), ("maxResults", "100".into())];
        if let Some(p) = &page {
            query.push(("pageToken", p.clone()));
        }
        let list = get(st, creds, &format!("{GMAIL}/messages"), &query).await?;
        for m in list["messages"].as_array().into_iter().flatten() {
            if items.len() >= SENT_MAX {
                break 'pages;
            }
            let id = m["id"].as_str().unwrap_or_default();
            let msg = get(st, creds, &format!("{GMAIL}/messages/{id}"), &[("format", "full".into())]).await?;
            if let Some(it) = sent_email_item(id, &msg) {
                items.push(it);
            }
        }
        match list["nextPageToken"].as_str() {
            Some(p) => page = Some(p.to_string()),
            None => break,
        }
    }
    let added = absorb::store(st, integ.clone_id, "email_sent", "text", items).await?;
    save_cursor(st, integ, "sent_since", started - 60).await?;
    Ok(added)
}

pub fn build_reply_mime(to: &str, subject: &str, in_reply_to: &str, text: &str) -> String {
    let subject = if subject.to_lowercase().starts_with("re:") { subject.to_string() } else { format!("Re: {subject}") };
    let mut mime = format!("To: {to}\r\nSubject: {subject}\r\nContent-Type: text/plain; charset=\"UTF-8\"\r\n");
    if !in_reply_to.is_empty() {
        mime.push_str(&format!("In-Reply-To: {in_reply_to}\r\nReferences: {in_reply_to}\r\n"));
    }
    mime.push_str("\r\n");
    mime.push_str(text);
    mime
}

pub async fn gmail_send(st: &AppState, creds: &Credentials, thread_id: &str, ctx: &Value, text: &str) -> AppResult<Option<String>> {
    let mime = build_reply_mime(context_str(ctx, "to"), context_str(ctx, "subject"), context_str(ctx, "in_reply_to"), text);
    let out = post(st, creds, &format!("{GMAIL}/messages/send"), &json!({ "raw": B64URL.encode(mime), "threadId": thread_id })).await?;
    Ok(out["id"].as_str().map(String::from))
}

// ---------- Google Chat ----------

pub async fn chat_sync(st: &AppState, integ: &IntegrationRow, creds: &Credentials) -> AppResult<usize> {
    let me = format!("users/{}", creds.extra["sub"].as_str().unwrap_or_default());
    let after = DateTime::from_timestamp(since(integ), 0).unwrap_or_else(Utc::now).to_rfc3339();
    let spaces = get(st, creds, &format!("{CHAT}/spaces"), &[("filter", "spaceType = \"DIRECT_MESSAGE\"".into()), ("pageSize", "50".into())]).await?;
    let learn = absorb::is_enabled(st, integ.clone_id, "google_chat_sent").await?;
    let mut own = Vec::new();
    let mut handled = 0;
    for space in spaces["spaces"].as_array().into_iter().flatten() {
        let name = space["name"].as_str().unwrap_or_default();
        let msgs = get(
            st,
            creds,
            &format!("{CHAT}/{name}/messages"),
            &[("filter", format!("createTime > \"{after}\"")), ("orderBy", "createTime asc".into())],
        )
        .await?;
        for m in msgs["messages"].as_array().into_iter().flatten() {
            let sender = m["sender"]["name"].as_str().unwrap_or_default();
            if m["sender"]["type"] == "BOT" {
                continue;
            }
            if sender == me {
                // O que a própria pessoa escreve não é respondido, mas ensina o estilo.
                if learn {
                    own.push(Item {
                        external_id: m["name"].as_str().unwrap_or_default().to_string(),
                        content: m["text"].as_str().unwrap_or_default().to_string(),
                        contact: None,
                        occurred_at: m["createTime"].as_str().and_then(|t| t.parse().ok()),
                    });
                }
                continue;
            }
            let inbound = Inbound {
                thread_id: name.to_string(),
                message_id: m["name"].as_str().unwrap_or_default().to_string(),
                sender_name: m["sender"]["displayName"].as_str().unwrap_or(sender).to_string(),
                text: m["text"].as_str().unwrap_or_default().to_string(),
                context: Value::Null,
            };
            if handle_inbound(st, integ, inbound).await? {
                handled += 1;
            }
        }
    }
    if learn {
        absorb::store(st, integ.clone_id, "google_chat_sent", "text", own).await?;
    }
    Ok(handled)
}

pub async fn chat_send(st: &AppState, creds: &Credentials, space: &str, text: &str) -> AppResult<Option<String>> {
    let out = post(st, creds, &format!("{CHAT}/{space}/messages"), &json!({ "text": text })).await?;
    Ok(out["name"].as_str().map(String::from))
}

// ---------- Google Meet ----------

/// Busca transcrições de reuniões encerradas e guarda as falas da própria pessoa como
/// amostras, para o clone aprender como ela fala. (Participar ao vivo depende do
/// serviço de vídeo e voz em tempo real.)
pub async fn meet_sync(st: &AppState, integ: &IntegrationRow, creds: &Credentials) -> AppResult<usize> {
    let me = format!("users/{}", creds.extra["sub"].as_str().unwrap_or_default());
    let after = DateTime::from_timestamp(since(integ), 0).unwrap_or_else(Utc::now).to_rfc3339();
    let records = get(st, creds, &format!("{MEET}/conferenceRecords"), &[("filter", format!("end_time>\"{after}\""))]).await?;
    if !absorb::is_enabled(st, integ.clone_id, "google_meet").await? {
        return Ok(0);
    }
    let mut items = Vec::new();
    for rec in records["conferenceRecords"].as_array().into_iter().flatten() {
        let rec_name = rec["name"].as_str().unwrap_or_default();
        let participants = get(st, creds, &format!("{MEET}/{rec_name}/participants"), &[]).await?;
        let mine: Vec<String> = participants["participants"]
            .as_array()
            .into_iter()
            .flatten()
            .filter(|p| p["signedinUser"]["user"].as_str() == Some(me.as_str()))
            .filter_map(|p| p["name"].as_str().map(String::from))
            .collect();
        let transcripts = get(st, creds, &format!("{MEET}/{rec_name}/transcripts"), &[]).await?;
        for t in transcripts["transcripts"].as_array().into_iter().flatten() {
            let t_name = t["name"].as_str().unwrap_or_default();
            let entries = get(st, creds, &format!("{MEET}/{t_name}/entries"), &[("pageSize", "1000".into())]).await?;
            let lines: Vec<&str> = entries["transcriptEntries"]
                .as_array()
                .into_iter()
                .flatten()
                .filter(|e| e["participant"].as_str().is_some_and(|p| mine.iter().any(|m| m == p)))
                .filter_map(|e| e["text"].as_str())
                .collect();
            if lines.is_empty() {
                continue;
            }
            items.push(Item {
                external_id: t_name.to_string(),
                content: lines.join("\n"),
                contact: None,
                occurred_at: rec["endTime"].as_str().and_then(|t| t.parse().ok()),
            });
        }
    }
    absorb::store(st, integ.clone_id, "google_meet", "speech", items).await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_gmail_and_flags_newsletters() {
        let body = B64URL.encode("Oi Pedro, topa amanhã?\n\nEm seg, 1 de dez, Pedro escreveu:\n> antigo");
        let msg = json!({ "payload": { "headers": [
            { "name": "From", "value": "Ana Souza <ana@ex.com>" },
            { "name": "Subject", "value": "Café" },
            { "name": "Message-ID", "value": "<abc@mail>" }
        ], "mimeType": "multipart/alternative", "parts": [{ "mimeType": "text/plain", "body": { "data": body } }] }});
        let e = parse_gmail_message(&msg);
        assert_eq!(e.from_address, "ana@ex.com");
        assert!(!e.automated);
        assert_eq!(strip_quoted(&e.body), "Oi Pedro, topa amanhã?");

        let mut news = msg.clone();
        news["payload"]["headers"].as_array_mut().unwrap().push(json!({ "name": "List-Unsubscribe", "value": "<x>" }));
        assert!(parse_gmail_message(&news).automated);
    }

    #[test]
    fn reply_mime_threads_correctly() {
        let m = build_reply_mime("ana@ex.com", "Café", "<abc@mail>", "Topo!");
        assert!(m.contains("Subject: Re: Café\r\n"));
        assert!(m.contains("In-Reply-To: <abc@mail>"));
        assert!(m.ends_with("\r\n\r\nTopo!"));
        assert!(build_reply_mime("a", "RE: x", "", "y").contains("Subject: RE: x"));
    }

    #[test]
    fn sent_email_becomes_sample_without_quote() {
        let body = B64URL.encode("Fechado, te mando amanhã.\n\nEm seg, 1 de dez, Bia escreveu:\n> pode mandar?");
        let msg = json!({
            "internalDate": "1765000000000",
            "payload": { "mimeType": "text/plain", "body": { "data": body },
                "headers": [{ "name": "Subject", "value": "Re: proposta" }, { "name": "To", "value": "Bia <bia@x.com>" }] }
        });
        let it = sent_email_item("g1", &msg).expect("amostra");
        assert_eq!(it.content, "Assunto: Re: proposta\n\nFechado, te mando amanhã.");
        assert_eq!(it.contact.as_deref(), Some("Bia <bia@x.com>"));
        assert!(it.occurred_at.is_some());
    }
}
