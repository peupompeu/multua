//! Envio de email transacional pelo Resend (https://resend.com/docs/api-reference/emails/send-email).

use serde_json::json;

use crate::config::Config;

#[derive(Clone)]
pub struct Mailer {
    api_key: String,
    from: String,
    base_url: String,
}

pub struct Email<'a> {
    pub to: &'a str,
    pub subject: &'a str,
    pub html: String,
    pub text: String,
}

impl Mailer {
    /// Só liga com uma chave real do Resend (começa com "re_"). O Terraform cria o segredo
    /// com um valor provisório, e ele não deve virar tentativa de envio.
    pub fn from_config(config: &Config) -> Option<Self> {
        let key = config.resend_api_key.as_deref()?.trim();
        key.starts_with("re_").then(|| Self {
            api_key: key.to_string(),
            from: config.email_from.clone(),
            base_url: std::env::var("RESEND_API_URL").unwrap_or_else(|_| "https://api.resend.com".into()),
        })
    }

    pub async fn send(&self, http: &reqwest::Client, email: Email<'_>, idempotency_key: &str) -> anyhow::Result<()> {
        let res = http
            .post(format!("{}/emails", self.base_url.trim_end_matches('/')))
            .bearer_auth(&self.api_key)
            .header("Idempotency-Key", idempotency_key)
            .json(&json!({
                "from": self.from,
                "to": [email.to],
                "subject": email.subject,
                "html": email.html,
                "text": email.text,
            }))
            .send()
            .await?;
        let status = res.status();
        if !status.is_success() {
            let body = res.text().await.unwrap_or_default();
            anyhow::bail!("Resend respondeu {status}: {body}");
        }
        Ok(())
    }
}

/// Email com o código de recuperação, no visual do app (preto, branco, linhas finas).
pub fn password_reset(name: &str, code: &str, minutes: i64) -> (String, String) {
    let name = html_escape(name.split_whitespace().next().unwrap_or(""));
    let hello = if name.is_empty() { "Oi!".to_string() } else { format!("Oi, {name}!") };
    let spaced: String = code.chars().map(|c| c.to_string()).collect::<Vec<_>>().join(" ");
    let html = format!(
        r#"<!doctype html><html lang="pt-BR"><body style="margin:0;background:#000;color:#fff;font-family:-apple-system,BlinkMacSystemFont,'Helvetica Neue',Arial,sans-serif">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#000"><tr><td align="center" style="padding:48px 24px">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:440px">
<tr><td style="padding-bottom:32px"><div style="width:44px;height:44px;border-radius:13px;background:#fff;text-align:center;line-height:44px"><span style="display:inline-block;width:8px;height:8px;border-radius:50%;background:#000;vertical-align:middle"></span></div></td></tr>
<tr><td style="font-size:22px;font-weight:600;padding-bottom:12px">{hello}</td></tr>
<tr><td style="font-size:15px;line-height:22px;color:#a3a3a3;padding-bottom:28px">Recebemos um pedido para trocar a senha da sua conta no Multua. Digite este código no app:</td></tr>
<tr><td style="border:1px solid #3a3a3a;border-radius:16px;padding:22px;text-align:center;font-size:32px;letter-spacing:6px;font-weight:600;font-family:'SF Mono',Menlo,Consolas,monospace">{code}</td></tr>
<tr><td style="font-size:13px;line-height:20px;color:#737373;padding-top:24px">O código vale por {minutes} minutos e só pode ser usado uma vez. Se não foi você, ignore este email: sua senha continua a mesma.</td></tr>
</table></td></tr></table></body></html>"#
    );
    let text = format!(
        "{hello}\n\nRecebemos um pedido para trocar a senha da sua conta no Multua. Digite este código no app:\n\n{spaced}\n\nO código vale por {minutes} minutos e só pode ser usado uma vez. Se não foi você, ignore este email: sua senha continua a mesma.\n"
    );
    (html, text)
}

fn html_escape(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reset_email_has_code_and_escapes_name() {
        let (html, text) = password_reset("<b>Pedro</b> Pompeu", "042917", 15);
        assert!(html.contains("042917"));
        assert!(!html.contains("<b>Pedro"));
        assert!(text.contains("0 4 2 9 1 7"));
        assert!(text.contains("15 minutos"));
    }
}
