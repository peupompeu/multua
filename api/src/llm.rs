//! Modelo de texto plugável. Padrão: modelo aberto (Qwen4 no servidor, Qwen 3.5 9B no Mac) servido por qualquer
//! servidor compatível com a API da OpenAI (vLLM na nossa GPU, MLX ou Ollama no Mac).
//! Claude fica como opção (`LLM_PROVIDER=claude`).

use futures::{Stream, StreamExt};
use serde_json::{Value, json};

use crate::claude::{ChatTurn, ClaudeClient};
use crate::config::Config;
use crate::error::{AppError, AppResult};
use crate::sse::SseParser;

#[derive(Clone)]
pub enum Llm {
    OpenAi(OpenAiCompat),
    Claude(ClaudeClient),
}

#[derive(Clone)]
pub struct OpenAiCompat {
    http: reqwest::Client,
    base_url: String,
    api_key: Option<String>,
    pub model: String,
    /// Vertex AI (modelos abertos gerenciados, pagos por token): a URL termina em
    /// `/endpoints/openapi` e a autenticação é o token da conta de serviço do Cloud Run.
    vertex: Option<VertexAuth>,
}

/// Token OAuth da conta de serviço, lido do servidor de metadados e guardado até perto de expirar.
#[derive(Clone, Default)]
pub struct VertexAuth {
    cached: std::sync::Arc<tokio::sync::Mutex<Option<(String, std::time::Instant)>>>,
}

impl VertexAuth {
    const METADATA: &'static str =
        "http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token";

    async fn token(&self, http: &reqwest::Client) -> AppResult<String> {
        let mut guard = self.cached.lock().await;
        if let Some((t, until)) = guard.as_ref()
            && std::time::Instant::now() < *until
        {
            return Ok(t.clone());
        }
        let v: Value = http
            .get(Self::METADATA)
            .header("Metadata-Flavor", "Google")
            .send()
            .await
            .and_then(|r| r.error_for_status())
            .map_err(|e| AppError::Unavailable(format!("sem token do Google para o Vertex: {e}")))?
            .json()
            .await
            .map_err(|e| anyhow::anyhow!(e))?;
        let token = v["access_token"].as_str().unwrap_or_default().to_string();
        let ttl = v["expires_in"].as_u64().unwrap_or(300).saturating_sub(120);
        *guard = Some((token.clone(), std::time::Instant::now() + std::time::Duration::from_secs(ttl)));
        Ok(token)
    }
}

/// A URL é do Vertex AI (endpoint compatível com a OpenAI)?
pub fn is_vertex(base_url: &str) -> bool {
    base_url.contains("aiplatform.googleapis.com")
}

impl Llm {
    pub fn from_config(config: &Config) -> Self {
        match config.llm_provider.as_str() {
            "claude" => Llm::Claude(ClaudeClient::new(config)),
            _ => Llm::OpenAi(OpenAiCompat {
                http: reqwest::Client::new(),
                base_url: config.llm_base_url.trim_end_matches('/').to_string(),
                api_key: config.llm_api_key.clone(),
                model: config.llm_model.clone(),
                vertex: is_vertex(&config.llm_base_url).then(VertexAuth::default),
            }),
        }
    }

    pub fn describe(&self) -> Value {
        match self {
            Llm::OpenAi(o) => json!({
                "provider": if o.vertex.is_some() { "vertex" } else { "open_source" },
                "model": o.model,
            }),
            Llm::Claude(c) => json!({ "provider": "claude", "model": c.model }),
        }
    }

    pub async fn complete_json(&self, system: &str, user: &str, schema: Value) -> AppResult<Value> {
        match self {
            Llm::Claude(c) => c.complete_json(system, user, schema, "high").await,
            Llm::OpenAi(o) => {
                let body = json!({
                    "model": o.model,
                    "messages": [{ "role": "system", "content": system }, { "role": "user", "content": user }],
                    "response_format": { "type": "json_schema", "json_schema": { "name": "persona", "schema": schema, "strict": true } },
                    "chat_template_kwargs": { "enable_thinking": false },
                });
                let text = o.complete(body).await?;
                let cleaned = strip_think(&text);
                let start = cleaned.find('{').unwrap_or(0);
                let end = cleaned.rfind('}').map(|i| i + 1).unwrap_or(cleaned.len());
                serde_json::from_str(&cleaned[start..end])
                    .map_err(|e| AppError::Other(anyhow::anyhow!("JSON inválido do modelo: {e}")))
            }
        }
    }

    pub async fn complete_text(&self, system: &str, turns: &[ChatTurn]) -> AppResult<String> {
        match self {
            Llm::Claude(c) => c.complete_text(system, turns).await,
            Llm::OpenAi(o) => {
                let body = json!({
                    "model": o.model,
                    "messages": openai_messages(system, turns),
                    "chat_template_kwargs": { "enable_thinking": false },
                });
                Ok(strip_think(&o.complete(body).await?).trim().to_string())
            }
        }
    }

    pub async fn stream_chat(
        &self,
        system: &str,
        turns: &[ChatTurn],
    ) -> AppResult<std::pin::Pin<Box<dyn Stream<Item = AppResult<String>> + Send>>> {
        match self {
            Llm::Claude(c) => Ok(Box::pin(c.stream_chat(system, turns).await?)),
            Llm::OpenAi(o) => Ok(Box::pin(o.stream(system, turns).await?)),
        }
    }
}

fn openai_messages(system: &str, turns: &[ChatTurn]) -> Vec<Value> {
    let mut msgs = vec![json!({ "role": "system", "content": system })];
    msgs.extend(turns.iter().map(|t| json!({ "role": t.role, "content": t.content })));
    msgs
}

impl OpenAiCompat {
    async fn post(&self, body: &Value) -> AppResult<reqwest::RequestBuilder> {
        let Some(vertex) = &self.vertex else {
            let mut req = self.http.post(format!("{}/v1/chat/completions", self.base_url)).json(body);
            if let Some(k) = &self.api_key {
                req = req.bearer_auth(k);
            }
            return Ok(req);
        };
        // O Vertex não conhece chat_template_kwargs (é coisa do vLLM).
        let mut body = body.clone();
        if let Some(o) = body.as_object_mut() {
            o.remove("chat_template_kwargs");
        }
        let token = vertex.token(&self.http).await?;
        Ok(self.http.post(format!("{}/chat/completions", self.base_url)).bearer_auth(token).json(&body))
    }

    async fn complete(&self, body: Value) -> AppResult<String> {
        let resp = self
            .post(&body)
            .await?
            .send()
            .await
            .map_err(|e| AppError::Unavailable(format!("modelo de texto indisponível: {e}")))?;
        let status = resp.status();
        let payload: Value = resp.json().await.map_err(|e| anyhow::anyhow!(e))?;
        if !status.is_success() {
            return Err(AppError::Other(anyhow::anyhow!("modelo respondeu {status}: {payload}")));
        }
        Ok(payload["choices"][0]["message"]["content"].as_str().unwrap_or_default().to_string())
    }

    async fn stream(&self, system: &str, turns: &[ChatTurn]) -> AppResult<impl Stream<Item = AppResult<String>> + Send + use<>> {
        let body = json!({
            "model": self.model,
            "stream": true,
            "messages": openai_messages(system, turns),
            "chat_template_kwargs": { "enable_thinking": false },
        });
        let resp = self
            .post(&body)
            .await?
            .send()
            .await
            .map_err(|e| AppError::Unavailable(format!("modelo de texto indisponível: {e}")))?;
        if !resp.status().is_success() {
            let status = resp.status();
            let text = resp.text().await.unwrap_or_default();
            return Err(AppError::Other(anyhow::anyhow!("modelo respondeu {status}: {text}")));
        }
        let mut bytes = resp.bytes_stream();
        Ok(async_stream::stream! {
            let mut parser = SseParser::default();
            let mut think = ThinkFilter::default();
            while let Some(chunk) = bytes.next().await {
                let chunk = match chunk {
                    Ok(c) => c,
                    Err(e) => { yield Err(AppError::Other(anyhow::anyhow!(e))); break; }
                };
                for ev in parser.push(&String::from_utf8_lossy(&chunk)) {
                    if ev.data.trim() == "[DONE]" { continue; }
                    let Ok(v) = serde_json::from_str::<Value>(&ev.data) else { continue };
                    if let Some(t) = v["choices"][0]["delta"]["content"].as_str() {
                        let visible = think.push(t);
                        if !visible.is_empty() { yield Ok(visible); }
                    }
                }
            }
        })
    }
}

/// Remove blocos `<think>...</think>` que modelos com raciocínio podem emitir.
pub fn strip_think(s: &str) -> String {
    let mut f = ThinkFilter::default();
    f.push(s)
}

/// Filtro incremental de `<think>...</think>` para respostas em streaming.
#[derive(Default)]
pub struct ThinkFilter {
    inside: bool,
    pending: String,
}

impl ThinkFilter {
    pub fn push(&mut self, chunk: &str) -> String {
        self.pending.push_str(chunk);
        let mut out = String::new();
        loop {
            let tag = if self.inside { "</think>" } else { "<think>" };
            if let Some(i) = self.pending.find(tag) {
                if !self.inside {
                    out.push_str(&self.pending[..i]);
                }
                self.pending.drain(..i + tag.len());
                self.inside = !self.inside;
                continue;
            }
            // Guarda um possível começo de tag cortado no fim do pedaço.
            let keep = (1..tag.len()).rev().find(|&n| self.pending.ends_with(&tag[..n])).unwrap_or(0);
            let cut = self.pending.len() - keep;
            if !self.inside {
                out.push_str(&self.pending[..cut]);
            }
            self.pending.drain(..cut);
            break;
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn strips_think_blocks_across_chunks() {
        let mut f = ThinkFilter::default();
        let mut out = String::new();
        for c in ["Oi <thi", "nk>pensando", "...</th", "ink> tudo", " bem?"] {
            out.push_str(&f.push(c));
        }
        assert_eq!(out, "Oi  tudo bem?");
        assert_eq!(strip_think("<think>x</think>{\"a\":1}"), "{\"a\":1}");
    }
}
