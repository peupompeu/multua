"""API HTTP do serviço de inferência. Só a API do Multua fala com ele (token compartilhado)."""

from __future__ import annotations

import base64
import hmac
import os
import subprocess
import tempfile
import time
import uuid
from pathlib import Path

from fastapi import Depends, FastAPI, Header, HTTPException
from fastapi.responses import StreamingResponse
import numpy as np
from pydantic import BaseModel, Field
from starlette.concurrency import run_in_threadpool

from . import marking, speakers
from .clean import engine as voice_clean_engine
from .live import LiveVoice, _resample
from .backends import Audio, decode_audio, decode_image, load_backend

app = FastAPI(title="Multua inference", version="0.1.0")
backend = load_backend()


# Estado do aquecimento de cada modelo: "esperando", "carregando", "pronto" ou o erro.
WARM: dict[str, str] = {}
# Último uso da voz do Multua ou da transcrição: a voz clonada só carrega com a GPU ociosa.
LAST_USE = [0.0]
IDLE_BEFORE_LIVE = float(os.environ.get("IDLE_BEFORE_LIVE", "30"))
LIVE_WAIT_MAX = float(os.environ.get("LIVE_WAIT_MAX", "90"))


live = LiveVoice(backend)


@app.on_event("startup")
def _warm_models() -> None:
    # Tudo que seria baixado ou carregado no primeiro uso é preparado já na subida,
    # em segundo plano, enquanto a pessoa entra e faz a conversa de apresentação:
    # primeiro a voz do Multua (a conversa começa falando), depois a transcrição e
    # a voz clonada. WARM_MODELS escolhe quais (padrão: todos; "none" desliga).
    if backend.name != "models":
        return
    wanted = os.environ.get("WARM_MODELS", "speak,live,transcribe,voice")
    if os.environ.get("WARM_VOICE") == "0" or wanted.strip() in ("", "none"):
        return
    order = [m.strip() for m in wanted.split(",") if m.strip()]
    for m in order:
        WARM[m] = "esperando"

    import threading

    threading.Thread(target=_warm_all, args=(order,), daemon=True).start()


def _warm_all(order: list[str]) -> None:
    loaders = {
        "speak": lambda: backend.speak("Oi.", "pf_dora", 1.0),
        "transcribe": lambda: backend._load_whisper(),
        # No Mac com MLX a voz clonada do Estúdio usa o mesmo modelo da ligação.
        # Na GPU da nuvem o Estúdio também usa o motor da ligação (CUDA graphs).
        "voice": lambda: live.load() if live.engine in ("mlx", "cuda") else backend._load_tts(),
        "image": lambda: backend._load_flux(),
        "live": lambda: live.load(),
    }
    for m in order:
        if m in ("live", "voice"):
            # Carregar o Qwen3 (~2 min) trava a GPU e o Kokoro junto: espera uma
            # pausa no uso, mas no máximo LIVE_WAIT_MAX. Esperar mais deixava a
            # ligação, que usa transcrição sem parar, sem a voz clonada por 15 min.
            WARM[m] = "esperando ociosidade"
            limit = time.time() + LIVE_WAIT_MAX
            while time.time() - LAST_USE[0] < IDLE_BEFORE_LIVE and time.time() < limit:
                time.sleep(1)
        load = loaders.get(m)
        if load is None:
            WARM[m] = "desconhecido"
            continue
        WARM[m] = "carregando"
        try:
            load()
            WARM[m] = "pronto"
        except Exception as e:  # noqa: BLE001 - aquecer é opcional; o uso tenta de novo
            WARM[m] = f"falhou: {e}"[:200]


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
    # Nome de quem é a voz, quando não é a do dono do clone (voz de terceiro
    # com consentimento gravado). Vai na marca do arquivo.
    voice_owner: str | None = Field(default=None, max_length=80)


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
    return {"ok": True, "backend": backend.name, "modalities": backend.capabilities(), "warm": WARM,
            "live": {"engine": live.engine, "model": live.model_id if live.engine == "mlx" else None,
                     "clean": voice_clean_engine()}}


class RefClip(BaseModel):
    audio_b64: str
    text: str | None = None


class LiveSayIn(BaseModel):
    text: str = Field(min_length=1, max_length=600)
    voice_key: str = Field(min_length=1, max_length=400)
    ref_audio_b64: str | None = None
    ref_text: str | None = None
    # Vários trechos de referência, já na ordem de preferência.
    refs: list[RefClip] = Field(default_factory=list, max_length=8)
    # Trechos para o timbre médio da voz (vem junto com refs).
    profile_b64: list[str] = Field(default_factory=list, max_length=16)
    clone_id: str | None = None
    voice_owner: str | None = Field(default=None, max_length=80)
    language: str = "Portuguese"


def _remember(body: LiveSayIn) -> None:
    if body.refs:
        live.remember_clips(body.voice_key, [(decode_audio(r.audio_b64), r.text) for r in body.refs])
        live.remember_profile(body.voice_key, [decode_audio(b) for b in body.profile_b64])
    elif body.ref_audio_b64:
        live.remember(body.voice_key, decode_audio(body.ref_audio_b64), body.ref_text)
    elif not live.knows(body.voice_key):
        raise HTTPException(409, "voz_desconhecida")


@app.post("/v1/live/stream", dependencies=[Depends(auth)])
def live_stream(body: LiveSayIn):
    """Como /v1/live/say, mas devolve PCM 16 bits mono em pedaços, à medida que a
    voz é gerada (cabeçalho X-Sample-Rate). Fica só entre o Mac e a pessoa, então
    não leva a marca de conteúdo sintético que vai nos arquivos exportados."""
    _remember(body)
    chunks = live.stream(body.voice_key, body.text, body.language)
    first = next(chunks, None)
    if first is None:
        raise HTTPException(500, "a voz não gerou áudio")

    def pcm(a) -> bytes:
        return (np.clip(a.samples, -1, 1) * 32767).astype("<i2").tobytes()

    def body_iter():
        yield pcm(first)
        for c in chunks:
            yield pcm(c)

    return StreamingResponse(body_iter(), media_type="application/octet-stream", headers={"X-Sample-Rate": str(first.sr)})


@app.post("/v1/live/say", dependencies=[Depends(auth)])
async def live_say(body: LiveSayIn) -> Out:
    """Uma frase na voz clonada, para a conversa ao vivo. A referência só precisa
    vir na primeira frase de cada voice_key; sem ela e sem cache, responde 409."""
    _remember(body)
    audio = await run_in_threadpool(live.say, body.voice_key, body.text, body.language)
    return Out(mime="audio/wav", data_b64=b64(marking.mark_wav(audio.wav_bytes(), body.clone_id, body.voice_owner)))


@app.post("/v1/voice", dependencies=[Depends(auth)])
async def voice(body: VoiceIn) -> Out:
    ref = decode_audio(body.ref_audio_b64)
    if live.engine in ("mlx", "cuda"):
        # qwen-tts (torch) não convive com o transformers do mlx-audio; no Mac a voz vai pelo MLX.
        # Na GPU o motor da ligação já está carregado: não vale ocupar memória com um segundo modelo.
        # Uma chave por voz: a do dono e a de cada pessoa cadastrada não se misturam.
        key = f"estudio:{body.clone_id or hash(body.ref_audio_b64)}:{body.voice_owner or 'dono'}"
        live.remember(key, ref, body.ref_text)
        audio = await run_in_threadpool(live.say, key, body.text, body.language)
    else:
        audio = await run_in_threadpool(backend.voice, body.text, body.language, ref, body.ref_text)
    return Out(mime="audio/wav", data_b64=b64(marking.mark_wav(audio.wav_bytes(), body.clone_id, body.voice_owner)))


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


class SpeakIn(BaseModel):
    text: str = Field(min_length=1, max_length=1200)
    # Vozes pt-BR do Kokoro: pf_dora (feminina), pm_alex e pm_santa (masculinas).
    voice: str = "pf_dora"
    speed: float = Field(default=1.0, ge=0.5, le=2.0)


VOICES = {"pf_dora", "pm_alex", "pm_santa"}

# Grafia só para a fala: o acento põe a força na sílaba certa (MUL-tua), sem
# mudar o texto mostrado na tela.
LEXICON = {"multua": "Múwtua"}  # espeak pt-BR: mˈuwtuɐ, com o L vocalizado como no Brasil


def pronounce(text: str) -> str:
    import re

    def swap(m: "re.Match[str]") -> str:
        return LEXICON.get(m.group(0).lower(), m.group(0))

    return re.sub(r"\b(" + "|".join(LEXICON) + r")\b", swap, text, flags=re.IGNORECASE)



@app.post("/v1/speak", dependencies=[Depends(auth)])
async def speak(body: SpeakIn) -> Out:
    """Voz do Multua (não da pessoa), para a conversa de apresentação."""
    if body.voice not in VOICES:
        raise HTTPException(422, f"voz deve ser uma de {sorted(VOICES)}")
    LAST_USE[0] = time.time()
    audio = await run_in_threadpool(backend.speak, pronounce(body.text), body.voice, body.speed)
    return Out(mime="audio/wav", data_b64=b64(audio.wav_bytes()))


@app.post("/v1/transcribe", dependencies=[Depends(auth)])
async def transcribe(body: TranscribeIn) -> dict:
    LAST_USE[0] = time.time()
    text = await run_in_threadpool(backend.transcribe, decode_audio(body.audio_b64), body.language)
    return {"text": text}


class FacesIn(BaseModel):
    image_b64: str


class SpeakersIn(BaseModel):
    # Trechos que a pessoa marcou como só dela; vazio: a voz que domina os trechos.
    owner_b64: list[str] = Field(default_factory=list, max_length=8)
    clips_b64: list[str] = Field(min_length=1, max_length=40)


# Vozes do Kokoro (já na imagem) como fundo: homens e mulheres de vários sotaques.
BACKGROUND_VOICES = [
    "pf_dora", "pm_alex", "pm_santa", "af_heart", "af_bella", "af_sarah", "am_adam",
    "am_michael", "bf_emma", "bm_george", "ef_dora", "em_alex", "if_sara", "im_nicola",
]
_BACKGROUND: list[np.ndarray] = []


def _background() -> np.ndarray:
    if not _BACKGROUND:
        vecs = []
        for v in BACKGROUND_VOICES:
            try:
                a = backend.speak("Bom dia, hoje vamos conversar um pouco sobre o trabalho e a vida.", v, 1.0)
            except Exception:  # noqa: BLE001 voz que não baixou: segue com as outras
                continue
            vecs.append(live.speaker_embedding(_at_24k(a)))
        if len(vecs) < 4:
            raise HTTPException(503, "fundo de vozes indisponível")
        _BACKGROUND.append(np.mean(vecs, axis=0))
    return _BACKGROUND[0]


def _at_24k(a: Audio) -> np.ndarray:
    return _resample(a, 24000).samples.astype(np.float32)


@app.post("/v1/voice/speakers", dependencies=[Depends(auth)])
async def voice_speakers(body: SpeakersIn) -> dict:
    """Separa a voz da pessoa nos trechos: nota de cada um, se é de outra pessoa ou
    misturado, e (quando misturado) o áudio só com as partes dela."""
    LAST_USE[0] = time.time()

    def run() -> list[dict]:
        bg = _background()
        owner = [_at_24k(decode_audio(b)) for b in body.owner_b64]
        clips = [_at_24k(decode_audio(b)) for b in body.clips_b64]
        out = speakers.sort_clips(live.speaker_embedding, bg, owner, clips)
        for a, r in zip(clips, out):
            if r["mixed"]:
                r["own_wav_b64"] = b64(Audio(speakers.cut(a, r["own"]), 24000).wav_bytes())
            r.pop("own")
            r["snr_db"] = speakers.snr_db(a)
        return out

    try:
        return {"clips": await run_in_threadpool(run)}
    except NotImplementedError as e:
        raise HTTPException(503, str(e)) from e


class EvaluateIn(BaseModel):
    clips_b64: list[str] = Field(min_length=1, max_length=48)
    # Posições em clips_b64: os trechos de cada perfil e os da régua (a voz real).
    profiles: list[list[int]] = Field(min_length=1, max_length=4)
    ruler: list[int] = Field(min_length=1, max_length=16)


# Frases fixas, para a nota de um perfil poder ser comparada com a de outro.
EVAL_SENTENCES = [
    "Oi, tudo bem? Hoje eu acordei cedo e fui resolver umas coisas.",
    "Acho que isso não faz muito sentido, vamos conversar melhor depois.",
    "Você topa marcar um café amanhã de tarde?",
]


@app.post("/v1/voice/evaluate", dependencies=[Depends(auth)])
async def voice_evaluate(body: EvaluateIn) -> dict:
    """Fala as mesmas frases com cada perfil e diz quanto cada um se parece com a
    voz real (0 a 1; gravações da própria pessoa ficam entre 0,7 e 0,87)."""
    LAST_USE[0] = time.time()
    if any(not p for p in body.profiles) or any(not 0 <= i < len(body.clips_b64) for p in [*body.profiles, body.ruler] for i in p):
        raise HTTPException(422, "posição fora da lista de trechos")

    def run() -> list[float]:
        bg = _background()
        clips = [decode_audio(b) for b in body.clips_b64]
        ruler = speakers.centroid(live.speaker_embedding, bg, [_at_24k(clips[i]) for i in body.ruler])
        scores = []
        for p in body.profiles:
            key = f"avaliacao:{uuid.uuid4()}"
            try:
                live.remember_clips(key, [(clips[i], None) for i in p[:3]])
                live.remember_profile(key, [clips[i] for i in p])
                said = [_at_24k(live.say(key, s)) for s in EVAL_SENTENCES]
            finally:
                live.forget(key)
            scores.append(float(np.mean([speakers.centroid(live.speaker_embedding, bg, [a]) @ ruler for a in said])))
        return scores

    try:
        return {"scores": await run_in_threadpool(run)}
    except NotImplementedError as e:
        raise HTTPException(503, str(e)) from e


@app.post("/v1/face/analyze", dependencies=[Depends(auth)])
async def face_analyze(body: FacesIn) -> dict:
    """Rostos de uma imagem (para o escaneamento guiado): vetor, giro e tamanho."""
    faces = await run_in_threadpool(backend.faces, decode_image(body.image_b64))
    return {"faces": [f.__dict__ for f in faces]}


class MatchIn(BaseModel):
    enrolled: list[list[float]] = Field(min_length=1, max_length=64)
    images_b64: list[str] = Field(min_length=1, max_length=32)
    threshold: float = Field(default=0.5, ge=0.2, le=0.8)


@app.post("/v1/face/match", dependencies=[Depends(auth)])
async def face_match(body: MatchIn) -> dict:
    """Para cada foto, diz se a pessoa do escaneamento aparece nela. As fotos não são guardadas."""
    import numpy as np

    enrolled = np.asarray(body.enrolled, dtype=np.float32)

    def run() -> list[dict]:
        out = []
        for b in body.images_b64:
            faces = backend.faces(decode_image(b))
            best = None
            for f in faces:
                d = float(np.min(np.linalg.norm(enrolled - np.asarray(f.embedding, dtype=np.float32), axis=1)))
                if best is None or d < best[0]:
                    best = (d, f)
            out.append({
                "faces": len(faces),
                "distance": None if best is None else best[0],
                "match": best is not None and best[0] <= body.threshold,
                "solo": len(faces) == 1,
                "size": None if best is None else best[1].size,
            })
        return out

    return {"results": await run_in_threadpool(run)}


class HandSample(BaseModel):
    image_b64: str
    # O que está escrito na foto, com as mesmas quebras de linha da página.
    transcript: str = Field(min_length=1, max_length=4000)
    kind: str = Field(default="corrido", pattern="^(corrido|isolado)$")


class HandwritingIn(BaseModel):
    samples: list[HandSample] = Field(min_length=1, max_length=12)
    text: str = Field(min_length=1, max_length=8000)
    finish: str = Field(default="limpo", pattern="^(limpo|papel|foto|digitalizacao)$")
    page: str = Field(default="a4", pattern="^(a4|a5|carta)$")
    dpi: int = Field(default=200, ge=100, le=300)
    xh_mm: float | None = Field(default=None, ge=1.5, le=6)
    papers_b64: list[str] = Field(default_factory=list, max_length=6)
    seed: int = 0
    clone_id: str | None = None


@app.post("/v1/handwriting", dependencies=[Depends(auth)])
async def handwriting(body: HandwritingIn) -> dict:
    """Escreve um texto novo com a letra da pessoa. Uma página vira PNG; várias, um PDF."""
    import io

    from . import handwriting as hw

    def run() -> dict:
        samples = [hw.Sample(decode_image(s.image_b64), s.transcript, s.kind) for s in body.samples]
        papers = [decode_image(p) for p in body.papers_b64]
        try:
            pages, report, comp = hw.generate(
                samples, body.text, body.finish, body.page, body.dpi, body.xh_mm, papers, body.seed
            )
        except ValueError as e:
            raise HTTPException(422, str(e)) from e
        if len(pages) == 1:
            mime, data = "image/png", marking.mark_png(pages[0], body.clone_id)
        else:
            buf = io.BytesIO()
            pages[0].save(
                buf, "PDF", save_all=True, append_images=pages[1:], resolution=body.dpi,
                title="Multua", subject=marking.label(body.clone_id), keywords=marking.TAG,
            )
            mime, data = "application/pdf", buf.getvalue()
        out = {"mime": mime, "data_b64": b64(data), "report": report}
        if comp is not None:
            out["comparison_b64"] = b64(marking.mark_png(comp, body.clone_id))
        return out

    return await run_in_threadpool(run)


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
