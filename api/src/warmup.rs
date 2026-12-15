//! Acorda os modelos quando alguém vai precisar de voz.
//!
//! Na nuvem tudo escala a zero: sem uso, a GPU desliga e não cobra nada. O preço é a partida a frio
//! (~2 min para subir o contêiner e carregar a voz clonada). Cada partida também custa: a GPU fica
//! até 15 min ociosa antes de desligar. Por isso só o cadastro (a conversa de apresentação é falada)
//! e `POST /warm` acordam a GPU; o app chama `/warm` ao abrir uma tela com voz, não no login nem no
//! `/me`. Ao subir, a inferência carrega sozinha os modelos de `WARM_MODELS`.
//!
//! Os pedidos vão em segundo plano, nunca atrasam a resposta, e saem no máximo uma vez a cada
//! `WARM_INTERVAL` por processo, para não gerar tráfego à toa enquanto a pessoa usa o app.

use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use crate::AppState;

/// Cloud Run mantém uma instância ociosa por alguns minutos; acordar de novo antes disso é desperdício.
const WARM_INTERVAL: Duration = Duration::from_secs(120);
/// Tempo máximo esperando a partida a frio. O pedido só existe para acordar o serviço.
const WARM_TIMEOUT: Duration = Duration::from_secs(300);

static LAST_WARM: AtomicU64 = AtomicU64::new(0);

fn now_secs() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

/// Dispara o aquecimento em segundo plano, se não foi feito há pouco.
pub fn wake(st: &AppState) {
    let now = now_secs();
    let last = LAST_WARM.load(Ordering::Relaxed);
    if now.saturating_sub(last) < WARM_INTERVAL.as_secs() {
        return;
    }
    if LAST_WARM.compare_exchange(last, now, Ordering::Relaxed, Ordering::Relaxed).is_err() {
        return; // outro pedido acabou de disparar
    }

    let http = st.http.clone();
    let config = st.config.clone();
    tokio::spawn(async move {
        let mut pings = Vec::new();
        if let Some(base) = &config.inference_url {
            pings.push(("inferência", http.get(format!("{base}/health"))));
        }
        // O Vertex é gerenciado e não tem partida a frio: nada a acordar.
        if config.llm_provider != "claude" && !config.llm_base_url.is_empty() && !crate::llm::is_vertex(&config.llm_base_url) {
            let base = config.llm_base_url.trim_end_matches('/');
            let mut req = http.get(format!("{base}/v1/models"));
            if let Some(k) = &config.llm_api_key {
                req = req.bearer_auth(k);
            }
            pings.push(("modelo de texto", req));
        }
        let tasks = pings.into_iter().map(|(name, req)| async move {
            let started = std::time::Instant::now();
            match req.timeout(WARM_TIMEOUT).send().await {
                Ok(r) => tracing::info!(servico = name, status = %r.status(), ms = started.elapsed().as_millis() as u64, "aquecido"),
                Err(e) => tracing::warn!(servico = name, erro = %e, "não deu para aquecer"),
            }
        });
        futures::future::join_all(tasks).await;
    });
}
