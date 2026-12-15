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
    Handwriting,
}

impl Modality {
    pub fn as_str(self) -> &'static str {
        match self {
            Modality::Voice => "voice",
            Modality::Image => "image",
            Modality::Video => "video",
            Modality::Handwriting => "handwriting",
        }
    }

    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "voice" => Some(Self::Voice),
            "image" => Some(Self::Image),
            "video" => Some(Self::Video),
            "handwriting" => Some(Self::Handwriting),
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

/// Texto que é só o nome da pessoa (ou "assinatura") não é escrito à mão: o clone de
/// letra não reproduz assinaturas.
pub fn looks_like_signature(prompt: &str, names: &[&str]) -> bool {
    let norm = |s: &str| -> Vec<String> {
        s.to_lowercase()
            .split(|c: char| !c.is_alphanumeric())
            .filter(|w| !w.is_empty())
            .map(String::from)
            .collect()
    };
    let words = norm(prompt);
    if words.iter().any(|w| w == "assinatura" || w == "rubrica" || w == "signature") {
        return true;
    }
    let name_words: Vec<String> = names.iter().flat_map(|n| norm(n)).filter(|w| w.len() > 1).collect();
    !words.is_empty()
        && words.len() <= 6
        && words.iter().filter(|w| w.len() > 2).all(|w| name_words.contains(w))
        && words.iter().any(|w| name_words.contains(w))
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
    pub meta: serde_json::Value,
}

/// Resultado de uma geração: arquivo e, na letra à mão, o relatório.
pub struct Output {
    pub mime: String,
    pub data: Vec<u8>,
    pub report: Option<serde_json::Value>,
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
            Modality::Handwriting if !has("handwriting") => Some("envie a foto de uma página escrita por você, com o texto dela"),
            _ => None,
        }
    }

    pub async fn generate(
        &self,
        modality: Modality,
        prompt: &str,
        clone_id: &str,
        refs: &[Reference],
        options: &serde_json::Value,
        voice_owner: Option<&str>,
    ) -> anyhow::Result<Output> {
        use base64::Engine;
        let b64 = |d: &[u8]| base64::engine::general_purpose::STANDARD.encode(d);
        let voice = refs.iter().find(|r| r.kind == "voice");
        let faces: Vec<&Reference> = refs.iter().filter(|r| r.kind == "face").take(4).collect();
        let (path, body) = match modality {
            Modality::Voice => {
                let v = voice.ok_or_else(|| anyhow::anyhow!("sem amostra de voz"))?;
                ("/v1/voice", serde_json::json!({
                    "text": prompt, "ref_audio_b64": b64(&v.data), "ref_text": v.transcript, "clone_id": clone_id,
                    "voice_owner": voice_owner,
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
            Modality::Handwriting => {
                let samples: Vec<_> = refs
                    .iter()
                    .filter(|r| r.kind == "handwriting")
                    .take(12)
                    .map(|r| serde_json::json!({
                        "image_b64": b64(&r.data),
                        "transcript": r.transcript.clone().unwrap_or_default(),
                        "kind": r.meta["sample_kind"].as_str().unwrap_or("corrido"),
                    }))
                    .collect();
                let papers: Vec<_> = refs.iter().filter(|r| r.kind == "paper").take(6).map(|r| b64(&r.data)).collect();
                let mut body = serde_json::json!({
                    "samples": samples, "papers_b64": papers, "text": prompt, "clone_id": clone_id,
                    "seed": (uuid::Uuid::new_v4().as_u128() % 1_000_000) as u64,
                });
                for k in ["finish", "page", "xh_mm"] {
                    if !options[k].is_null() {
                        body[k] = options[k].clone();
                    }
                }
                ("/v1/handwriting", body)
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
        let mut out: serde_json::Value = res.json().await?;
        let g: Generated = serde_json::from_value(out.clone())?;
        let data = base64::engine::general_purpose::STANDARD.decode(g.data_b64)?;
        let comparison = out.get("comparison_b64").cloned();
        let report = out.get_mut("report").map(|r| {
            let mut r = r.take();
            if let Some(c) = comparison {
                r["comparison_b64"] = c;
            }
            r
        });
        Ok(Output { mime: g.mime, data, report })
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

    /// Voz do Multua (Kokoro, pt-BR) para a conversa de apresentação. Devolve WAV.
    pub async fn speak(&self, text: &str, voice: &str) -> anyhow::Result<Vec<u8>> {
        use base64::Engine;
        let v = self.call("/v1/speak", serde_json::json!({ "text": text, "voice": voice })).await?;
        let b = v["data_b64"].as_str().ok_or_else(|| anyhow::anyhow!("resposta sem áudio"))?;
        Ok(base64::engine::general_purpose::STANDARD.decode(b)?)
    }

    /// Uma frase na voz clonada (conversa ao vivo). `None` quando o serviço ainda
    /// não guardou essa voz: aí a chamada se repete com a referência.
    pub async fn live_say(
        &self,
        text: &str,
        voice_key: &str,
        reference: Option<&[(&[u8], Option<&str>)]>,
        profile: &[Vec<u8>],
        clone_id: &str,
        voice_owner: Option<&str>,
    ) -> anyhow::Result<Option<Vec<u8>>> {
        use base64::Engine;
        let b64 = base64::engine::general_purpose::STANDARD;
        let mut body =
            serde_json::json!({ "text": text, "voice_key": voice_key, "clone_id": clone_id, "voice_owner": voice_owner });
        if let Some(refs) = reference {
            body["refs"] = refs
                .iter()
                .map(|(data, text)| serde_json::json!({ "audio_b64": b64.encode(data), "text": text }))
                .collect::<Vec<_>>()
                .into();
            body["profile_b64"] = profile.iter().map(|d| b64.encode(d)).collect::<Vec<_>>().into();
        }
        let mut req = self.http.post(format!("{}/v1/live/say", self.base_url)).json(&body);
        if let Some(t) = &self.token {
            req = req.bearer_auth(t);
        }
        let res = req.send().await?;
        if res.status() == reqwest::StatusCode::CONFLICT {
            return Ok(None);
        }
        if !res.status().is_success() {
            let status = res.status();
            let text = res.text().await.unwrap_or_default();
            anyhow::bail!("inferência respondeu {status}: {}", text.chars().take(300).collect::<String>());
        }
        let g: Generated = res.json().await?;
        Ok(Some(b64.decode(g.data_b64)?))
    }

    /// Como `live_say`, mas devolve a resposta aberta para repassar em pedaços.
    pub async fn live_stream(
        &self,
        text: &str,
        voice_key: &str,
        reference: Option<&[(&[u8], Option<&str>)]>,
        profile: &[Vec<u8>],
        clone_id: &str,
        voice_owner: Option<&str>,
    ) -> anyhow::Result<Option<reqwest::Response>> {
        use base64::Engine;
        let mut body =
            serde_json::json!({ "text": text, "voice_key": voice_key, "clone_id": clone_id, "voice_owner": voice_owner });
        if let Some(refs) = reference {
            let b64 = base64::engine::general_purpose::STANDARD;
            body["refs"] = refs
                .iter()
                .map(|(data, text)| serde_json::json!({ "audio_b64": b64.encode(data), "text": text }))
                .collect::<Vec<_>>()
                .into();
            body["profile_b64"] = profile.iter().map(|d| b64.encode(d)).collect::<Vec<_>>().into();
        }
        let mut req = self.http.post(format!("{}/v1/live/stream", self.base_url)).json(&body);
        if let Some(t) = &self.token {
            req = req.bearer_auth(t);
        }
        let res = req.send().await?;
        if res.status() == reqwest::StatusCode::CONFLICT {
            return Ok(None);
        }
        if !res.status().is_success() {
            let status = res.status();
            let text = res.text().await.unwrap_or_default();
            anyhow::bail!("inferência respondeu {status}: {}", text.chars().take(300).collect::<String>());
        }
        Ok(Some(res))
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

    /// Quem fala em cada trecho, comparado com os trechos da pessoa (`owner`).
    pub async fn voice_speakers(&self, owner: &[Vec<u8>], clips: &[Vec<u8>]) -> anyhow::Result<Vec<serde_json::Value>> {
        use base64::Engine;
        let enc = |v: &[Vec<u8>]| v.iter().map(|a| base64::engine::general_purpose::STANDARD.encode(a)).collect::<Vec<_>>();
        let mut req = self
            .http
            .post(format!("{}/v1/voice/speakers", self.base_url))
            .json(&serde_json::json!({ "owner_b64": enc(owner), "clips_b64": enc(clips) }));
        if let Some(t) = &self.token {
            req = req.bearer_auth(t);
        }
        let v: serde_json::Value = req.send().await?.error_for_status()?.json().await?;
        Ok(v["clips"].as_array().cloned().unwrap_or_default())
    }

    /// Semelhança da voz gerada por cada perfil com a voz real (`ruler`). Os grupos
    /// são posições em `clips`.
    pub async fn voice_evaluate(&self, clips: &[Vec<u8>], profiles: &[Vec<usize>], ruler: &[usize]) -> anyhow::Result<Vec<f64>> {
        use base64::Engine;
        let clips: Vec<String> = clips.iter().map(|a| base64::engine::general_purpose::STANDARD.encode(a)).collect();
        let mut req = self
            .http
            .post(format!("{}/v1/voice/evaluate", self.base_url))
            .json(&serde_json::json!({ "clips_b64": clips, "profiles": profiles, "ruler": ruler }));
        if let Some(t) = &self.token {
            req = req.bearer_auth(t);
        }
        let v: serde_json::Value = req.send().await?.error_for_status()?.json().await?;
        Ok(v["scores"].as_array().map(|s| s.iter().filter_map(|x| x.as_f64()).collect()).unwrap_or_default())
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

#[cfg(test)]
mod signature_tests {
    use super::looks_like_signature;

    #[test]
    fn blocks_names_and_signature_requests() {
        let names = ["Pedro Pompeu", "Pedro"];
        assert!(looks_like_signature("Pedro Pompeu", &names));
        assert!(looks_like_signature("pedro", &names));
        assert!(looks_like_signature("minha assinatura", &names));
        assert!(!looks_like_signature("Pedro, passa na padaria amanhã cedo?", &names));
        assert!(!looks_like_signature("Bom dia a todos", &names));
    }
}
