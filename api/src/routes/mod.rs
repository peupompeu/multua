use axum::Router;
use axum::routing::{delete, get, patch, post};

use crate::AppState;

mod accounts;
mod admin;
mod chat;
mod clone;
mod consent;
mod integrations;
mod media;

pub fn router(state: AppState) -> Router {
    Router::new()
        .route("/health", get(|| async { "ok" }))
        // Conta
        .route("/auth/signup", post(accounts::signup))
        .route("/auth/login", post(accounts::login))
        .route("/auth/logout", post(accounts::logout))
        .route("/me", get(accounts::me))
        .route("/me/identity-verification", post(consent::request_verification))
        // Clone do usuário
        .route("/clone", get(clone::get_mine).post(clone::create).patch(clone::update))
        .route("/clone/samples", get(clone::list_samples).post(clone::add_sample))
        .route("/clone/samples/{id}", delete(clone::delete_sample))
        .route("/clone/train", post(clone::train))
        // Conversas
        .route("/clone/conversations", get(chat::list_conversations).post(chat::create_conversation))
        .route("/conversations/{id}/messages", get(chat::list_messages).post(chat::send_message))
        // Consentimento e mídia
        .route("/clone/consents", get(consent::list).post(consent::grant))
        .route("/clone/consents/{modality}", delete(consent::revoke))
        .route("/clone/media", get(media::list).post(media::generate))
        // Canais
        .route("/channels", get(integrations::catalog))
        .route("/clone/integrations", get(integrations::list).post(integrations::connect))
        .route("/clone/integrations/{id}", patch(integrations::update))
        .route("/webhooks/{channel}", post(integrations::webhook))
        // Backoffice
        .route("/admin/stats", get(admin::stats))
        .route("/admin/users", get(admin::list_users))
        .route("/admin/users/{id}", patch(admin::update_user))
        .route("/admin/verifications", get(admin::list_verifications))
        .route("/admin/verifications/{id}", post(admin::review_verification))
        .route("/admin/clones", get(admin::list_clones))
        .route("/admin/media-jobs", get(admin::list_media_jobs))
        .route("/admin/audit", get(admin::list_audit))
        .with_state(state)
}
