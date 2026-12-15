use axum::Json;
use axum::extract::State;
use axum::http::HeaderMap;
use serde::Deserialize;
use serde_json::{Value, json};
use uuid::Uuid;

use crate::AppState;
use crate::auth::{self, AuthUser, User};
use crate::error::{AppError, AppResult};

#[derive(Deserialize)]
pub struct SignupBody {
    pub email: String,
    pub name: String,
    pub password: String,
}

#[derive(Deserialize)]
pub struct LoginBody {
    pub email: String,
    pub password: String,
}

pub async fn signup(State(st): State<AppState>, Json(b): Json<SignupBody>) -> AppResult<Json<Value>> {
    let email = auth::normalize_email(&b.email);
    if !email.contains('@') || b.name.trim().is_empty() {
        return Err(AppError::BadRequest("informe nome e email válidos".into()));
    }
    if b.password.chars().count() < 8 {
        return Err(AppError::BadRequest("a senha precisa ter pelo menos 8 caracteres".into()));
    }
    let id = Uuid::new_v4();
    let res = sqlx::query("INSERT INTO users (id, email, name, password_hash) VALUES ($1, $2, $3, $4)")
        .bind(id)
        .bind(&email)
        .bind(b.name.trim())
        .bind(auth::hash_password(&b.password)?)
        .execute(&st.db)
        .await;
    if let Err(sqlx::Error::Database(e)) = &res
        && e.is_unique_violation() {
            return Err(AppError::Conflict("já existe uma conta com esse email".into()));
        }
    res?;
    auth::audit(&st.db, Some(id), "user.signup", Some(id.to_string()), json!({})).await;
    let token = auth::create_session(&st.db, id).await?;
    let user = load_user(&st, id).await?;
    crate::warmup::wake(&st);
    Ok(Json(json!({ "token": token, "user": user })))
}

pub async fn login(State(st): State<AppState>, Json(b): Json<LoginBody>) -> AppResult<Json<Value>> {
    let email = auth::normalize_email(&b.email);
    let row: Option<(Uuid, String, String)> =
        sqlx::query_as("SELECT id, password_hash, status FROM users WHERE email = $1")
            .bind(&email)
            .fetch_optional(&st.db)
            .await?;
    let Some((id, hash, status)) = row else { return Err(AppError::Unauthorized) };
    if !auth::verify_password(&b.password, &hash) {
        return Err(AppError::Unauthorized);
    }
    if status != "active" {
        return Err(AppError::Forbidden("conta suspensa".into()));
    }
    let token = auth::create_session(&st.db, id).await?;
    let user = load_user(&st, id).await?;
    Ok(Json(json!({ "token": token, "user": user })))
}

/// Validade do código de recuperação.
const RESET_MINUTES: i64 = 15;
/// Tentativas erradas antes de o código ser descartado.
const RESET_MAX_ATTEMPTS: i32 = 5;
/// Pedidos de código por conta, por hora.
const RESET_MAX_PER_HOUR: i64 = 5;

#[derive(Deserialize)]
pub struct ForgotBody {
    pub email: String,
}

#[derive(Deserialize)]
pub struct ResetBody {
    pub email: String,
    pub code: String,
    pub password: String,
}

/// Envia por email um código de 6 dígitos para trocar a senha.
///
/// Responde sempre igual, exista a conta ou não, para não revelar quem tem cadastro; o
/// envio roda em segundo plano para o tempo de resposta também não denunciar.
pub async fn forgot_password(State(st): State<AppState>, Json(b): Json<ForgotBody>) -> AppResult<Json<Value>> {
    let Some(mailer) = st.mailer.clone() else {
        return Err(AppError::Unavailable("o envio de email não está configurado neste servidor".into()));
    };
    let email = auth::normalize_email(&b.email);
    if !email.contains('@') {
        return Err(AppError::BadRequest("informe um email válido".into()));
    }
    tokio::spawn(async move {
        if let Err(e) = send_reset_code(&st, &mailer, &email).await {
            tracing::error!(error = ?e, "falha ao enviar código de recuperação de senha");
        }
    });
    Ok(Json(json!({ "ok": true, "expires_in_minutes": RESET_MINUTES })))
}

async fn send_reset_code(st: &AppState, mailer: &crate::mail::Mailer, email: &str) -> anyhow::Result<()> {
    let user: Option<(Uuid, String)> =
        sqlx::query_as("SELECT id, name FROM users WHERE email = $1 AND status = 'active'")
            .bind(email)
            .fetch_optional(&st.db)
            .await?;
    let Some((user_id, name)) = user else { return Ok(()) };

    let (last_hour, last_minute): (i64, i64) = sqlx::query_as(
        "SELECT count(*) FILTER (WHERE created_at > now() - interval '1 hour'),
                count(*) FILTER (WHERE created_at > now() - interval '1 minute')
         FROM password_resets WHERE user_id = $1",
    )
    .bind(user_id)
    .fetch_one(&st.db)
    .await?;
    if last_hour >= RESET_MAX_PER_HOUR || last_minute > 0 {
        tracing::warn!(%user_id, "pedido de recuperação de senha ignorado pelo limite");
        return Ok(());
    }

    let code = auth::new_reset_code();
    let id = Uuid::new_v4();
    let mut tx = st.db.begin().await?;
    // Só o código mais novo vale.
    sqlx::query("UPDATE password_resets SET used_at = now() WHERE user_id = $1 AND used_at IS NULL")
        .bind(user_id)
        .execute(&mut *tx)
        .await?;
    sqlx::query("INSERT INTO password_resets (id, user_id, code_hash, expires_at) VALUES ($1, $2, $3, now() + make_interval(mins => $4))")
        .bind(id)
        .bind(user_id)
        .bind(auth::hash_reset_code(user_id, &code))
        .bind(RESET_MINUTES as i32)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;

    let (html, text) = crate::mail::password_reset(&name, &code, RESET_MINUTES);
    let sent = mailer
        .send(
            &st.http,
            crate::mail::Email { to: email, subject: &format!("{code} é o seu código do Multua"), html, text },
            &format!("password-reset-{id}"),
        )
        .await;
    if let Err(e) = sent {
        // Sem email, o código não serve para nada: libera um novo pedido logo.
        sqlx::query("DELETE FROM password_resets WHERE id = $1").bind(id).execute(&st.db).await?;
        return Err(e);
    }
    auth::audit(&st.db, Some(user_id), "user.password_reset_requested", Some(user_id.to_string()), json!({})).await;
    Ok(())
}

/// Troca a senha com o código recebido por email, encerra as outras sessões e já entra.
pub async fn reset_password(State(st): State<AppState>, Json(b): Json<ResetBody>) -> AppResult<Json<Value>> {
    let invalid = || AppError::BadRequest("código inválido ou expirado".into());
    let email = auth::normalize_email(&b.email);
    let code: String = b.code.chars().filter(|c| c.is_ascii_digit()).collect();
    if code.len() != 6 {
        return Err(invalid());
    }
    if b.password.chars().count() < 8 {
        return Err(AppError::BadRequest("a senha precisa ter pelo menos 8 caracteres".into()));
    }

    let mut tx = st.db.begin().await?;
    // FOR UPDATE: duas tentativas ao mesmo tempo não usam o mesmo código nem furam o limite.
    let pending: Option<(Uuid, Uuid, String, i32)> = sqlx::query_as(
        "SELECT r.id, r.user_id, r.code_hash, r.attempts
         FROM password_resets r JOIN users u ON u.id = r.user_id
         WHERE u.email = $1 AND u.status = 'active' AND r.used_at IS NULL AND r.expires_at > now()
         ORDER BY r.created_at DESC LIMIT 1
         FOR UPDATE OF r",
    )
    .bind(&email)
    .fetch_optional(&mut *tx)
    .await?;
    let Some((reset_id, user_id, code_hash, attempts)) = pending else { return Err(invalid()) };

    if auth::hash_reset_code(user_id, &code) != code_hash {
        let attempts = attempts + 1;
        sqlx::query("UPDATE password_resets SET attempts = $2, used_at = CASE WHEN $2 >= $3 THEN now() END WHERE id = $1")
            .bind(reset_id)
            .bind(attempts)
            .bind(RESET_MAX_ATTEMPTS)
            .execute(&mut *tx)
            .await?;
        tx.commit().await?;
        if attempts >= RESET_MAX_ATTEMPTS {
            return Err(AppError::BadRequest("código errado muitas vezes; peça um novo".into()));
        }
        return Err(invalid());
    }

    sqlx::query("UPDATE password_resets SET used_at = now() WHERE id = $1")
        .bind(reset_id)
        .execute(&mut *tx)
        .await?;
    sqlx::query("UPDATE users SET password_hash = $2 WHERE id = $1")
        .bind(user_id)
        .bind(auth::hash_password(&b.password)?)
        .execute(&mut *tx)
        .await?;
    // Quem estava logado com a senha antiga sai de todos os aparelhos.
    sqlx::query("DELETE FROM sessions WHERE user_id = $1")
        .bind(user_id)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;

    auth::audit(&st.db, Some(user_id), "user.password_reset", Some(user_id.to_string()), json!({})).await;
    let token = auth::create_session(&st.db, user_id).await?;
    let user = load_user(&st, user_id).await?;
    Ok(Json(json!({ "token": token, "user": user })))
}

pub async fn logout(State(st): State<AppState>, headers: HeaderMap) -> AppResult<Json<Value>> {
    if let Some(token) = auth::bearer_token(&headers) {
        sqlx::query("DELETE FROM sessions WHERE token_hash = $1")
            .bind(auth::hash_token(token))
            .execute(&st.db)
            .await?;
    }
    Ok(Json(json!({ "ok": true })))
}

pub async fn me(AuthUser(user): AuthUser) -> Json<User> {
    // Não acorda a GPU: abrir o app só para ler ou escrever não precisa de voz. Cada partida
    // da GPU custa ~2 min carregando a voz mais até 15 min ociosa; quem acorda é POST /warm.
    Json(user)
}

pub async fn load_user(st: &AppState, id: Uuid) -> AppResult<User> {
    sqlx::query_as("SELECT id, email, name, role, status, identity_status, created_at FROM users WHERE id = $1")
        .bind(id)
        .fetch_optional(&st.db)
        .await?
        .ok_or(AppError::NotFound)
}

/// O app chama ao abrir uma tela que usa voz (Conversar, Sua voz, Estúdio): acorda a GPU
/// em segundo plano para a ligação não esperar a partida a frio.
pub async fn warm(State(st): State<AppState>, AuthUser(_user): AuthUser) -> Json<Value> {
    crate::warmup::wake(&st);
    Json(json!({ "ok": true }))
}
