//! O perfil da voz melhora com o uso: depois de cada ligação, as falas novas que
//! são da pessoa e estão limpas disputam lugar no perfil. O perfil novo só vale se
//! ficar mais parecido que o atual, e a ligação em curso segue com o que começou.

use std::collections::HashMap;

use axum::Json;
use axum::extract::State;
use chrono::{DateTime, Utc};
use serde::Serialize;
use serde_json::json;
use uuid::Uuid;

use super::clone::require_clone;
use super::live::{self, Clip};
use crate::AppState;
use crate::auth::{self, AuthUser};
use crate::error::{AppError, AppResult};

/// Fala limpa tem 25 dB ou mais entre voz e fundo; com ruído alto, cerca de 15
/// (medido com as gravações do iPhone).
const MIN_SNR_DB: f64 = 20.0;
/// O mesmo corte da separação de vozes (abaixo disso, ou é outra pessoa ou silêncio).
const MIN_SCORE: f64 = 0.4;
/// Trechos conferidos por vez: o resto fica para a próxima ligação.
const PER_RUN: i64 = 12;
/// Menos que isso é variação da medida, não melhora.
const MIN_GAIN: f64 = 0.005;

#[derive(Serialize, sqlx::FromRow)]
pub struct Version {
    pub id: Uuid,
    #[serde(skip)]
    pub clip_ids: Vec<Uuid>,
    pub seconds: f32,
    pub before: f32,
    pub similarity: f32,
    pub created_at: DateTime<Utc>,
}

/// Versão em uso, ou a que a ligação já vinha usando (`pinned`).
pub async fn current(st: &AppState, clone_id: Uuid, pinned: Option<Uuid>) -> AppResult<Option<Version>> {
    Ok(sqlx::query_as(
        "SELECT id, clip_ids, seconds, before, similarity, created_at FROM voice_versions
         WHERE clone_id = $1 AND ($2::uuid IS NULL OR id = $2) ORDER BY created_at DESC LIMIT 1",
    )
    .bind(clone_id)
    .bind(pinned)
    .fetch_optional(&st.db)
    .await?)
}

pub async fn versions(State(st): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Vec<Version>>> {
    let c = require_clone(&st, u.id).await?;
    Ok(Json(
        sqlx::query_as(
            "SELECT id, clip_ids, seconds, before, similarity, created_at FROM voice_versions
             WHERE clone_id = $1 ORDER BY created_at DESC LIMIT 12",
        )
        .bind(c.id)
        .fetch_all(&st.db)
        .await?,
    ))
}

/// Um trecho com o que a separação de vozes mediu.
pub struct Candidate {
    pub clip: Clip,
    pub score: f64,
    pub snr: f64,
}

/// Do melhor para o pior: os que a pessoa marcou, depois os que são comprovadamente
/// dela e limpos, dos mais parecidos com ela aos menos.
fn ranked(mut all: Vec<Candidate>) -> Vec<Clip> {
    all.retain(|c| {
        let marked = c.clip.chosen == Some(true);
        c.clip.chosen != Some(false) && !c.clip.other && (marked || c.snr >= MIN_SNR_DB && c.score >= MIN_SCORE) && live::wav_seconds(&c.clip.data) >= 1.5
    });
    all.sort_by(|a, b| {
        let mark = |c: &Candidate| c.clip.chosen == Some(true);
        mark(b).cmp(&mark(a)).then(b.score.total_cmp(&a.score))
    });
    all.into_iter().map(|c| c.clip).collect()
}

/// Confere as falas novas e, se o perfil com os melhores trechos ficar mais
/// parecido com a pessoa que o atual, passa a usar. O app chama ao fim da ligação.
pub async fn refresh(State(st): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<serde_json::Value>> {
    let c = require_clone(&st, u.id).await?;
    live::check_own_voice(&st, &u, &c, "perfil da voz").await?;
    let inf = st.inference.as_ref().ok_or_else(|| AppError::Unavailable("serviço de voz desligado".into()))?;
    let checked = super::media::sort_new(&st, c.id, PER_RUN).await?;
    let now = current(&st, c.id, None).await?;
    if checked.total() == 0 && now.is_some() {
        return Ok(Json(json!({ "updated": false })));
    }

    type Row = (Uuid, Vec<u8>, Option<bool>, f64, f64);
    let rows: Vec<Row> = sqlx::query_as(
        "SELECT id, data, (meta->>'use')::bool, (meta->>'speaker_score')::float8, (meta->>'snr_db')::float8
         FROM media_references
         WHERE clone_id = $1 AND kind = 'voice' AND meta ? 'snr_db' AND meta->>'speaker' <> 'other'
         ORDER BY (meta->>'use')::bool IS TRUE DESC, (meta->>'speaker_score')::float8 DESC LIMIT 60",
    )
    .bind(c.id)
    .fetch_all(&st.db)
    .await?;
    let best = ranked(
        rows.into_iter()
            .map(|(id, data, chosen, score, snr)| Candidate {
                clip: Clip { id, data, transcript: None, source: String::new(), chosen, other: false, recent: false },
                score,
                snr,
            })
            .collect(),
    );
    let next = live::fill_profile(best.clone());
    let old = live::load_own_clips(&st, c.id, now.as_ref()).await?;
    let old = live::pick_profile(&old);
    if next.is_empty() || old.is_empty() || ids(&next) == ids(&old) && now.is_some() {
        return Ok(Json(json!({ "updated": false })));
    }

    // A régua são trechos dela que não estão em nenhum dos dois perfis; sem isso, o
    // perfil que contém a régua ganharia sempre.
    let (a, b) = (ids(&old), ids(&next));
    let mut ruler: Vec<Clip> = best.iter().filter(|c| !a.contains(&c.id) && !b.contains(&c.id)).take(6).cloned().collect();
    if ruler.len() < 3 {
        ruler = best;
        ruler.truncate(12);
    }
    let (clips, sets) = index(&[&old, &next, &ruler]);
    let scores = inf
        .voice_evaluate(&clips, &sets[..2], &sets[2])
        .await
        .map_err(|e| AppError::Unavailable(format!("a medida da voz não respondeu: {}", e.to_string().chars().take(160).collect::<String>())))?;
    let [before, after] = scores[..] else {
        return Err(AppError::Unavailable("a medida da voz voltou incompleta".into()));
    };
    let better = after >= before + MIN_GAIN;
    // Na primeira vez, guarda o vencedor: é o ponto de partida da evolução.
    if better || now.is_none() {
        let (chosen, similarity) = if better { (&next, after) } else { (&old, before) };
        sqlx::query("INSERT INTO voice_versions (id, clone_id, clip_ids, seconds, before, similarity) VALUES ($1, $2, $3, $4, $5, $6)")
            .bind(Uuid::new_v4())
            .bind(c.id)
            .bind(ids(chosen))
            .bind(chosen.iter().map(|c| live::wav_seconds(&c.data)).sum::<f32>())
            .bind(before as f32)
            .bind(similarity as f32)
            .execute(&st.db)
            .await?;
    }
    auth::audit(&st.db, Some(u.id), "voice.refresh", Some(c.id.to_string()), json!({ "updated": better, "before": before, "after": after })).await;
    Ok(Json(json!({ "updated": better, "before": before, "after": after })))
}

fn ids(clips: &[Clip]) -> Vec<Uuid> {
    let mut v: Vec<Uuid> = clips.iter().map(|c| c.id).collect();
    v.sort();
    v
}

/// Junta os grupos sem repetir áudio: os trechos e, por grupo, a posição de cada um.
fn index(groups: &[&Vec<Clip>]) -> (Vec<Vec<u8>>, Vec<Vec<usize>>) {
    let mut at: HashMap<Uuid, usize> = HashMap::new();
    let mut clips = Vec::new();
    let sets = groups
        .iter()
        .map(|g| {
            g.iter()
                .map(|c| {
                    *at.entry(c.id).or_insert_with(|| {
                        clips.push(c.data.clone());
                        clips.len() - 1
                    })
                })
                .collect()
        })
        .collect();
    (clips, sets)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cand(score: f64, snr: f64, chosen: Option<bool>, other: bool) -> Candidate {
        let clip = Clip { id: Uuid::new_v4(), data: live::tests::wav(4.0), transcript: None, source: "calls".into(), chosen, other, recent: false };
        Candidate { clip, score, snr }
    }

    #[test]
    fn only_clean_own_clips_enter_and_best_come_first() {
        let (low, high) = (cand(0.6, 30.0, None, false), cand(0.8, 30.0, None, false));
        // Marcado entra mesmo com ruído: a escolha da pessoa vale mais.
        let marked = cand(0.5, 10.0, Some(true), false);
        let expected = vec![marked.clip.id, high.clip.id, low.clip.id];
        let got = ranked(vec![low, cand(0.9, 12.0, None, false), high, cand(0.9, 40.0, None, true), cand(0.9, 40.0, Some(false), false), marked]);
        assert_eq!(got.iter().map(|c| c.id).collect::<Vec<_>>(), expected);
    }

    #[test]
    fn shared_clips_are_sent_once() {
        let v: Vec<Clip> = (0..3).map(|_| cand(0.7, 30.0, None, false).clip).collect();
        let (clips, sets) = index(&[&vec![v[0].clone(), v[1].clone()], &vec![v[1].clone(), v[2].clone()]]);
        assert_eq!(clips.len(), 3);
        assert_eq!(sets, vec![vec![0, 1], vec![1, 2]]);
    }
}
