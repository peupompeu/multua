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

/// Provedor de geração. A implementação real (ex.: ElevenLabs para voz, um modelo de
/// imagem/vídeo com referência facial) entra aqui; toda saída deve levar marca d'água
/// ou metadado de conteúdo sintético (C2PA).
pub trait MediaProvider: Send + Sync {
    fn name(&self) -> &'static str;
    fn supports(&self, modality: Modality) -> bool;
}

/// Lista de provedores configurados. Vazia na v0.1: os pedidos ficam registrados como
/// "failed: provedor não configurado" até escolhermos os fornecedores.
pub fn providers() -> Vec<Box<dyn MediaProvider>> {
    Vec::new()
}

pub fn provider_for(modality: Modality) -> Option<&'static str> {
    providers().into_iter().find(|p| p.supports(modality)).map(|p| p.name())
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
