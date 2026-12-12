//! Geração de voz, imagem e vídeo da pessoa: política de consentimento e provedores.
//!
//! Nenhuma mídia sintética da pessoa é gerada sem: (1) identidade verificada,
//! (2) consentimento ativo para aquela modalidade, (3) pedido feito pelo próprio dono do clone.

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Modality {
    Voice,
    Image,
    Video,
}

impl Modality {
    pub fn as_str(self) -> &'static str {
        match self {
            Modality::Voice => "voice",
            Modality::Image => "image",
            Modality::Video => "video",
        }
    }

    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "voice" => Some(Self::Voice),
            "image" => Some(Self::Image),
            "video" => Some(Self::Video),
            _ => None,
        }
    }
}

pub struct PolicyInput<'a> {
    pub identity_status: &'a str,
    pub has_active_consent: bool,
    pub requester_is_owner: bool,
    pub prompt: &'a str,
}

/// Devolve Ok se a geração é permitida, ou a lista de motivos do bloqueio.
pub fn check_policy(input: &PolicyInput) -> Result<(), Vec<String>> {
    let mut reasons = Vec::new();
    if !input.requester_is_owner {
        reasons.push("só o dono do clone pode gerar mídia dele".to_string());
    }
    if input.identity_status != "verified" {
        reasons.push("identidade ainda não verificada".to_string());
    }
    if !input.has_active_consent {
        reasons.push("falta o consentimento para esta modalidade".to_string());
    }
    if input.prompt.trim().is_empty() {
        reasons.push("descreva o que deve ser gerado".to_string());
    }
    if reasons.is_empty() { Ok(()) } else { Err(reasons) }
}

/// Cliente do serviço de inferência open source (inference/): Qwen3-TTS para voz,
/// FLUX.2 klein 4B para imagem, MuseTalk para vídeo. Toda saída já volta marcada
/// como sintética (metadado com o id do clone).
#[derive(Clone)]
pub struct Inference {
    http: reqwest::Client,
    base_url: String,
    token: Option<String>,
}

pub struct Reference {
    pub kind: String,
    pub data: Vec<u8>,
    pub transcript: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct FaceInfo {
    pub embedding: Vec<f32>,
    pub yaw: f32,
    pub size: f32,
}

#[derive(Debug, Deserialize)]
pub struct FaceMatch {
    pub faces: u32,
    #[serde(rename = "match")]
    pub matched: bool,
    pub solo: bool,
    pub distance: Option<f32>,
}

#[derive(Deserialize)]
pub struct Generated {
    pub mime: String,
    pub data_b64: String,
}

impl Inference {
    pub fn from_config(config: &crate::config::Config) -> Option<Self> {
        let base_url = config.inference_url.clone()?;
        let http = reqwest::Client::builder()
            .timeout(std::time::Duration::from_secs(900))
            .build()
            .ok()?;
        Some(Self { http, base_url, token: config.inference_token.clone() })
    }

    pub fn name(&self) -> &'static str {
        "multua-inference"
    }

    /// O que falta de referência para gerar esta modalidade.
    pub fn missing_references(modality: Modality, refs: &[Reference]) -> Option<&'static str> {
        let has = |k: &str| refs.iter().any(|r| r.kind == k);
        match modality {
            Modality::Voice if !has("voice") => Some("envie uma amostra da sua voz"),
            Modality::Image if !has("face") => Some("envie uma foto do seu rosto"),
            Modality::Video if !has("voice") => Some("envie uma amostra da sua voz"),
            Modality::Video if !has("face") => Some("envie uma foto do seu rosto"),
            _ => None,
        }
    }

    pub async fn generate(&self, modality: Modality, prompt: &str, clone_id: &str, refs: &[Reference]) -> anyhow::Result<(String, Vec<u8>)> {
        use base64::Engine;
        let b64 = |d: &[u8]| base64::engine::general_purpose::STANDARD.encode(d);
        let voice = refs.iter().find(|r| r.kind == "voice");
        let faces: Vec<&Reference> = refs.iter().filter(|r| r.kind == "face").take(4).collect();
        let (path, body) = match modality {
            Modality::Voice => {
                let v = voice.ok_or_else(|| anyhow::anyhow!("sem amostra de voz"))?;
                ("/v1/voice", serde_json::json!({
                    "text": prompt, "ref_audio_b64": b64(&v.data), "ref_text": v.transcript, "clone_id": clone_id,
                }))
            }
            Modality::Image => ("/v1/image", serde_json::json!({
                "prompt": prompt,
                "ref_images_b64": faces.iter().map(|f| b64(&f.data)).collect::<Vec<_>>(),
                "clone_id": clone_id,
            })),
            Modality::Video => {
                let v = voice.ok_or_else(|| anyhow::anyhow!("sem amostra de voz"))?;
                let f = faces.first().ok_or_else(|| anyhow::anyhow!("sem foto do rosto"))?;
                ("/v1/video", serde_json::json!({
                    "text": prompt, "ref_audio_b64": b64(&v.data), "ref_text": v.transcript,
                    "face_b64": b64(&f.data), "clone_id": clone_id,
                }))
            }
        };
        let mut req = self.http.post(format!("{}{path}", self.base_url)).json(&body);
        if let Some(t) = &self.token {
            req = req.bearer_auth(t);
        }
        let res = req.send().await?;
        if !res.status().is_success() {
            let status = res.status();
            let text = res.text().await.unwrap_or_default();
            anyhow::bail!("inferência respondeu {status}: {}", text.chars().take(300).collect::<String>());
        }
        let out: Generated = res.json().await?;
        let data = base64::engine::general_purpose::STANDARD.decode(out.data_b64)?;
        Ok((out.mime, data))
    }

    async fn call(&self, path: &str, body: serde_json::Value) -> anyhow::Result<serde_json::Value> {
        let mut req = self.http.post(format!("{}{path}", self.base_url)).json(&body);
        if let Some(t) = &self.token {
            req = req.bearer_auth(t);
        }
        let res = req.send().await?;
        if !res.status().is_success() {
            let status = res.status();
            let text = res.text().await.unwrap_or_default();
            anyhow::bail!("inferência respondeu {status}: {}", text.chars().take(300).collect::<String>());
        }
        Ok(res.json().await?)
    }

    /// Rostos de uma imagem: vetor de 128 dimensões, giro da cabeça e tamanho.
    pub async fn faces(&self, image: &[u8]) -> anyhow::Result<Vec<FaceInfo>> {
        use base64::Engine;
        let v = self
            .call("/v1/face/analyze", serde_json::json!({ "image_b64": base64::engine::general_purpose::STANDARD.encode(image) }))
            .await?;
        Ok(serde_json::from_value(v["faces"].clone())?)
    }

    /// Para cada foto, se a pessoa (vetores do escaneamento) aparece sozinha nela.
    pub async fn match_faces(&self, enrolled: &[Vec<f32>], images: &[&[u8]]) -> anyhow::Result<Vec<FaceMatch>> {
        use base64::Engine;
        let b64: Vec<String> = images.iter().map(|i| base64::engine::general_purpose::STANDARD.encode(i)).collect();
        let v = self
            .call("/v1/face/match", serde_json::json!({ "enrolled": enrolled, "images_b64": b64 }))
            .await?;
        Ok(serde_json::from_value(v["results"].clone())?)
    }

    pub async fn transcribe(&self, audio: &[u8]) -> anyhow::Result<String> {
        use base64::Engine;
        let mut req = self.http.post(format!("{}/v1/transcribe", self.base_url)).json(&serde_json::json!({
            "audio_b64": base64::engine::general_purpose::STANDARD.encode(audio),
            "language": "pt",
        }));
        if let Some(t) = &self.token {
            req = req.bearer_auth(t);
        }
        let v: serde_json::Value = req.send().await?.error_for_status()?.json().await?;
        Ok(v["text"].as_str().unwrap_or_default().to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn blocks_without_verification_or_consent() {
        let r = check_policy(&PolicyInput {
            identity_status: "pending",
            has_active_consent: false,
            requester_is_owner: true,
            prompt: "foto minha na praia",
        });
        assert_eq!(r.unwrap_err().len(), 2);
    }

    #[test]
    fn allows_verified_owner_with_consent() {
        assert!(check_policy(&PolicyInput {
            identity_status: "verified",
            has_active_consent: true,
            requester_is_owner: true,
            prompt: "áudio dizendo bom dia",
        })
        .is_ok());
    }
}
