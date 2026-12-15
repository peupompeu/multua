use axum::Router;
use axum::routing::{delete, get, patch, post, put};

use crate::AppState;

mod absorb;
mod accounts;
mod admin;
pub mod chat;
pub mod clone;
mod connectors;
mod consent;
mod finetune;
mod integrations;
mod interview;
mod live;
mod media;
mod voices;

pub fn router(state: AppState) -> Router {
    Router::new()
        .route("/health", get(|| async { "ok" }))
        // Conta
        .route("/auth/signup", post(accounts::signup))
        .route("/auth/login", post(accounts::login))
        .route("/auth/logout", post(accounts::logout))
        .route("/auth/password/forgot", post(accounts::forgot_password))
        .route("/auth/password/reset", post(accounts::reset_password))
        .route("/me", get(accounts::me))
        .route("/warm", post(accounts::warm))
        .route("/me/identity-verification", post(consent::request_verification))
        // Clone do usuário
        .route("/clone", get(clone::get_mine).post(clone::create).patch(clone::update).delete(clone::remove))
        .route("/clone/samples", get(clone::list_samples).post(clone::add_sample))
        .route("/clone/samples/{id}", delete(clone::delete_sample))
        .route("/clone/train", post(clone::train))
        .route("/clone/system-prompt", get(clone::system_prompt))
        // Aprendizado passivo
        .route("/clone/interview/start", post(interview::start))
        .route("/clone/interview/turn", post(interview::turn))
        .route("/clone/interview/finish", post(interview::finish))
        .route("/speak", post(interview::speak))
        .route("/clone/live/say", post(live::say))
        .route("/clone/live/stream", post(live::stream))
        .route("/clone/live/turn", post(live::turn))
        .route("/speech/transcribe", post(live::transcribe))
        .route("/clone/sources", get(absorb::list))
        .route("/clone/sources/{id}", axum::routing::put(absorb::toggle).delete(absorb::forget))
        .route("/clone/sources/{id}/import", post(absorb::import))
        .route("/clone/reading-script", get(absorb::reading_script))
        .route("/clone/voice", post(absorb::voice))
        .route("/clone/face/scan", post(absorb::face_scan))
        .route("/clone/face/photos", post(absorb::face_photos))
        // Vozes de outras pessoas (com o consentimento gravado por elas)
        .route("/clone/voice/finetune", get(finetune::get).post(finetune::train))
        .route("/clone/voice/finetune/status", get(finetune::status))
        .route("/clone/voice/finetune/compare", post(finetune::compare))
        .route("/clone/voice/finetune/choice", put(finetune::choose))
        .route("/clone/voice/finetune/{variant}", delete(finetune::remove))
        .route("/clone/voices", get(voices::list).post(voices::create))
        .route("/clone/voices/{id}", delete(voices::remove))
        .route("/clone/voices/{id}/script", get(voices::script))
        .route("/clone/voices/{id}/samples", post(voices::add_sample))
        // Conversas
        .route("/clone/conversations", get(chat::list_conversations).post(chat::create_conversation))
        .route("/conversations/{id}/messages", get(chat::list_messages).post(chat::send_message))
        // Consentimento e mídia
        .route("/clone/privacy", post(interview::privacy))
        .route("/clone/consents", get(consent::list).post(consent::grant))
        .route("/clone/consents/{modality}", delete(consent::revoke))
        .route("/clone/media", get(media::list).post(media::generate))
        .route("/clone/media/{id}/file", get(media::file))
        .route("/clone/references", get(media::list_references).post(media::add_reference))
        .route("/clone/references/{id}", delete(media::delete_reference).patch(media::choose_reference))
        .route("/clone/references/{id}/data", get(media::reference_data))
        .route("/clone/voice/sort", post(media::sort_voices))
        // Canais
        .route("/channels", get(integrations::catalog))
        .route("/clone/integrations", get(integrations::list).post(integrations::connect))
        .route("/clone/integrations/{id}", patch(integrations::update).delete(connectors::disconnect))
        .route("/clone/integrations/{id}/sync", post(connectors::sync_now))
        .route("/clone/integrations/whatsapp/credentials", post(connectors::whatsapp_credentials))
        .route("/clone/connect/{channel}", get(connectors::authorize))
        .route("/oauth/{provider}/callback", get(connectors::oauth_callback))
        .route("/clone/drafts", get(connectors::list_drafts))
        .route("/clone/drafts/{id}/approve", post(connectors::approve_draft))
        .route("/clone/drafts/{id}/discard", post(connectors::discard_draft))
        .route("/webhooks/slack", post(connectors::slack_webhook))
        .route("/webhooks/whatsapp", get(connectors::whatsapp_verify).post(connectors::whatsapp_webhook))
        .route("/runtime", get(integrations::runtime))
        // Backoffice
        .route("/admin/stats", get(admin::stats))
        .route("/admin/users", get(admin::list_users))
        .route("/admin/users/{id}", patch(admin::update_user))
        .route("/admin/verifications", get(admin::list_verifications))
        .route("/admin/verifications/{id}", post(admin::review_verification))
        .route("/admin/clones", get(admin::list_clones))
        .route("/admin/media-jobs", get(admin::list_media_jobs))
        .route("/admin/audit", get(admin::list_audit))
        .route("/admin/integrations", get(admin::list_integrations))
        .route("/admin/voice-profiles", get(admin::list_voice_profiles))
        .route("/admin/voice-profiles/{id}/consent-audio", get(admin::voice_consent_audio))
        .with_state(state)
}
