"""API HTTP do serviço de inferência. Só a API do Multua fala com ele (token compartilhado)."""

from __future__ import annotations

import base64
import hmac
import os
import subprocess
import tempfile
from pathlib import Path

from fastapi import Depends, FastAPI, Header, HTTPException
from pydantic import BaseModel, Field
from starlette.concurrency import run_in_threadpool

from . import marking
from .backends import decode_audio, decode_image, load_backend

app = FastAPI(title="Multua inference", version="0.1.0")
backend = load_backend()
TOKEN = os.environ.get("INFERENCE_TOKEN", "")


def auth(authorization: str | None = Header(default=None)) -> None:
    if not TOKEN:
        return
    given = (authorization or "").removeprefix("Bearer ").strip()
    if not hmac.compare_digest(given, TOKEN):
        raise HTTPException(401, "token inválido")


class Out(BaseModel):
    mime: str
    data_b64: str


class VoiceIn(BaseModel):
    text: str = Field(min_length=1, max_length=2000)
    language: str = "Portuguese"
    ref_audio_b64: str
    ref_text: str | None = None
    clone_id: str | None = None


class ImageIn(BaseModel):
    prompt: str = Field(min_length=1, max_length=2000)
    ref_images_b64: list[str] = Field(default_factory=list, max_length=4)
    width: int = Field(default=1024, ge=256, le=1536)
    height: int = Field(default=1024, ge=256, le=1536)
    seed: int = 0
    clone_id: str | None = None


class VideoIn(BaseModel):
    text: str = Field(min_length=1, max_length=1200)
    language: str = "Portuguese"
    ref_audio_b64: str
    ref_text: str | None = None
    face_b64: str
    clone_id: str | None = None


class TranscribeIn(BaseModel):
    audio_b64: str
    language: str | None = "pt"


def b64(data: bytes) -> str:
    return base64.b64encode(data).decode()


@app.get("/health")
def health() -> dict:
    return {"ok": True, "backend": backend.name, "modalities": backend.capabilities()}


@app.post("/v1/voice", dependencies=[Depends(auth)])
async def voice(body: VoiceIn) -> Out:
    audio = await run_in_threadpool(backend.voice, body.text, body.language, decode_audio(body.ref_audio_b64), body.ref_text)
    return Out(mime="audio/wav", data_b64=b64(marking.mark_wav(audio.wav_bytes(), body.clone_id)))


@app.post("/v1/image", dependencies=[Depends(auth)])
async def image(body: ImageIn) -> Out:
    if not backend.capabilities()["image"]:
        raise HTTPException(503, "geração de imagem precisa de GPU")
    refs = [decode_image(r) for r in body.ref_images_b64]
    img = await run_in_threadpool(backend.image, body.prompt, refs, body.width // 16 * 16, body.height // 16 * 16, body.seed)
    return Out(mime="image/png", data_b64=b64(marking.mark_png(img, body.clone_id)))


@app.post("/v1/video", dependencies=[Depends(auth)])
async def video(body: VideoIn) -> Out:
    if not backend.capabilities()["video"]:
        raise HTTPException(503, "geração de vídeo indisponível (falta ffmpeg)")
    audio = await run_in_threadpool(backend.voice, body.text, body.language, decode_audio(body.ref_audio_b64), body.ref_text)
    mp4 = await run_in_threadpool(backend.lipsync, decode_image(body.face_b64), audio)
    return Out(mime="video/mp4", data_b64=b64(_mark_mp4(mp4, body.clone_id)))


@app.post("/v1/transcribe", dependencies=[Depends(auth)])
async def transcribe(body: TranscribeIn) -> dict:
    text = await run_in_threadpool(backend.transcribe, decode_audio(body.audio_b64), body.language)
    return {"text": text}


def _mark_mp4(mp4: bytes, clone_id: str | None) -> bytes:
    with tempfile.TemporaryDirectory() as tmp:
        p = Path(tmp)
        (p / "in.mp4").write_bytes(mp4)
        subprocess.run(
            ["ffmpeg", "-y", "-loglevel", "error", "-i", "in.mp4", "-c", "copy",
             "-metadata", f"comment={marking.label(clone_id)}", "out.mp4"],
            cwd=p, check=True,
        )
        return (p / "out.mp4").read_bytes()
