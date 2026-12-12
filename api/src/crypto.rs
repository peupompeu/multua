//! Criptografia das credenciais dos conectores (AES-256-GCM, chave em TOKEN_ENCRYPTION_KEY).

use aes_gcm::aead::{Aead, AeadCore, KeyInit, OsRng};
use aes_gcm::{Aes256Gcm, Key, Nonce};
use base64::Engine;
use base64::engine::general_purpose::STANDARD as B64;

#[derive(Clone)]
pub struct Vault {
    cipher: Option<Aes256Gcm>,
}

impl Vault {
    /// `key_b64`: 32 bytes em base64. Sem chave, os conectores ficam desativados.
    pub fn new(key_b64: Option<&str>) -> anyhow::Result<Self> {
        let cipher = match key_b64 {
            None => None,
            Some(k) => {
                let bytes = B64.decode(k.trim())?;
                anyhow::ensure!(bytes.len() == 32, "TOKEN_ENCRYPTION_KEY precisa ter 32 bytes em base64");
                Some(Aes256Gcm::new(Key::<Aes256Gcm>::from_slice(&bytes)))
            }
        };
        Ok(Self { cipher })
    }

    pub fn is_configured(&self) -> bool {
        self.cipher.is_some()
    }

    fn cipher(&self) -> anyhow::Result<&Aes256Gcm> {
        self.cipher.as_ref().ok_or_else(|| anyhow::anyhow!("TOKEN_ENCRYPTION_KEY não configurada"))
    }

    pub fn seal(&self, plaintext: &str) -> anyhow::Result<String> {
        let nonce = Aes256Gcm::generate_nonce(&mut OsRng);
        let ct = self.cipher()?.encrypt(&nonce, plaintext.as_bytes()).map_err(|_| anyhow::anyhow!("falha ao criptografar"))?;
        let mut out = nonce.to_vec();
        out.extend(ct);
        Ok(B64.encode(out))
    }

    pub fn open(&self, sealed: &str) -> anyhow::Result<String> {
        let raw = B64.decode(sealed)?;
        anyhow::ensure!(raw.len() > 12, "credencial corrompida");
        let (nonce, ct) = raw.split_at(12);
        let pt = self
            .cipher()?
            .decrypt(Nonce::from_slice(nonce), ct)
            .map_err(|_| anyhow::anyhow!("falha ao descriptografar"))?;
        Ok(String::from_utf8(pt)?)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roundtrip_and_tamper() {
        let v = Vault::new(Some(&B64.encode([7u8; 32]))).unwrap();
        let s = v.seal("{\"token\":\"x\"}").unwrap();
        assert_eq!(v.open(&s).unwrap(), "{\"token\":\"x\"}");
        let mut raw = B64.decode(&s).unwrap();
        let last = raw.len() - 1;
        raw[last] ^= 1;
        assert!(v.open(&B64.encode(raw)).is_err());
        assert!(Vault::new(Some("curta")).is_err());
    }
}
