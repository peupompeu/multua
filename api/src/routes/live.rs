//! Conversa ao vivo: a pessoa fala com o próprio clone e ouve a resposta na voz
//! dela. O app manda frase a frase (enquanto o modelo de texto ainda escreve o
//! resto), e cada frase volta como WAV na voz clonada.

use axum::Json;
use axum::extract::State;
use serde::Deserialize;
use serde_json::json;
use uuid::Uuid;

use super::clone::require_clone;
use crate::AppState;
use crate::auth::{self, AuthUser};
use crate::error::{AppError, AppResult};
use crate::media::{self, Modality, PolicyInput};

#[derive(Deserialize)]
pub struct SayBody {
    pub text: String,
    /// Voz de outra pessoa (perfil com consentimento). Sem ela, a voz do dono.
    #[serde(default)]
    pub voice: Option<Uuid>,
    /// Versão do perfil com que a ligação começou (cabeçalho X-Voice-Version da
    /// primeira frase): uma versão nova não troca a voz no meio da conversa.
    #[serde(default)]
    pub version: Option<Uuid>,
}

/// Trecho de voz candidato a referência.
#[derive(Clone)]
pub struct Clip {
    pub id: Uuid,
    pub data: Vec<u8>,
    pub transcript: Option<String>,
    pub source: String,
    /// Escolha da pessoa no Estúdio: Some(true) usar, Some(false) nunca usar.
    pub chosen: Option<bool>,
    /// A separação de vozes achou outra pessoa neste trecho.
    pub other: bool,
    /// Gravado há pouco (na ligação em curso, por exemplo).
    pub recent: bool,
}

/// Duração de um WAV PCM pelo cabeçalho (0 se não der para ler).
pub fn wav_seconds(data: &[u8]) -> f32 {
    if data.len() < 12 || &data[0..4] != b"RIFF" || &data[8..12] != b"WAVE" {
        return 0.0;
    }
    let u16_at = |i: usize| u16::from_le_bytes([data[i], data[i + 1]]) as f32;
    let u32_at = |i: usize| u32::from_le_bytes([data[i], data[i + 1], data[i + 2], data[i + 3]]);
    // Percorre os blocos: o WAV gravado no iPhone traz um JUNK antes do "fmt ".
    let (mut pos, mut bytes_per_sec) = (12, 0.0);
    while pos + 8 <= data.len() {
        let (id, size) = (&data[pos..pos + 4], u32_at(pos + 4) as usize);
        let body = pos + 8;
        if id == b"fmt " && body + 16 <= data.len() {
            let (channels, rate, bits) = (u16_at(body + 2), u32_at(body + 4) as f32, u16_at(body + 14));
            bytes_per_sec = rate * channels * bits / 8.0;
        } else if id == b"data" {
            let len = size.min(data.len() - body) as f32;
            return if bytes_per_sec > 0.0 { len / bytes_per_sec } else { 0.0 };
        }
        pos = body + size + (size & 1);
    }
    0.0
}

/// Nota de um trecho como referência: fala espontânea (ligação, conversa) vale
/// mais que leitura, pergunta e exclamação trazem entonação, e trechos de 2 a 8 s
/// rendem melhor. Leitura de números e frases neutras perdem.
pub fn clip_score(c: &Clip) -> f32 {
    let secs = wav_seconds(&c.data);
    let t = c.transcript.as_deref().unwrap_or("");
    let mut s = match c.source.as_str() {
        "calls" | "interview" => 3.0,
        "voice_reading" => 1.0,
        _ => 0.5,
    };
    if t.contains('?') || t.contains('!') {
        s += 1.0;
    }
    if (2.0..=8.0).contains(&secs) {
        s += 1.0;
    } else if secs < 1.2 {
        s -= 2.0;
    }
    if t.chars().any(|ch| ch.is_ascii_digit()) {
        s -= 1.0;
    }
    if t.is_empty() {
        s -= 1.0;
    }
    s
}

/// Os trechos que podem formar a voz: se a pessoa marcou algum, só os marcados; os
/// desmarcados e os de outra pessoa nunca entram.
fn eligible(mut clips: Vec<Clip>) -> Vec<Clip> {
    let any_chosen = clips.iter().any(|c| c.chosen == Some(true));
    clips.retain(|c| if any_chosen { c.chosen == Some(true) } else { c.chosen != Some(false) && !c.other });
    // A referência não pode mudar no meio da ligação (cada fala nova da pessoa vira
    // trecho): os recentes só entram se não houver outros.
    if clips.iter().any(|c| !c.recent) {
        clips.retain(|c| !c.recent);
    }
    clips
}

/// Perfil da voz: até 12 trechos (2 min) de onde sai o timbre médio, fixo para
/// todas as frases. Os 3 de `pick_clips` só dão a entonação.
pub fn pick_profile(clips: &[Clip]) -> Vec<Clip> {
    fill_profile(eligible(clips.to_vec()))
}

/// Os primeiros trechos da lista que cabem no perfil.
pub fn fill_profile(clips: Vec<Clip>) -> Vec<Clip> {
    let mut out = Vec::new();
    let mut total = 0.0;
    for c in clips {
        let secs = wav_seconds(&c.data);
        if secs < 1.5 || total + secs > 120.0 {
            continue;
        }
        total += secs;
        out.push(c);
        if out.len() == 12 {
            break;
        }
    }
    out
}

/// Escolhe até 3 trechos variados (somando até ~10 s) para a referência: mais que
/// isso deixa cada frase mais lenta que a fala no MacBook Air (medido).
pub fn pick_clips(clips: Vec<Clip>) -> Vec<Clip> {
    let mut clips = eligible(clips);
    // Estável: em empate, fica a ordem de chegada (mais antigos primeiro).
    clips.sort_by(|a, b| clip_score(b).partial_cmp(&clip_score(a)).unwrap_or(std::cmp::Ordering::Equal));
    let mut out = Vec::new();
    let mut total = 0.0;
    for c in clips {
        let secs = wav_seconds(&c.data);
        if secs < 0.8 || (total > 0.0 && total + secs > 10.0) {
            continue;
        }
        total += secs;
        out.push(c);
        if out.len() == 3 || total >= 8.0 {
            break;
        }
    }
    out
}

/// (clone, chave da voz, trechos, perfil, nome da voz de terceiro, versão do perfil)
type Prepared = (Uuid, String, Vec<Clip>, Vec<Vec<u8>>, Option<String>, Option<Uuid>);

/// Política de voz e referência. Com `voice`, usa a voz de outra pessoa que consentiu.
async fn prepare(
    st: &AppState,
    u: &crate::auth::User,
    text: &str,
    voice: Option<Uuid>,
    pinned: Option<Uuid>,
) -> AppResult<Prepared> {
    if text.is_empty() || text.chars().count() > 600 {
        return Err(AppError::BadRequest("frase vazia ou longa demais".into()));
    }
    let c = require_clone(st, u.id).await?;
    if let Some(vid) = voice {
        // O dono da conta continua precisando da identidade verificada: ele
        // responde pelo uso. O consentimento é o que a pessoa gravou.
        let v = super::voices::load_active(st, c.id, vid, super::voices::VoiceUse::InAppCall).await?;
        if let Err(reasons) = media::check_policy(&PolicyInput {
            identity_status: &u.identity_status,
            has_active_consent: true,
            requester_is_owner: c.owner_id == u.id,
            prompt: text,
        }) {
            return Err(AppError::PolicyBlocked(reasons));
        }
        let profile = profile_data(&v.clips);
        let clips = pick_clips(v.clips);
        if clips.is_empty() {
            return Err(AppError::PolicyBlocked(vec![format!("a voz de {} não tem gravações utilizáveis", v.name)]));
        }
        let ids = clips.iter().map(|c| c.id.simple().to_string()[..8].to_string()).collect::<Vec<_>>().join("-");
        let key = format!("p{}-{ids}-{}", &v.id.simple().to_string()[..8], profile_tag(&profile));
        return Ok((c.id, key, clips, profile, Some(v.name), None));
    }
    check_own_voice(st, u, &c, text).await?;
    let version = super::evolve::current(st, c.id, pinned).await?;
    let all = load_own_clips(st, c.id, version.as_ref()).await?;
    let profile = profile_data(&all);
    let clips = pick_clips(all);
    if clips.is_empty() {
        return Err(AppError::PolicyBlocked(vec!["grave algumas frases em Sua voz para a Aura falar com ela".into()]));
    }
    let key = clips.iter().map(|c| c.id.simple().to_string()[..8].to_string()).collect::<Vec<_>>().join("-");
    let key = format!("{key}-{}", profile_tag(&profile));
    Ok((c.id, key, clips, profile, None, version.map(|v| v.id)))
}

/// A voz do dono só sai com identidade verificada e consentimento de voz em vigor.
pub async fn check_own_voice(st: &AppState, u: &crate::auth::User, c: &super::clone::Clone, text: &str) -> AppResult<()> {
    let consent: Option<(Uuid,)> = sqlx::query_as(
        "SELECT id FROM consents WHERE clone_id = $1 AND modality = $2 AND revoked_at IS NULL AND terms_version = $3",
    )
    .bind(c.id)
    .bind(Modality::Voice.as_str())
    .bind(&st.config.consent_terms_version)
    .fetch_optional(&st.db)
    .await?;
    if let Err(reasons) = media::check_policy(&PolicyInput {
        identity_status: &u.identity_status,
        has_active_consent: consent.is_some(),
        requester_is_owner: c.owner_id == u.id,
        prompt: text,
    }) {
        return Err(AppError::PolicyBlocked(reasons));
    }
    Ok(())
}

/// Os trechos do dono. Com uma versão do perfil, só os dela e os que a pessoa marcou
/// depois; assim a voz fica igual enquanto a versão for a mesma.
pub async fn load_own_clips(st: &AppState, clone_id: Uuid, version: Option<&super::evolve::Version>) -> AppResult<Vec<Clip>> {
    type Row = (Uuid, Vec<u8>, Option<String>, String, Option<bool>, Option<bool>, bool);
    let rows: Vec<Row> = sqlx::query_as(
        "SELECT id, data, transcript, source, (meta->>'use')::bool, meta->>'speaker' = 'other',
                created_at > now() - interval '30 minutes' FROM media_references
         WHERE clone_id = $1 AND kind = 'voice'
         ORDER BY (meta->>'use')::bool IS TRUE DESC, created_at ASC
         LIMIT 120",
    )
    .bind(clone_id)
    .fetch_all(&st.db)
    .await?;
    let all: Vec<Clip> = rows
        .into_iter()
        .map(|(id, data, transcript, source, chosen, other, recent)| Clip { id, data, transcript, source, chosen, other: other == Some(true), recent })
        .collect();
    Ok(match version {
        Some(v) => of_version(all, &v.clip_ids),
        None => all,
    })
}

/// Sem nenhum trecho da versão (apagados ou desmarcados), vale a lista toda.
fn of_version(all: Vec<Clip>, ids: &[Uuid]) -> Vec<Clip> {
    let picked: Vec<Clip> = all
        .iter()
        .filter(|c| c.chosen != Some(false) && !c.other && (c.chosen == Some(true) || ids.contains(&c.id)))
        .cloned()
        .map(|c| Clip { chosen: None, recent: false, ..c })
        .collect();
    if picked.is_empty() { all } else { picked }
}

fn profile_data(clips: &[Clip]) -> Vec<Vec<u8>> {
    pick_profile(clips).into_iter().map(|c| c.data).collect()
}

/// Parte da chave da voz: muda quando o perfil muda (e o serviço recalcula).
fn profile_tag(profile: &[Vec<u8>]) -> String {
    use std::hash::{Hash, Hasher};
    let mut h = std::collections::hash_map::DefaultHasher::new();
    profile.hash(&mut h);
    format!("{:08x}", h.finish() as u32)
}

fn unavailable(e: anyhow::Error) -> AppError {
    AppError::Unavailable(format!("a voz não respondeu: {}", e.to_string().chars().take(160).collect::<String>()))
}

pub async fn say(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<SayBody>) -> AppResult<axum::response::Response> {
    use axum::http::header;
    let text = b.text.trim();
    let (clone_id, key, clips, profile, voice_name, _) = prepare(&st, &u, text, b.voice, b.version).await?;
    let refs: Vec<(&[u8], Option<&str>)> = clips.iter().map(|c| (c.data.as_slice(), c.transcript.as_deref())).collect();
    let inf = st.inference.as_ref().ok_or_else(|| AppError::Unavailable("serviço de voz desligado".into()))?;
    let cid = clone_id.to_string();
    // Primeiro sem a referência (o serviço guarda a voz); se ele não conhece, manda.
    let wav = match inf.live_say(text, &key, None, &[], &cid, voice_name.as_deref()).await.map_err(unavailable)? {
        Some(w) => w,
        None => inf
            .live_say(text, &key, Some(&refs), &profile, &cid, voice_name.as_deref())
            .await
            .map_err(unavailable)?
            .ok_or_else(|| AppError::Unavailable("a voz não aceitou a referência".into()))?,
    };
    auth::audit(&st.db, Some(u.id), "live.say", Some(cid), json!({ "chars": text.chars().count(), "voice": b.voice })).await;
    axum::response::Response::builder()
        .header(header::CONTENT_TYPE, "audio/wav")
        .body(axum::body::Body::from(wav))
        .map_err(|e| AppError::Other(e.into()))
}

/// A frase na voz da pessoa em PCM 16 bits mono, em pedaços, à medida que sai
/// (cabeçalho X-Sample-Rate). É o que a ligação usa: o primeiro pedaço chega
/// antes de a frase inteira ficar pronta.
pub async fn stream(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<SayBody>) -> AppResult<axum::response::Response> {
    use axum::http::header;
    let text = b.text.trim();
    let (clone_id, key, clips, profile, voice_name, version) = prepare(&st, &u, text, b.voice, b.version).await?;
    let refs: Vec<(&[u8], Option<&str>)> = clips.iter().map(|c| (c.data.as_slice(), c.transcript.as_deref())).collect();
    let inf = st.inference.as_ref().ok_or_else(|| AppError::Unavailable("serviço de voz desligado".into()))?;
    let cid = clone_id.to_string();
    let res = match inf.live_stream(text, &key, None, &[], &cid, voice_name.as_deref()).await.map_err(unavailable)? {
        Some(r) => r,
        None => inf
            .live_stream(text, &key, Some(&refs), &profile, &cid, voice_name.as_deref())
            .await
            .map_err(unavailable)?
            .ok_or_else(|| AppError::Unavailable("a voz não aceitou a referência".into()))?,
    };
    let rate = res.headers().get("x-sample-rate").and_then(|v| v.to_str().ok()).unwrap_or("24000").to_string();
    auth::audit(&st.db, Some(u.id), "live.say", Some(cid), json!({ "chars": text.chars().count(), "stream": true, "voice": b.voice })).await;
    axum::response::Response::builder()
        .header(header::CONTENT_TYPE, "application/octet-stream")
        .header("x-sample-rate", rate)
        // Nulo = ainda sem versão: a ligação segue assim até o fim.
        .header("x-voice-version", version.unwrap_or_default().to_string())
        .body(axum::body::Body::from_stream(res.bytes_stream()))
        .map_err(|e| AppError::Other(e.into()))
}

#[derive(Deserialize)]
pub struct TurnBody {
    pub transcript: String,
    pub audio_b64: Option<String>,
    /// A ligação está com a voz de outra pessoa: quem fala ao microfone pode ser
    /// ela (numa demonstração), então nada entra no treino do clone do dono.
    #[serde(default)]
    pub voice: Option<Uuid>,
}

/// O que a pessoa falou numa ligação vira amostra de fala e, com o áudio, amostra
/// de voz espontânea (fonte "Ligações"): é a melhor referência de entonação.
pub async fn turn(State(st): State<AppState>, AuthUser(u): AuthUser, Json(b): Json<TurnBody>) -> AppResult<Json<serde_json::Value>> {
    use base64::Engine;
    let c = require_clone(&st, u.id).await?;
    if b.voice.is_some() {
        return Ok(Json(json!({ "saved": false, "reason": "ligação com voz de outra pessoa não entra no treino" })));
    }
    if !crate::absorb::is_enabled(&st, c.id, SOURCE).await? {
        return Ok(Json(json!({ "saved": false })));
    }
    let transcript = b.transcript.trim().to_string();
    if transcript.is_empty() {
        return Ok(Json(json!({ "saved": false })));
    }
    let key = format!("live-{}", Uuid::new_v4());
    crate::absorb::store(
        &st,
        c.id,
        SOURCE,
        "speech",
        vec![crate::absorb::Item { external_id: key.clone(), content: transcript.clone(), contact: None, occurred_at: Some(chrono::Utc::now()) }],
    )
    .await?;
    let mut voice = false;
    if let Some(a) = &b.audio_b64 {
        let audio = base64::engine::general_purpose::STANDARD
            .decode(a.trim())
            .map_err(|_| AppError::BadRequest("áudio inválido".into()))?;
        if audio.len() > 15 * 1024 * 1024 {
            return Err(AppError::BadRequest("áudio maior que 15 MB".into()));
        }
        let secs = wav_seconds(&audio);
        if secs >= 0.8 {
            sqlx::query(
                "INSERT INTO media_references (id, clone_id, kind, mime, data, transcript, source, external_id, meta)
                 VALUES ($1, $2, 'voice', 'audio/wav', $3, $4, $5, $6, $7)",
            )
            .bind(Uuid::new_v4())
            .bind(c.id)
            .bind(&audio)
            .bind(&transcript)
            .bind(SOURCE)
            .bind(&key)
            .bind(json!({ "seconds": secs, "live": true }))
            .execute(&st.db)
            .await?;
            // Guarda as 300 falas mais novas (~30 min): material para o treino da voz.
            sqlx::query(
                "DELETE FROM media_references WHERE id IN (
                     SELECT id FROM media_references m WHERE clone_id = $1 AND source = $2
                       AND NOT EXISTS (SELECT 1 FROM voice_versions v WHERE v.clone_id = $1 AND m.id = ANY(v.clip_ids))
                     ORDER BY created_at DESC OFFSET 300)",
            )
            .bind(c.id)
            .bind(SOURCE)
            .execute(&st.db)
            .await?;
            voice = true;
        }
    }
    crate::absorb::mark_run(&st, c.id, SOURCE, 1, None).await?;
    Ok(Json(json!({ "saved": true, "voice": voice })))
}

#[derive(Deserialize)]
pub struct TranscribeBody {
    pub audio_b64: String,
}

/// Transcreve um trecho de fala com o Whisper do serviço de inferência (no Mac,
/// local). Serve a ligação, a conversa de apresentação e a leitura de frases.
pub async fn transcribe(State(st): State<AppState>, AuthUser(_u): AuthUser, Json(b): Json<TranscribeBody>) -> AppResult<Json<serde_json::Value>> {
    use base64::Engine;
    let audio = base64::engine::general_purpose::STANDARD
        .decode(b.audio_b64.trim())
        .map_err(|_| AppError::BadRequest("áudio inválido".into()))?;
    if audio.len() > 15 * 1024 * 1024 {
        return Err(AppError::BadRequest("áudio maior que 15 MB".into()));
    }
    // Nada além do cabeçalho WAV (ou menos de 0,1 s): não houve fala.
    if audio.len() < 44 + 3200 {
        return Ok(Json(json!({ "text": "" })));
    }
    let inf = st.inference.as_ref().ok_or_else(|| AppError::Unavailable("transcrição desligada".into()))?;
    let text = inf.transcribe(&audio).await.map_err(unavailable)?;
    Ok(Json(json!({ "text": text.trim() })))
}

/// Fonte das falas da ligação: a mesma de "Ligações" (só o microfone da pessoa).
const SOURCE: &str = "calls";

#[cfg(test)]
pub mod tests {
    use super::*;

    pub fn wav(secs: f32) -> Vec<u8> {
        let rate = 16000u32;
        let n = (secs * rate as f32) as u32;
        let mut v = Vec::new();
        v.extend_from_slice(b"RIFF");
        v.extend_from_slice(&(36 + n * 2).to_le_bytes());
        v.extend_from_slice(b"WAVEfmt ");
        v.extend_from_slice(&16u32.to_le_bytes());
        v.extend_from_slice(&1u16.to_le_bytes());
        v.extend_from_slice(&1u16.to_le_bytes());
        v.extend_from_slice(&rate.to_le_bytes());
        v.extend_from_slice(&(rate * 2).to_le_bytes());
        v.extend_from_slice(&2u16.to_le_bytes());
        v.extend_from_slice(&16u16.to_le_bytes());
        v.extend_from_slice(b"data");
        v.extend_from_slice(&(n * 2).to_le_bytes());
        v.resize(44 + (n * 2) as usize, 0);
        v
    }

    fn clip(source: &str, secs: f32, t: &str) -> Clip {
        Clip { id: Uuid::new_v4(), data: wav(secs), transcript: Some(t.into()), source: source.into(), chosen: None, other: false, recent: false }
    }

    #[test]
    fn reads_wav_duration() {
        assert!((wav_seconds(&wav(3.0)) - 3.0).abs() < 0.01);
        assert_eq!(wav_seconds(b"nada"), 0.0);
        // Como o iPhone grava: um bloco JUNK entre o cabeçalho e o "fmt ".
        let plain = wav(2.0);
        let mut ios = plain[..12].to_vec();
        ios.extend_from_slice(b"JUNK");
        ios.extend_from_slice(&28u32.to_le_bytes());
        ios.extend_from_slice(&[0; 28]);
        ios.extend_from_slice(&plain[12..]);
        assert!((wav_seconds(&ios) - 2.0).abs() < 0.01);
    }

    #[test]
    fn profile_uses_many_clips_but_respects_choices() {
        let clips: Vec<Clip> = (0..20).map(|i| clip("calls", 4.0, &format!("fala {i}"))).collect();
        assert_eq!(pick_profile(&clips).len(), 12);
        let mut chosen = clip("voice_reading", 3.0, "minha");
        chosen.chosen = Some(true);
        let mut with = clips.clone();
        with.push(chosen);
        assert_eq!(pick_profile(&with).len(), 1);
        assert!(pick_profile(&[clip("calls", 1.0, "curto")]).is_empty());
    }

    #[test]
    fn version_freezes_the_voice_but_honors_later_choices() {
        let mut v: Vec<Clip> = (0..5).map(|i| clip("calls", 4.0, &format!("fala {i}"))).collect();
        v[0].recent = true; // na versão: fica, mesmo recente
        v[1].chosen = Some(false); // na versão, mas desmarcado depois
        v[2].chosen = Some(true); // fora da versão, marcado depois
        let ids = [v[0].id, v[1].id, v[3].id];
        let got: Vec<Uuid> = pick_profile(&of_version(v.clone(), &ids)).iter().map(|c| c.id).collect();
        assert_eq!(got, vec![v[0].id, v[2].id, v[3].id]);
        assert_eq!(of_version(v, &[Uuid::new_v4()]).len(), 1); // só o marcado
    }

    #[test]
    fn respects_chosen_clips() {
        let mut a = clip("calls", 4.0, "Cara, sério?");
        a.chosen = Some(false);
        let picked = pick_clips(vec![a, clip("calls", 4.0, "minha"), clip("voice_reading", 4.0, "lida")]);
        assert_eq!(picked.len(), 2);
        assert!(picked.iter().all(|c| c.chosen.is_none()));
        let mut o = clip("calls", 4.0, "outra pessoa");
        o.other = true;
        assert!(pick_clips(vec![o, clip("calls", 4.0, "eu")]).iter().all(|c| !c.other));
        // Trecho da ligação em curso não troca a referência, se houver outros.
        let mut r = clip("calls", 4.0, "Agora sim?!");
        r.recent = true;
        assert!(pick_clips(vec![r, clip("voice_reading", 4.0, "antigo")]).iter().all(|c| !c.recent));
        let mut r = clip("calls", 4.0, "só tem este");
        r.recent = true;
        assert_eq!(pick_clips(vec![r]).len(), 1);
        let mut b = clip("voice_reading", 3.0, "esta sim");
        b.chosen = Some(true);
        let picked = pick_clips(vec![clip("calls", 4.0, "Sério?!"), b]);
        assert_eq!(picked.len(), 1);
        assert_eq!(picked[0].chosen, Some(true));
    }

    #[test]
    fn prefers_spontaneous_expressive_speech() {
        let picked = pick_clips(vec![
            clip("voice_reading", 4.0, "O número é 4821."),
            clip("voice_reading", 4.0, "Hoje o dia está bonito."),
            clip("calls", 5.0, "Cara, sério? Não acredito!"),
            clip("calls", 0.5, "é"),
            clip("interview", 4.0, "Eu trabalho com produto, adoro o que faço."),
        ]);
        let sources: Vec<_> = picked.iter().map(|c| c.source.as_str()).collect();
        assert_eq!(sources[0], "calls");
        assert_eq!(sources[1], "interview");
        assert!(picked.iter().all(|c| wav_seconds(&c.data) >= 0.8));
        let total: f32 = picked.iter().map(|c| wav_seconds(&c.data)).sum();
        assert!(total <= 10.0);
        assert!(!picked.iter().any(|c| c.transcript.as_deref() == Some("O número é 4821.")));
    }
}
