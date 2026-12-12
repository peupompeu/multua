//! WhatsApp Business Platform (Cloud API). A pessoa conecta um número business; as
//! mensagens chegam no webhook da Meta (`/webhooks/whatsapp`).

use serde_json::{Value, json};

use super::{Credentials, Inbound};
use crate::AppState;
use crate::error::{AppError, AppResult};

pub fn graph_url(path: &str) -> String {
    let version = std::env::var("WHATSAPP_GRAPH_VERSION").unwrap_or_else(|_| "v24.0".into());
    format!("https://graph.facebook.com/{version}/{path}")
}

/// Extrai as mensagens de texto de um payload de webhook: (phone_number_id, mensagem).
pub fn parse_webhook(payload: &Value) -> Vec<(String, Inbound)> {
    let mut out = Vec::new();
    for entry in payload["entry"].as_array().into_iter().flatten() {
        for change in entry["changes"].as_array().into_iter().flatten() {
            let value = &change["value"];
            let phone_id = value["metadata"]["phone_number_id"].as_str().unwrap_or_default().to_string();
            let contact_name = value["contacts"][0]["profile"]["name"].as_str().map(String::from);
            for m in value["messages"].as_array().into_iter().flatten() {
                if m["type"] != "text" {
                    continue;
                }
                let from = m["from"].as_str().unwrap_or_default().to_string();
                out.push((
                    phone_id.clone(),
                    Inbound {
                        thread_id: from.clone(),
                        message_id: m["id"].as_str().unwrap_or_default().to_string(),
                        sender_name: contact_name.clone().unwrap_or_else(|| from.clone()),
                        text: m["text"]["body"].as_str().unwrap_or_default().to_string(),
                        context: json!({ "wamid": m["id"] }),
                    },
                ));
            }
        }
    }
    out
}

/// Confere o número e o token informados pela pessoa antes de salvar.
pub async fn validate(st: &AppState, phone_number_id: &str, token: &str) -> AppResult<String> {
    let resp = st
        .http
        .get(graph_url(phone_number_id))
        .bearer_auth(token)
        .query(&[("fields", "display_phone_number,verified_name")])
        .send()
        .await
        .map_err(|e| anyhow::anyhow!(e))?;
    let ok = resp.status().is_success();
    let body: Value = resp.json().await.unwrap_or(Value::Null);
    if !ok {
        return Err(AppError::BadRequest(format!("a Meta recusou o número ou o token: {}", body["error"]["message"])));
    }
    Ok(body["display_phone_number"].as_str().unwrap_or(phone_number_id).to_string())
}

pub async fn send(st: &AppState, creds: &Credentials, to: &str, text: &str) -> AppResult<Option<String>> {
    let phone_id = creds.extra["phone_number_id"].as_str().ok_or_else(|| AppError::BadRequest("número do WhatsApp ausente".into()))?;
    let resp = st
        .http
        .post(graph_url(&format!("{phone_id}/messages")))
        .bearer_auth(&creds.access_token)
        .json(&json!({ "messaging_product": "whatsapp", "to": to, "type": "text", "text": { "body": text } }))
        .send()
        .await
        .map_err(|e| anyhow::anyhow!(e))?;
    let ok = resp.status().is_success();
    let body: Value = resp.json().await.unwrap_or(Value::Null);
    if !ok {
        return Err(AppError::Other(anyhow::anyhow!("WhatsApp recusou o envio: {}", body["error"]["message"])));
    }
    Ok(body["messages"][0]["id"].as_str().map(String::from))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_text_messages_only() {
        let payload = json!({ "entry": [{ "changes": [{ "value": {
            "metadata": { "phone_number_id": "PN1" },
            "contacts": [{ "profile": { "name": "Ana" } }],
            "messages": [
                { "from": "5511999", "id": "wamid.1", "type": "text", "text": { "body": "oi!" } },
                { "from": "5511999", "id": "wamid.2", "type": "image" }
            ]
        }}]}]});
        let msgs = parse_webhook(&payload);
        assert_eq!(msgs.len(), 1);
        assert_eq!(msgs[0].0, "PN1");
        assert_eq!(msgs[0].1.sender_name, "Ana");
        assert_eq!(msgs[0].1.text, "oi!");
    }
}
