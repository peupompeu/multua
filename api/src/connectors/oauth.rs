//! OAuth 2.0 dos canais (Slack, Google, Microsoft).

use chrono::{Duration, Utc};
use serde_json::{Value, json};
use url::Url;
use uuid::Uuid;

use super::{Credentials, google, microsoft, provider_of, slack};
use crate::AppState;
use crate::config::OAuthApp;
use crate::error::{AppError, AppResult};

pub fn redirect_uri(st: &AppState, provider: &str) -> String {
    format!("{}/oauth/{provider}/callback", st.config.public_api_url)
}

fn app<'a>(st: &'a AppState, provider: &str) -> AppResult<&'a OAuthApp> {
    let app = match provider {
        "slack" => st.config.slack.as_ref(),
        "google" => st.config.google.as_ref(),
        "microsoft" => st.config.microsoft.as_ref(),
        _ => None,
    };
    app.ok_or_else(|| AppError::Unavailable(format!("app OAuth de {provider} não configurado no servidor")))
}

/// Cria o `state` e devolve a URL para a pessoa autorizar o acesso.
pub async fn authorize_url(st: &AppState, user_id: Uuid, clone_id: Uuid, channel: &str) -> AppResult<String> {
    let provider = provider_of(channel).ok_or_else(|| AppError::BadRequest("este canal não usa OAuth".into()))?;
    let app = app(st, provider)?;
    let state = format!("{}{}", Uuid::new_v4().simple(), Uuid::new_v4().simple());
    sqlx::query("INSERT INTO oauth_states (id, user_id, clone_id, channel, expires_at) VALUES ($1, $2, $3, $4, $5)")
        .bind(&state)
        .bind(user_id)
        .bind(clone_id)
        .bind(channel)
        .bind(Utc::now() + Duration::minutes(15))
        .execute(&st.db)
        .await?;
    let redirect = redirect_uri(st, provider);
    let mut url = match provider {
        "slack" => Url::parse("https://slack.com/oauth/v2/authorize").unwrap(),
        "google" => Url::parse("https://accounts.google.com/o/oauth2/v2/auth").unwrap(),
        _ => Url::parse(&format!(
            "https://login.microsoftonline.com/{}/oauth2/v2.0/authorize",
            st.config.microsoft_tenant
        ))
        .map_err(|e| anyhow::anyhow!(e))?,
    };
    {
        let mut q = url.query_pairs_mut();
        q.append_pair("client_id", &app.client_id).append_pair("redirect_uri", &redirect).append_pair("state", &state);
        match provider {
            "slack" => {
                q.append_pair("user_scope", slack::USER_SCOPES);
            }
            "google" => {
                q.append_pair("response_type", "code")
                    .append_pair("scope", &google::scopes(channel))
                    .append_pair("access_type", "offline")
                    .append_pair("prompt", "consent")
                    .append_pair("include_granted_scopes", "true");
            }
            _ => {
                q.append_pair("response_type", "code").append_pair("scope", microsoft::SCOPES);
            }
        }
    }
    Ok(url.to_string())
}

/// Troca o código pelos tokens e marca o canal como conectado. Devolve o canal.
pub async fn complete(st: &AppState, provider: &str, code: &str, state: &str) -> AppResult<String> {
    let row: Option<(Uuid, Uuid, String)> = sqlx::query_as(
        "DELETE FROM oauth_states WHERE id = $1 AND expires_at > now() RETURNING user_id, clone_id, channel",
    )
    .bind(state)
    .fetch_optional(&st.db)
    .await?;
    let (user_id, clone_id, channel) = row.ok_or_else(|| AppError::BadRequest("autorização expirada; tente de novo".into()))?;
    if provider_of(&channel) != Some(provider) {
        return Err(AppError::BadRequest("provedor não corresponde ao canal".into()));
    }
    let app = app(st, provider)?;
    let redirect = redirect_uri(st, provider);
    let (creds, account_id) = match provider {
        "slack" => slack::exchange(st, app, code, &redirect).await?,
        "google" => google::exchange(st, app, code, &redirect).await?,
        _ => microsoft::exchange(st, app, code, &redirect).await?,
    };
    let sealed = st.vault.seal(&serde_json::to_string(&creds).map_err(|e| anyhow::anyhow!(e))?)?;
    // A sincronização começa agora: mensagens antigas não são respondidas.
    let cursor = json!({ "since": Utc::now().timestamp() });
    sqlx::query(
        "INSERT INTO integrations (id, clone_id, channel, status, credentials, external_account_id, cursor)
         VALUES ($1, $2, $3, 'connected', $4, $5, $6)
         ON CONFLICT (clone_id, channel) DO UPDATE
         SET status = 'connected', credentials = EXCLUDED.credentials, external_account_id = EXCLUDED.external_account_id,
             cursor = EXCLUDED.cursor, last_error = NULL",
    )
    .bind(Uuid::new_v4())
    .bind(clone_id)
    .bind(&channel)
    .bind(sealed)
    .bind(&account_id)
    .bind(cursor)
    .execute(&st.db)
    .await?;
    crate::auth::audit(&st.db, Some(user_id), "integration.authorized", Some(channel.clone()), json!({ "account": account_id })).await;
    Ok(channel)
}

/// Troca o refresh token por um novo access token (Google e Microsoft).
pub async fn refresh(st: &AppState, channel: &str, mut creds: Credentials) -> AppResult<Credentials> {
    let provider = provider_of(channel).ok_or_else(|| AppError::BadRequest("canal sem OAuth".into()))?;
    let app = app(st, provider)?;
    let token_url = match provider {
        "google" => google::TOKEN_URL.to_string(),
        "microsoft" => microsoft::token_url(&st.config.microsoft_tenant),
        _ => return Ok(creds),
    };
    let refresh = creds.refresh_token.clone().unwrap_or_default();
    let resp: Value = st
        .http
        .post(token_url)
        .form(&[
            ("client_id", app.client_id.as_str()),
            ("client_secret", app.client_secret.as_str()),
            ("refresh_token", refresh.as_str()),
            ("grant_type", "refresh_token"),
        ])
        .send()
        .await
        .map_err(|e| anyhow::anyhow!(e))?
        .json()
        .await
        .map_err(|e| anyhow::anyhow!(e))?;
    let token = resp["access_token"].as_str().ok_or_else(|| AppError::Other(anyhow::anyhow!("refresh falhou: {resp}")))?;
    creds.access_token = token.to_string();
    if let Some(r) = resp["refresh_token"].as_str() {
        creds.refresh_token = Some(r.to_string());
    }
    creds.expires_at = resp["expires_in"].as_i64().map(|s| Utc::now() + Duration::seconds(s));
    Ok(creds)
}

/// Troca padrão authorization_code -> tokens (Google e Microsoft).
pub async fn exchange_code(st: &AppState, token_url: &str, app: &OAuthApp, code: &str, redirect: &str) -> AppResult<Credentials> {
    let resp: Value = st
        .http
        .post(token_url)
        .form(&[
            ("client_id", app.client_id.as_str()),
            ("client_secret", app.client_secret.as_str()),
            ("code", code),
            ("redirect_uri", redirect),
            ("grant_type", "authorization_code"),
        ])
        .send()
        .await
        .map_err(|e| anyhow::anyhow!(e))?
        .json()
        .await
        .map_err(|e| anyhow::anyhow!(e))?;
    let access = resp["access_token"].as_str().ok_or_else(|| AppError::BadRequest(format!("troca do código falhou: {}", resp["error"])))?;
    Ok(Credentials {
        access_token: access.to_string(),
        refresh_token: resp["refresh_token"].as_str().map(String::from),
        expires_at: resp["expires_in"].as_i64().map(|s| Utc::now() + Duration::seconds(s)),
        extra: Value::Null,
    })
}
