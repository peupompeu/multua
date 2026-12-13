//! Verificação de assinatura dos webhooks (HMAC-SHA256).

use hmac::{Hmac, Mac};
use sha2::Sha256;

type HmacSha256 = Hmac<Sha256>;

fn hmac_hex(secret: &str, payload: &[u8]) -> String {
    let mut mac = HmacSha256::new_from_slice(secret.as_bytes()).expect("HMAC aceita qualquer tamanho de chave");
    mac.update(payload);
    hex::encode(mac.finalize().into_bytes())
}

fn constant_eq(a: &str, b: &str) -> bool {
    a.len() == b.len() && a.bytes().zip(b.bytes()).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

/// Slack: `v0=` + HMAC("v0:{timestamp}:{body}"), recusando pedidos com mais de 5 minutos.
pub fn verify_slack(secret: &str, timestamp: &str, body: &[u8], signature: &str, now_secs: i64) -> bool {
    let Ok(ts) = timestamp.parse::<i64>() else { return false };
    if (now_secs - ts).abs() > 300 {
        return false;
    }
    let mut base = format!("v0:{timestamp}:").into_bytes();
    base.extend_from_slice(body);
    constant_eq(&format!("v0={}", hmac_hex(secret, &base)), signature)
}

/// Meta (WhatsApp): `sha256=` + HMAC(body) com o app secret.
pub fn verify_meta(app_secret: &str, body: &[u8], signature: &str) -> bool {
    constant_eq(&format!("sha256={}", hmac_hex(app_secret, body)), signature)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn slack_signature() {
        let body = b"token=x&team_id=T1";
        let sig = format!("v0={}", hmac_hex("segredo", b"v0:1700000000:token=x&team_id=T1"));
        assert!(verify_slack("segredo", "1700000000", body, &sig, 1700000100));
        assert!(!verify_slack("segredo", "1700000000", body, &sig, 1700009999), "expirado");
        assert!(!verify_slack("outro", "1700000000", body, &sig, 1700000100));
    }

    #[test]
    fn meta_signature() {
        let sig = format!("sha256={}", hmac_hex("app", b"{}"));
        assert!(verify_meta("app", b"{}", &sig));
        assert!(!verify_meta("app", b"{ }", &sig));
    }
}
