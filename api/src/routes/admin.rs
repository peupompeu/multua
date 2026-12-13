//! Rotas do backoffice (apenas admins).

use axum::Json;
use axum::extract::{Path, Query, State};
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use uuid::Uuid;

use crate::AppState;
use crate::auth::{self, AdminUser, User};
use crate::error::{AppError, AppResult};

#[derive(Deserialize)]
pub struct ListQuery {
    pub q: Option<String>,
    pub status: Option<String>,
    pub limit: Option<i64>,
    pub offset: Option<i64>,
}

impl ListQuery {
    fn limit(&self) -> i64 {
        self.limit.unwrap_or(50).clamp(1, 200)
    }
    fn offset(&self) -> i64 {
        self.offset.unwrap_or(0).max(0)
    }
}

pub async fn stats(State(st): State<AppState>, _a: AdminUser) -> AppResult<Json<Value>> {
    let row: (i64, i64, i64, i64, i64, i64) = sqlx::query_as(
        "SELECT
            (SELECT count(*) FROM users),
            (SELECT count(*) FROM users WHERE created_at > now() - interval '7 days'),
            (SELECT count(*) FROM clones),
            (SELECT count(*) FROM clones WHERE status = 'ready'),
            (SELECT count(*) FROM messages WHERE created_at > now() - interval '24 hours'),
            (SELECT count(*) FROM identity_verifications WHERE status = 'pending')",
    )
    .fetch_one(&st.db)
    .await?;
    Ok(Json(json!({
        "users": row.0,
        "users_last_7d": row.1,
        "clones": row.2,
        "clones_ready": row.3,
        "messages_last_24h": row.4,
        "pending_verifications": row.5,
    })))
}

pub async fn list_users(State(st): State<AppState>, _a: AdminUser, Query(q): Query<ListQuery>) -> AppResult<Json<Vec<User>>> {
    let pattern = format!("%{}%", q.q.clone().unwrap_or_default().to_lowercase());
    Ok(Json(
        sqlx::query_as(
            "SELECT id, email, name, role, status, identity_status, created_at FROM users
             WHERE (lower(email) LIKE $1 OR lower(name) LIKE $1) AND ($2::text IS NULL OR status = $2)
             ORDER BY created_at DESC LIMIT $3 OFFSET $4",
        )
        .bind(pattern)
        .bind(q.status.clone())
        .bind(q.limit())
        .bind(q.offset())
        .fetch_all(&st.db)
        .await?,
    ))
}

#[derive(Deserialize)]
pub struct UpdateUser {
    pub status: Option<String>,
    pub role: Option<String>,
}

pub async fn update_user(
    State(st): State<AppState>,
    AdminUser(admin): AdminUser,
    Path(id): Path<Uuid>,
    Json(b): Json<UpdateUser>,
) -> AppResult<Json<User>> {
    if let Some(s) = &b.status
        && s != "active" && s != "suspended" {
            return Err(AppError::BadRequest("status inválido".into()));
        }
    if let Some(r) = &b.role
        && r != "user" && r != "admin" {
            return Err(AppError::BadRequest("papel inválido".into()));
        }
    if id == admin.id && (b.status.as_deref() == Some("suspended") || b.role.as_deref() == Some("user")) {
        return Err(AppError::BadRequest("você não pode suspender ou rebaixar a si mesmo".into()));
    }
    let user: User = sqlx::query_as(
        "UPDATE users SET status = COALESCE($2, status), role = COALESCE($3, role) WHERE id = $1
         RETURNING id, email, name, role, status, identity_status, created_at",
    )
    .bind(id)
    .bind(&b.status)
    .bind(&b.role)
    .fetch_optional(&st.db)
    .await?
    .ok_or(AppError::NotFound)?;
    if b.status.as_deref() == Some("suspended") {
        sqlx::query("DELETE FROM sessions WHERE user_id = $1").bind(id).execute(&st.db).await?;
    }
    auth::audit(&st.db, Some(admin.id), "admin.user.update", Some(id.to_string()), json!({ "status": b.status, "role": b.role })).await;
    Ok(Json(user))
}

#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct VerificationRow {
    pub id: Uuid,
    pub user_id: Uuid,
    pub user_email: String,
    pub user_name: String,
    pub method: String,
    pub status: String,
    pub evidence: Value,
    pub notes: Option<String>,
    pub reviewed_at: Option<DateTime<Utc>>,
    pub created_at: DateTime<Utc>,
}

pub async fn list_verifications(
    State(st): State<AppState>,
    _a: AdminUser,
    Query(q): Query<ListQuery>,
) -> AppResult<Json<Vec<VerificationRow>>> {
    Ok(Json(
        sqlx::query_as(
            "SELECT v.id, v.user_id, u.email AS user_email, u.name AS user_name, v.method, v.status, v.evidence,
                    v.notes, v.reviewed_at, v.created_at
             FROM identity_verifications v JOIN users u ON u.id = v.user_id
             WHERE ($1::text IS NULL OR v.status = $1)
             ORDER BY v.created_at DESC LIMIT $2 OFFSET $3",
        )
        .bind(q.status.clone())
        .bind(q.limit())
        .bind(q.offset())
        .fetch_all(&st.db)
        .await?,
    ))
}

#[derive(Deserialize)]
pub struct ReviewBody {
    /// "verified" ou "rejected"
    pub decision: String,
    pub notes: Option<String>,
}

pub async fn review_verification(
    State(st): State<AppState>,
    AdminUser(admin): AdminUser,
    Path(id): Path<Uuid>,
    Json(b): Json<ReviewBody>,
) -> AppResult<Json<Value>> {
    if b.decision != "verified" && b.decision != "rejected" {
        return Err(AppError::BadRequest("decisão deve ser verified ou rejected".into()));
    }
    let mut tx = st.db.begin().await?;
    let row: Option<(Uuid,)> = sqlx::query_as(
        "UPDATE identity_verifications SET status = $2, notes = $3, reviewed_by = $4, reviewed_at = now()
         WHERE id = $1 AND status = 'pending' RETURNING user_id",
    )
    .bind(id)
    .bind(&b.decision)
    .bind(&b.notes)
    .bind(admin.id)
    .fetch_optional(&mut *tx)
    .await?;
    let (user_id,) = row.ok_or_else(|| AppError::Conflict("verificação não está pendente".into()))?;
    sqlx::query("UPDATE users SET identity_status = $2 WHERE id = $1")
        .bind(user_id)
        .bind(&b.decision)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    auth::audit(&st.db, Some(admin.id), "admin.identity.review", Some(id.to_string()), json!({ "decision": b.decision })).await;
    Ok(Json(json!({ "ok": true, "user_id": user_id, "status": b.decision })))
}

#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct CloneRow {
    pub id: Uuid,
    pub owner_email: String,
    pub display_name: String,
    pub status: String,
    pub samples: i64,
    pub conversations: i64,
    pub persona_updated_at: Option<DateTime<Utc>>,
    pub created_at: DateTime<Utc>,
}

pub async fn list_clones(State(st): State<AppState>, _a: AdminUser, Query(q): Query<ListQuery>) -> AppResult<Json<Vec<CloneRow>>> {
    Ok(Json(
        sqlx::query_as(
            "SELECT c.id, u.email AS owner_email, c.display_name, c.status,
                    (SELECT count(*) FROM samples s WHERE s.clone_id = c.id) AS samples,
                    (SELECT count(*) FROM conversations cv WHERE cv.clone_id = c.id) AS conversations,
                    c.persona_updated_at, c.created_at
             FROM clones c JOIN users u ON u.id = c.owner_id
             ORDER BY c.created_at DESC LIMIT $1 OFFSET $2",
        )
        .bind(q.limit())
        .bind(q.offset())
        .fetch_all(&st.db)
        .await?,
    ))
}

#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct MediaJobRow {
    pub id: Uuid,
    pub owner_email: String,
    pub modality: String,
    pub status: String,
    pub provider: Option<String>,
    pub error: Option<String>,
    pub created_at: DateTime<Utc>,
}

pub async fn list_media_jobs(State(st): State<AppState>, _a: AdminUser, Query(q): Query<ListQuery>) -> AppResult<Json<Vec<MediaJobRow>>> {
    Ok(Json(
        sqlx::query_as(
            "SELECT m.id, u.email AS owner_email, m.modality, m.status, m.provider, m.error, m.created_at
             FROM media_jobs m JOIN users u ON u.id = m.requested_by
             ORDER BY m.created_at DESC LIMIT $1 OFFSET $2",
        )
        .bind(q.limit())
        .bind(q.offset())
        .fetch_all(&st.db)
        .await?,
    ))
}

#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct AuditRow {
    pub id: Uuid,
    pub actor_email: Option<String>,
    pub action: String,
    pub target: Option<String>,
    pub meta: Value,
    pub created_at: DateTime<Utc>,
}

pub async fn list_audit(State(st): State<AppState>, _a: AdminUser, Query(q): Query<ListQuery>) -> AppResult<Json<Vec<AuditRow>>> {
    Ok(Json(
        sqlx::query_as(
            "SELECT a.id, u.email AS actor_email, a.action, a.target, a.meta, a.created_at
             FROM audit_log a LEFT JOIN users u ON u.id = a.actor_id
             ORDER BY a.created_at DESC LIMIT $1 OFFSET $2",
        )
        .bind(q.limit())
        .bind(q.offset())
        .fetch_all(&st.db)
        .await?,
    ))
}

#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct IntegrationAdminRow {
    pub id: Uuid,
    pub owner_email: String,
    pub channel: String,
    pub status: String,
    pub reply_mode: String,
    pub last_sync_at: Option<DateTime<Utc>>,
    pub last_error: Option<String>,
    pub pending_drafts: i64,
    pub sent_drafts: i64,
    pub created_at: DateTime<Utc>,
}

pub async fn list_integrations(State(st): State<AppState>, _a: AdminUser, Query(q): Query<ListQuery>) -> AppResult<Json<Vec<IntegrationAdminRow>>> {
    Ok(Json(
        sqlx::query_as(
            "SELECT i.id, u.email AS owner_email, i.channel, i.status, i.reply_mode, i.last_sync_at, i.last_error,
                    (SELECT count(*) FROM drafts d WHERE d.integration_id = i.id AND d.status = 'pending') AS pending_drafts,
                    (SELECT count(*) FROM drafts d WHERE d.integration_id = i.id AND d.status = 'sent') AS sent_drafts,
                    i.created_at
             FROM integrations i JOIN clones c ON c.id = i.clone_id JOIN users u ON u.id = c.owner_id
             ORDER BY i.created_at DESC LIMIT $1 OFFSET $2",
        )
        .bind(q.limit())
        .bind(q.offset())
        .fetch_all(&st.db)
        .await?,
    ))
}

#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct VoiceProfileRow {
    pub id: Uuid,
    pub owner_email: String,
    pub name: String,
    pub relation: String,
    pub status: String,
    pub consent_text: String,
    pub consent_transcript: Option<String>,
    pub consent_score: Option<f32>,
    pub consented_at: Option<DateTime<Utc>>,
    pub has_consent_audio: bool,
    pub clips: i64,
    pub revoked_at: Option<DateTime<Utc>>,
    pub created_at: DateTime<Utc>,
}

/// Vozes de outras pessoas cadastradas nas contas, com o registro do consentimento.
pub async fn list_voice_profiles(
    State(st): State<AppState>,
    _a: AdminUser,
    Query(q): Query<ListQuery>,
) -> AppResult<Json<Vec<VoiceProfileRow>>> {
    Ok(Json(
        sqlx::query_as(
            "SELECT p.id, u.email AS owner_email, p.name, p.relation, p.status, p.consent_text, p.consent_transcript,
                    p.consent_score, p.consented_at, p.consent_audio IS NOT NULL AS has_consent_audio,
                    (SELECT count(*) FROM voice_profile_samples s WHERE s.profile_id = p.id) AS clips,
                    p.revoked_at, p.created_at
             FROM voice_profiles p JOIN users u ON u.id = p.owner_id
             ORDER BY p.created_at DESC LIMIT $1 OFFSET $2",
        )
        .bind(q.limit())
        .bind(q.offset())
        .fetch_all(&st.db)
        .await?,
    ))
}

/// Áudio do consentimento, para conferir que é a própria pessoa lendo.
pub async fn voice_consent_audio(
    State(st): State<AppState>,
    a: AdminUser,
    Path(id): Path<Uuid>,
) -> AppResult<axum::response::Response> {
    let row: Option<(Option<Vec<u8>>,)> =
        sqlx::query_as("SELECT consent_audio FROM voice_profiles WHERE id = $1").bind(id).fetch_optional(&st.db).await?;
    let Some((Some(data),)) = row else {
        return Err(AppError::NotFound);
    };
    auth::audit(&st.db, Some(a.0.id), "admin.voice_consent_listen", Some(id.to_string()), serde_json::json!({})).await;
    axum::response::Response::builder()
        .header(axum::http::header::CONTENT_TYPE, "audio/wav")
        .header(axum::http::header::CACHE_CONTROL, "private, no-store")
        .body(axum::body::Body::from(data))
        .map_err(|e| AppError::Other(e.into()))
}
