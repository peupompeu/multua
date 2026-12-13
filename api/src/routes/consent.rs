use axum::Json;
use axum::extract::{Path, State};
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use uuid::Uuid;

use super::clone::require_clone;
use crate::AppState;
use crate::auth::{self, AuthUser};
use crate::error::{AppError, AppResult};
use crate::media::Modality;

#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct Consent {
    pub id: Uuid,
    pub modality: String,
    pub terms_version: String,
    pub granted_at: DateTime<Utc>,
    pub revoked_at: Option<DateTime<Utc>>,
}

pub async fn list(State(st): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    let consents: Vec<Consent> = sqlx::query_as(
        "SELECT id, modality, terms_version, granted_at, revoked_at FROM consents WHERE clone_id = $1 ORDER BY granted_at DESC",
    )
    .bind(c.id)
    .fetch_all(&st.db)
    .await?;
    Ok(Json(json!({
        "current_terms_version": st.config.consent_terms_version,
        "identity_status": u.identity_status,
        "privacy_consented_at": c.privacy_consented_at,
        "consents": consents,
    })))
}

#[derive(Deserialize)]
pub struct GrantBody {
    pub modality: String,
    pub terms_version: String,
    /// Precisa ser true: a pessoa marcou que leu e aceita os termos.
    pub accept: bool,
}

pub async fn grant(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<GrantBody>) -> AppResult<Json<Consent>> {
    let c = require_clone(&st, u.id).await?;
    let modality = Modality::parse(&b.modality).ok_or_else(|| AppError::BadRequest("modalidade inválida".into()))?;
    if !b.accept {
        return Err(AppError::BadRequest("é preciso aceitar os termos".into()));
    }
    if b.terms_version != st.config.consent_terms_version {
        return Err(AppError::BadRequest("versão dos termos desatualizada; recarregue".into()));
    }
    let mut tx = st.db.begin().await?;
    sqlx::query("UPDATE consents SET revoked_at = now() WHERE clone_id = $1 AND modality = $2 AND revoked_at IS NULL")
        .bind(c.id)
        .bind(modality.as_str())
        .execute(&mut *tx)
        .await?;
    let consent: Consent = sqlx::query_as(
        "INSERT INTO consents (id, user_id, clone_id, modality, terms_version) VALUES ($1, $2, $3, $4, $5)
         RETURNING id, modality, terms_version, granted_at, revoked_at",
    )
    .bind(Uuid::new_v4())
    .bind(u.id)
    .bind(c.id)
    .bind(modality.as_str())
    .bind(&b.terms_version)
    .fetch_one(&mut *tx)
    .await?;
    tx.commit().await?;
    auth::audit(&st.db, Some(u.id), "consent.grant", Some(c.id.to_string()), json!({ "modality": modality })).await;
    Ok(Json(consent))
}

pub async fn revoke(State(st): State<AppState>, AuthUser(u): AuthUser, Path(modality): Path<String>) -> AppResult<Json<Value>> {
    let c = require_clone(&st, u.id).await?;
    let modality = Modality::parse(&modality).ok_or_else(|| AppError::BadRequest("modalidade inválida".into()))?;
    sqlx::query("UPDATE consents SET revoked_at = now() WHERE clone_id = $1 AND modality = $2 AND revoked_at IS NULL")
        .bind(c.id)
        .bind(modality.as_str())
        .execute(&st.db)
        .await?;
    auth::audit(&st.db, Some(u.id), "consent.revoke", Some(c.id.to_string()), json!({ "modality": modality })).await;
    Ok(Json(json!({ "ok": true })))
}

#[derive(Deserialize)]
pub struct VerificationBody {
    /// Referências às evidências (ex.: ids de upload de documento e selfie). Na v0.1 a
    /// revisão é manual, feita no backoffice; depois entra um provedor de KYC.
    pub evidence: Value,
}

pub async fn request_verification(
    State(st): State<AppState>,
    AuthUser(u): AuthUser,
    Json(b): Json<VerificationBody>,
) -> AppResult<Json<Value>> {
    if u.identity_status == "verified" {
        return Err(AppError::Conflict("identidade já verificada".into()));
    }
    if u.identity_status == "pending" {
        return Err(AppError::Conflict("já existe uma verificação em análise".into()));
    }
    let id = Uuid::new_v4();
    let mut tx = st.db.begin().await?;
    sqlx::query("INSERT INTO identity_verifications (id, user_id, evidence) VALUES ($1, $2, $3)")
        .bind(id)
        .bind(u.id)
        .bind(&b.evidence)
        .execute(&mut *tx)
        .await?;
    sqlx::query("UPDATE users SET identity_status = 'pending' WHERE id = $1").bind(u.id).execute(&mut *tx).await?;
    tx.commit().await?;
    auth::audit(&st.db, Some(u.id), "identity.request", Some(id.to_string()), json!({})).await;
    Ok(Json(json!({ "id": id, "status": "pending" })))
}
