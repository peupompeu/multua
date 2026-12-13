//! Cliente HTTP da API do Claude (não há SDK oficial em Rust, então usamos a API REST).
//!
//! Padrões: modelo `claude-opus-5-5`, API version `2026-10-21`, pensamento adaptativo
//! (padrão do modelo) e fallback no servidor em caso de recusa (`fallbacks: "default"`).

use futures::{Stream, StreamExt};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::config::Config;
use crate::error::{AppError, AppResult};
use crate::sse::SseParser;

const API_VERSION: &str = "2026-10-21";
const FALLBACK_BETA: &str = "server-side-fallback-2026-07-01";

#[derive(Clone)]
pub struct ClaudeClient {
    http: reqwest::Client,
    api_key: Option<String>,
    base_url: String,
    pub model: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ChatTurn {
    /// "user" ou "assistant"
    pub role: String,
    pub content: String,
}

impl ClaudeClient {
    pub fn new(config: &Config) -> Self {
        Self {
            http: reqwest::Client::new(),
            api_key: config.anthropic_api_key.clone(),
            base_url: config.anthropic_base_url.trim_end_matches('/').to_string(),
            model: config.claude_model.clone(),
        }
    }

    fn request(&self, body: &Value) -> AppResult<reqwest::RequestBuilder> {
        let key = self
            .api_key
            .as_ref()
            .ok_or_else(|| AppError::Unavailable("Claude não configurado (defina ANTHROPIC_API_KEY)".into()))?;
        Ok(self
            .http
            .post(format!("{}/v1/messages", self.base_url))
            .header("x-api-key", key)
            .header("anthropic-version", API_VERSION)
            .header("anthropic-beta", FALLBACK_BETA)
            .json(body))
    }

    /// Chamada única que devolve JSON validado contra `schema` (structured outputs).
    pub async fn complete_json(&self, system: &str, user: &str, schema: Value, effort: &str) -> AppResult<Value> {
        let body = json!({
            "model": self.model,
            "max_tokens": 16000,
            "system": system,
            "fallbacks": "default",
            "output_config": {
                "effort": effort,
                "format": { "type": "json_schema", "schema": schema }
            },
            "messages": [{ "role": "user", "content": user }],
        });
        let resp = self.request(&body)?.send().await.map_err(|e| anyhow::anyhow!(e))?;
        let status = resp.status();
        let payload: Value = resp.json().await.map_err(|e| anyhow::anyhow!(e))?;
        if !status.is_success() {
            return Err(AppError::Other(anyhow::anyhow!("Claude respondeu {status}: {payload}")));
        }
        if payload["stop_reason"] == "refusal" {
            return Err(AppError::BadRequest("o modelo recusou este pedido".into()));
        }
        let text = extract_text(&payload);
        serde_json::from_str(&text).map_err(|e| AppError::Other(anyhow::anyhow!("JSON inválido do modelo: {e}")))
    }

    /// Resposta completa, sem streaming (usada nos canais).
    pub async fn complete_text(&self, system: &str, turns: &[ChatTurn]) -> AppResult<String> {
        let body = json!({
            "model": self.model,
            "max_tokens": 16000,
            "system": system,
            "fallbacks": "default",
            "output_config": { "effort": "medium" },
            "messages": turns,
        });
        let resp = self.request(&body)?.send().await.map_err(|e| anyhow::anyhow!(e))?;
        let status = resp.status();
        let payload: Value = resp.json().await.map_err(|e| anyhow::anyhow!(e))?;
        if !status.is_success() {
            return Err(AppError::Other(anyhow::anyhow!("Claude respondeu {status}: {payload}")));
        }
        if payload["stop_reason"] == "refusal" {
            return Err(AppError::BadRequest("o modelo recusou responder".into()));
        }
        Ok(extract_text(&payload))
    }

    /// Conversa em streaming: devolve os pedaços de texto à medida que chegam.
    pub async fn stream_chat(
        &self,
        system: &str,
        turns: &[ChatTurn],
    ) -> AppResult<impl Stream<Item = AppResult<String>> + Send + use<>> {
        let body = json!({
            "model": self.model,
            "max_tokens": 64000,
            "stream": true,
            "system": system,
            "fallbacks": "default",
            "output_config": { "effort": "medium" },
            "messages": turns,
        });
        let resp = self.request(&body)?.send().await.map_err(|e| anyhow::anyhow!(e))?;
        if !resp.status().is_success() {
            let status = resp.status();
            let text = resp.text().await.unwrap_or_default();
            return Err(AppError::Other(anyhow::anyhow!("Claude respondeu {status}: {text}")));
        }
        let mut bytes = resp.bytes_stream();
        Ok(async_stream::stream! {
            let mut parser = SseParser::default();
            while let Some(chunk) = bytes.next().await {
                let chunk = match chunk {
                    Ok(c) => c,
                    Err(e) => { yield Err(AppError::Other(anyhow::anyhow!(e))); break; }
                };
                for ev in parser.push(&String::from_utf8_lossy(&chunk)) {
                    match parse_stream_event(&ev.data) {
                        StreamPiece::Text(t) => yield Ok(t),
                        StreamPiece::Refusal => {
                            yield Err(AppError::BadRequest("o modelo recusou responder".into()));
                        }
                        StreamPiece::Error(msg) => {
                            yield Err(AppError::Other(anyhow::anyhow!(msg)));
                        }
                        StreamPiece::Ignore => {}
                    }
                }
            }
        })
    }
}

/// Junta os blocos de texto da resposta (ignora blocos de pensamento e de fallback).
pub fn extract_text(payload: &Value) -> String {
    payload["content"]
        .as_array()
        .map(|blocks| {
            blocks
                .iter()
                .filter(|b| b["type"] == "text")
                .filter_map(|b| b["text"].as_str())
                .collect::<Vec<_>>()
                .join("")
        })
        .unwrap_or_default()
}

#[derive(Debug, PartialEq)]
pub enum StreamPiece {
    Text(String),
    Refusal,
    Error(String),
    Ignore,
}

pub fn parse_stream_event(data: &str) -> StreamPiece {
    let Ok(v) = serde_json::from_str::<Value>(data) else { return StreamPiece::Ignore };
    match v["type"].as_str() {
        Some("content_block_delta") if v["delta"]["type"] == "text_delta" => {
            StreamPiece::Text(v["delta"]["text"].as_str().unwrap_or_default().to_string())
        }
        Some("message_delta") if v["delta"]["stop_reason"] == "refusal" => StreamPiece::Refusal,
        Some("error") => StreamPiece::Error(v["error"]["message"].as_str().unwrap_or("erro no stream").to_string()),
        _ => StreamPiece::Ignore,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn text_deltas_and_refusals() {
        assert_eq!(
            parse_stream_event(r#"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Oi"}}"#),
            StreamPiece::Text("Oi".into())
        );
        assert_eq!(
            parse_stream_event(r#"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"x"}}"#),
            StreamPiece::Ignore
        );
        assert_eq!(
            parse_stream_event(r#"{"type":"message_delta","delta":{"stop_reason":"refusal"}}"#),
            StreamPiece::Refusal
        );
    }

    #[test]
    fn extract_text_skips_other_blocks() {
        let v = json!({"content":[{"type":"thinking","thinking":""},{"type":"text","text":"{\"a\":1}"}]});
        assert_eq!(extract_text(&v), "{\"a\":1}");
    }
}
