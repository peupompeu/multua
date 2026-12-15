"""Rotas do treino fino da voz (só no Mac, motor MLX). Ver finetune.py.

POST   /v1/voice/finetune                     treina uma ou mais variantes (fila, uma por vez)
GET    /v1/voice/finetune/{voz}               estado de cada variante (progresso, medidas)
DELETE /v1/voice/finetune/{voz}/{variante}    cancela o treino ou apaga a voz treinada
POST   /v1/voice/finetune/{voz}/compare       as mesmas frases numa variante (ou na voz
                                              atual), com a nota de timbre e de clareza
"""

from __future__ import annotations

import threading
from collections.abc import Iterator

import numpy as np
from fastapi import APIRouter, HTTPException
from pydantic import BaseModel, Field
from starlette.concurrency import run_in_threadpool

from . import finetune
from .backends import Audio, decode_audio
from .clean import clean
from .live import _resample, _trim

router = APIRouter()
jobs = finetune.Jobs()

# Estimativas antes do primeiro treino (MacBook Air M4, 24 GB, 25 min de fala). Depois
# dele a tela mostra o tempo, a memória e o tamanho medidos.
ESTIMATES = {
    "0.6b-lora": {"minutes": 25, "memory_gb": 5, "disk_mb": 40},
    "0.6b-full": {"minutes": 35, "memory_gb": 8, "disk_mb": 700},
    "1.7b-lora": {"minutes": 60, "memory_gb": 9, "disk_mb": 80},
    "1.7b-full": {"minutes": 90, "memory_gb": 18, "disk_mb": 1700},
}


class TunedVoices:
    """A voz treinada que a ligação está usando (uma carregada por vez)."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._key: tuple[str, str] | None = None
        self._model = None
        self._language = "portuguese"
        self.gen_lock: threading.Lock | None = None

    def drop(self, voice: str | None = None) -> None:
        with self._lock:
            if voice is None or (self._key and self._key[0] == voice):
                self._key, self._model = None, None

    def _get(self, voice: str, variant: str):
        with self._lock:
            if self._key != (voice, variant):
                self._model = None
                path = finetune.voice_dir(voice, variant)
                m = finetune.meta(path)
                if m is None:
                    raise HTTPException(404, "voz treinada não encontrada")
                self._model = finetune.load_tuned(path)
                self._language = m.get("language", "portuguese")
                self._key = (voice, variant)
            return self._model, self._language

    def stream(self, voice: str, variant: str, text: str) -> Iterator[Audio]:
        model, language = self._get(voice, variant)
        sr = int(getattr(model, "sample_rate", 24000))
        lock = self.gen_lock or threading.Lock()
        with lock:
            for r in model.generate(
                text=text, voice=finetune.SPEAKER, lang_code=language, stream=True, streaming_interval=0.32
            ):
                if r.audio is None:
                    continue
                chunk = np.asarray(r.audio, dtype=np.float32).reshape(-1)
                if chunk.size:
                    yield Audio(chunk, int(getattr(r, "sample_rate", 0) or sr))

    def say(self, voice: str, variant: str, text: str) -> Audio:
        parts = list(self.stream(voice, variant, text))
        if not parts:
            raise HTTPException(500, "a voz não gerou áudio")
        return Audio(np.concatenate([p.samples for p in parts]), parts[0].sr)


tuned = TunedVoices()

# Preenchidos pelo app.py (evita importar o app aqui). O token vem na inclusão do
# router (dependencies=[Depends(auth)]).
_live = [None]
_backend = [None]


def setup(live, backend) -> None:
    _live[0], _backend[0] = live, backend
    tuned.gen_lock = live._gen
    # Antes de cada treino: solta a voz treinada da memória (o treino precisa dela).
    jobs.before_train = tuned.drop


def _engine_ok() -> None:
    live = _live[0]
    if live is None or live.engine != "mlx":
        raise HTTPException(503, "o treino fino roda só no Mac (motor MLX)")


class TrainClip(BaseModel):
    audio_b64: str
    text: str = Field(min_length=1, max_length=1000)


class TrainIn(BaseModel):
    voice: str = Field(min_length=1, max_length=64)
    variants: list[str] = Field(min_length=1, max_length=4)
    clips: list[TrainClip] = Field(min_length=1, max_length=800)
    language: str = "portuguese"


def _clip(c: TrainClip) -> finetune.Clip:
    a = decode_audio(c.audio_b64)
    a = _resample(clean(_trim(a)), 24000)
    return finetune.Clip(a.samples.astype(np.float32), c.text)


@router.post("/v1/voice/finetune")
async def start(body: TrainIn) -> dict:
    _engine_ok()
    for v in body.variants:
        if v not in finetune.VARIANTS:
            raise HTTPException(422, f"variante deve ser uma de {sorted(finetune.VARIANTS)}")
    clips = await run_in_threadpool(lambda: finetune.usable([_clip(c) for c in body.clips]))
    minutes = finetune.total_minutes(clips)
    if minutes < finetune.MIN_TOTAL_MINUTES:
        raise HTTPException(422, f"precisa de pelo menos {finetune.MIN_TOTAL_MINUTES:.0f} min de fala (tem {minutes:.1f})")
    jobs.submit(body.voice, body.variants, clips, body.language)
    return {"variants": jobs.status(body.voice), "minutes": round(minutes, 1), "clips": len(clips)}


@router.get("/v1/voice/finetune/{voice}")
def status(voice: str) -> dict:
    live = _live[0]
    return {
        "available": live is not None and live.engine == "mlx",
        "busy": jobs.busy(),
        "variants": jobs.status(voice),
        "estimates": ESTIMATES,
        "min_minutes": finetune.MIN_TOTAL_MINUTES,
    }


@router.delete("/v1/voice/finetune/{voice}/{variant}")
def delete(voice: str, variant: str) -> dict:
    if variant not in finetune.VARIANTS:
        raise HTTPException(404, "variante desconhecida")
    jobs.cancel(voice, variant)
    tuned.drop(voice)
    finetune.remove(voice, variant)
    return {"variants": jobs.status(voice)}


class CompareIn(BaseModel):
    # Variante treinada, ou "atual" (a voz de hoje, pelo perfil e pelos trechos).
    variant: str
    sentences: list[str] = Field(default_factory=lambda: list(finetune.COMPARE_SENTENCES), max_length=8)
    # Trechos da pessoa: dão o timbre de referência da nota e, em "atual", a voz.
    voice_key: str | None = None
    refs: list[TrainClip] = Field(default_factory=list, max_length=8)
    profile_b64: list[str] = Field(default_factory=list, max_length=16)


@router.post("/v1/voice/finetune/{voice}/compare")
async def compare(voice: str, body: CompareIn) -> dict:
    _engine_ok()
    live = _live[0]
    backend = _backend[0]
    if body.variant != "atual" and body.variant not in finetune.VARIANTS:
        raise HTTPException(422, "variante desconhecida")
    if jobs.busy():
        raise HTTPException(409, "treino em andamento")

    def run() -> list[dict]:
        if body.variant == "atual":
            key = body.voice_key or f"ft-{voice}"
            if body.refs:
                live.remember_clips(key, [(decode_audio(r.audio_b64), r.text) for r in body.refs])
                live.remember_profile(key, [decode_audio(b) for b in body.profile_b64])
            elif not live.knows(key):
                raise HTTPException(409, "voz_desconhecida")

            def say(text: str) -> Audio:
                return live.say(key, text)
        else:

            def say(text: str) -> Audio:
                return tuned.say(voice, body.variant, text)

        ref = _reference(live, body)
        out = []
        for text in body.sentences:
            a = say(text)
            item = {"text": text, "wav_b64": _b64(a.wav_bytes()), "seconds": round(len(a.samples) / a.sr, 2)}
            if ref is not None:
                item["similarity"] = round(finetune.similarity(_embed(live, a), ref), 3)
            try:
                item["wer"] = finetune.word_error_rate(text, backend.transcribe(a, "pt"))
            except Exception:  # noqa: BLE001 sem transcrição, fica sem a nota
                pass
            out.append(item)
        return out

    return {"variant": body.variant, "items": await run_in_threadpool(run)}


def _embed(live, a: Audio) -> np.ndarray:
    model = live._load_mlx()
    import mlx.core as mx

    with live._gen:
        e = model.extract_speaker_embedding(mx.array(_resample(a, 24000).samples.astype(np.float32)))
    return np.array(e.astype(mx.float32)).reshape(-1)


def _reference(live, body: CompareIn) -> np.ndarray | None:
    clips = [decode_audio(b) for b in body.profile_b64] or [decode_audio(r.audio_b64) for r in body.refs]
    clips = [c for c in clips if len(c.samples) / c.sr >= 1.0]
    if not clips:
        return None
    embs = np.stack([_embed(live, c) for c in clips])
    mean = embs.mean(axis=0)
    return mean * (np.linalg.norm(embs, axis=-1).mean() / np.linalg.norm(mean))


def _b64(data: bytes) -> str:
    import base64

    return base64.b64encode(data).decode()
