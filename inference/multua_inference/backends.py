"""Backends de inferência.

- ``stub``: sem modelos, gera sinais sintéticos determinísticos. Serve para
  desenvolvimento, CI e para testar o fluxo de ponta a ponta sem GPU.
- ``models``: modelos open source reais, carregados sob demanda:
  voz Qwen3-TTS Base (Apache 2.0), imagem FLUX.2 klein 4B (Apache 2.0),
  vídeo MuseTalk (MIT) e transcrição Whisper large-v3-turbo (MIT).
"""

from __future__ import annotations

import base64
import io
import os
import re
import shutil
import subprocess
import tempfile
import threading
from dataclasses import dataclass
from pathlib import Path
from typing import Protocol

import numpy as np
import soundfile as sf
from PIL import Image, ImageDraw


@dataclass
class Audio:
    samples: np.ndarray
    sr: int

    def wav_bytes(self) -> bytes:
        buf = io.BytesIO()
        sf.write(buf, self.samples, self.sr, format="WAV", subtype="PCM_16")
        return buf.getvalue()


def decode_audio(b64: str) -> Audio:
    data, sr = sf.read(io.BytesIO(base64.b64decode(b64)), dtype="float32", always_2d=False)
    if data.ndim > 1:
        data = data.mean(axis=1)
    return Audio(data, sr)


def decode_image(b64: str) -> Image.Image:
    return Image.open(io.BytesIO(base64.b64decode(b64))).convert("RGB")


@dataclass
class Face:
    embedding: list[float]
    # Giro da cabeça estimado: negativo = para a esquerda da imagem, positivo = direita.
    yaw: float
    box: tuple[int, int, int, int]  # top, right, bottom, left
    size: float  # fração da imagem ocupada pelo rosto


class Backend(Protocol):
    name: str

    def capabilities(self) -> dict[str, bool]: ...
    def voice(self, text: str, language: str, ref: Audio, ref_text: str | None) -> Audio: ...
    def image(self, prompt: str, refs: list[Image.Image], width: int, height: int, seed: int) -> Image.Image: ...
    def lipsync(self, face: Image.Image, audio: Audio) -> bytes: ...
    def transcribe(self, audio: Audio, language: str | None) -> str: ...
    def faces(self, img: Image.Image) -> list[Face]: ...
    def speak(self, text: str, voice: str, speed: float) -> Audio: ...


class StubBackend:
    name = "stub"

    def capabilities(self) -> dict[str, bool]:
        return {"voice": True, "image": True, "video": shutil.which("ffmpeg") is not None, "transcribe": True, "speak": True}

    def speak(self, text: str, voice: str, speed: float) -> Audio:
        sr = 24000
        dur = min(max(len(text) * 0.05 / max(speed, 0.5), 0.4), 30.0)
        t = np.linspace(0, dur, int(sr * dur), endpoint=False)
        return Audio((0.15 * np.sin(2 * np.pi * 180 * t)).astype(np.float32), sr)

    def voice(self, text: str, language: str, ref: Audio, ref_text: str | None) -> Audio:
        sr = 24000
        dur = min(max(len(text) * 0.06, 0.5), 30.0)
        t = np.linspace(0, dur, int(sr * dur), endpoint=False)
        # Tom com altura derivada da referência: prova que a referência foi lida.
        base = 110 + (float(np.abs(ref.samples).mean()) * 1000 % 120)
        wave = 0.2 * np.sin(2 * np.pi * base * t) * (0.5 + 0.5 * np.sin(2 * np.pi * 3 * t))
        return Audio(wave.astype(np.float32), sr)

    def image(self, prompt: str, refs: list[Image.Image], width: int, height: int, seed: int) -> Image.Image:
        img = Image.new("RGB", (width, height), "black")
        d = ImageDraw.Draw(img)
        for i in range(0, width, 24):
            d.line([(i, 0), (i, height)], fill=(40, 40, 40), width=1)
        if refs:
            thumb = refs[0].copy()
            thumb.thumbnail((width // 2, height // 2))
            img.paste(thumb, ((width - thumb.width) // 2, (height - thumb.height) // 2))
        d.rounded_rectangle([24, height - 96, width - 24, height - 24], radius=28, outline="white", width=2)
        d.text((48, height - 70), prompt[:60], fill="white")
        return img

    def lipsync(self, face: Image.Image, audio: Audio) -> bytes:
        return _still_video(face, audio)

    def transcribe(self, audio: Audio, language: str | None) -> str:
        return f"[stub] {len(audio.samples) / audio.sr:.1f}s de áudio"

    def faces(self, img: Image.Image) -> list[Face]:
        # Stub: imagem quase preta = sem rosto; a cor média vira o "vetor" (mesma
        # cor = mesma pessoa) e o canal azul simula o giro da cabeça.
        arr = np.asarray(img.convert("RGB").resize((32, 32)), dtype=np.float32) / 255
        mean = arr.reshape(-1, 3).mean(axis=0)
        if mean.max() < 0.05:
            return []
        vec = np.zeros(128, dtype=np.float32)
        vec[:2] = mean[:2]
        h, w = img.height, img.width
        return [Face(vec.tolist(), float(mean[2] * 2 - 1), (0, w, h, 0), 0.4)]


def _still_video(face: Image.Image, audio: Audio) -> bytes:
    """Vídeo com a imagem parada e o áudio: fallback e stub."""
    with tempfile.TemporaryDirectory() as tmp:
        p = Path(tmp)
        face.save(p / "face.png")
        (p / "audio.wav").write_bytes(audio.wav_bytes())
        subprocess.run(
            ["ffmpeg", "-y", "-loglevel", "error", "-loop", "1", "-i", "face.png", "-i", "audio.wav",
             "-c:v", "libx264", "-tune", "stillimage", "-pix_fmt", "yuv420p", "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2",
             "-c:a", "aac", "-shortest", "out.mp4"],
            cwd=p, check=True,
        )
        return (p / "out.mp4").read_bytes()


def _mlx_whisper() -> bool:
    import platform

    if os.environ.get("STT_ENGINE", "auto") == "faster-whisper":
        return False
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        return False
    try:
        import mlx_whisper  # noqa: F401
    except ImportError:
        return False
    return True


def _device() -> str:
    try:
        import torch
    except ImportError:  # só transcrição (faster-whisper) instalada: roda em CPU, sem torch
        return "cpu"

    if torch.cuda.is_available():
        return "cuda"
    if torch.backends.mps.is_available():
        return "mps"
    return "cpu"


class ModelsBackend:
    """Modelos reais, carregados na primeira chamada de cada modalidade."""

    name = "models"

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._tts = None
        self._flux = None
        self._whisper = None
        self._kokoro = None
        self._stt_lock = threading.Lock()
        # O espeak do Kokoro não aguenta duas frases ao mesmo tempo (as linhas se misturam).
        self._speak_lock = threading.Lock()
        self.tts_model = os.environ.get("TTS_MODEL", "Qwen/Qwen3-TTS-12Hz-1.7B-Base")
        self.image_model = os.environ.get("IMAGE_MODEL", "black-forest-labs/FLUX.2-klein-4B")
        self.whisper_model = os.environ.get("WHISPER_MODEL", "large-v3-turbo")
        self.musetalk_dir = os.environ.get("MUSETALK_DIR")

    def capabilities(self) -> dict[str, bool]:
        dev = _device()
        return {
            "voice": True,
            "image": dev != "cpu",
            # MuseTalk precisa de CUDA; sem ele o vídeo cai para imagem parada + voz.
            "video": shutil.which("ffmpeg") is not None,
            "transcribe": True,
            "speak": True,
        }

    def _load_kokoro(self):
        # Voz do próprio Multua (não da pessoa): Kokoro-82M, Apache 2.0, com vozes
        # nativas de português do Brasil. Leve o bastante para CPU.
        with self._lock:
            if self._kokoro is None:
                from kokoro import KPipeline

                self._kokoro = KPipeline(
                    lang_code="p",
                    repo_id="hexgrad/Kokoro-82M",
                    device=os.environ.get("KOKORO_DEVICE", "cpu"),
                )
        return self._kokoro

    def speak(self, text: str, voice: str, speed: float) -> Audio:
        pipe = self._load_kokoro()
        with self._speak_lock:
            parts = [np.asarray(a, dtype=np.float32) for _, _, a in pipe(text, voice=voice, speed=speed) if a is not None]
        if not parts:
            raise ValueError("nada para falar")
        gap = np.zeros(int(24000 * 0.12), dtype=np.float32)
        out = [parts[0]]
        for p in parts[1:]:
            out += [gap, p]
        return Audio(np.concatenate(out), 24000)

    def _load_tts(self):
        with self._lock:
            if self._tts is None:
                import torch
                from qwen_tts import Qwen3TTSModel

                dev = _device()
                self._tts = Qwen3TTSModel.from_pretrained(
                    self.tts_model,
                    device_map=f"{dev}:0" if dev == "cuda" else dev,
                    dtype=torch.bfloat16 if dev == "cuda" else torch.float32,
                )
        return self._tts

    def _load_flux(self):
        with self._lock:
            if self._flux is None:
                import torch
                from diffusers import Flux2KleinPipeline

                pipe = Flux2KleinPipeline.from_pretrained(self.image_model, torch_dtype=torch.bfloat16)
                if _device() == "cuda":
                    pipe.enable_model_cpu_offload()
                else:
                    pipe.to(_device())
                self._flux = pipe
        return self._flux

    def _transcribe_mlx(self, audio: Audio, language: str | None) -> str:
        # No Mac com Apple Silicon: Whisper large-v3-turbo em MLX, rápido o bastante
        # para a ligação (frases de poucos segundos em fração de segundo).
        import mlx_whisper

        samples = audio.samples.astype(np.float32)
        if audio.sr != 16000:
            idx = np.linspace(0, len(samples) - 1, int(len(samples) * 16000 / audio.sr))
            samples = np.interp(idx, np.arange(len(samples)), samples).astype(np.float32)
        with self._stt_lock:
            r = mlx_whisper.transcribe(
                samples,
                path_or_hf_repo=os.environ.get("MLX_WHISPER_MODEL", "mlx-community/whisper-large-v3-turbo"),
                language=language,
                condition_on_previous_text=False,
            )
        return " ".join(seg["text"].strip() for seg in r.get("segments", [])).strip() or r.get("text", "").strip()

    def _load_whisper(self):
        if _mlx_whisper():
            # Aquece o MLX: a primeira chamada baixa e carrega o modelo.
            self._transcribe_mlx(Audio(np.zeros(16000, dtype=np.float32), 16000), "pt")
            return None
        with self._lock:
            if self._whisper is None:
                from faster_whisper import WhisperModel

                cuda = _device() == "cuda"
                self._whisper = WhisperModel(
                    self.whisper_model, device="cuda" if cuda else "cpu", compute_type="float16" if cuda else "int8"
                )
        return self._whisper

    def voice(self, text: str, language: str, ref: Audio, ref_text: str | None) -> Audio:
        tts = self._load_tts()
        wavs, sr = tts.generate_voice_clone(
            text=text,
            language=language,
            ref_audio=(ref.samples, ref.sr),
            ref_text=ref_text,
            x_vector_only_mode=not ref_text,
        )
        return Audio(np.asarray(wavs[0], dtype=np.float32), int(sr))

    def image(self, prompt: str, refs: list[Image.Image], width: int, height: int, seed: int) -> Image.Image:
        import torch

        pipe = self._load_flux()
        kwargs = dict(prompt=prompt, height=height, width=width, guidance_scale=1.0, num_inference_steps=4,
                      generator=torch.Generator(device="cpu").manual_seed(seed))
        if refs:
            kwargs["image"] = refs if len(refs) > 1 else refs[0]
        return pipe(**kwargs).images[0]

    def lipsync(self, face: Image.Image, audio: Audio) -> bytes:
        if not self.musetalk_dir or _device() != "cuda":
            return _still_video(face, audio)
        return _musetalk(Path(self.musetalk_dir), face, audio)

    def faces(self, img: Image.Image) -> list[Face]:
        # face_recognition (MIT) com os modelos públicos do dlib. Usamos só o modelo
        # de 5 pontos: o de 68 pontos foi treinado em dados de uso não comercial.
        import face_recognition

        rgb = np.asarray(img.convert("RGB"))
        boxes = face_recognition.face_locations(rgb, model="hog")
        if not boxes:
            return []
        encs = face_recognition.face_encodings(rgb, boxes, num_jitters=1, model="small")
        marks = face_recognition.face_landmarks(rgb, boxes, model="small")
        out = []
        for box, enc, lm in zip(boxes, encs, marks):
            top, right, bottom, left = box
            out.append(Face(enc.tolist(), _yaw(lm), box, (bottom - top) * (right - left) / (rgb.shape[0] * rgb.shape[1])))
        return out

    def transcribe(self, audio: Audio, language: str | None) -> str:
        if _mlx_whisper():
            return self._transcribe_mlx(audio, language)
        model = self._load_whisper()
        if audio.sr != 16000:
            idx = np.linspace(0, len(audio.samples) - 1, int(len(audio.samples) * 16000 / audio.sr))
            samples = np.interp(idx, np.arange(len(audio.samples)), audio.samples).astype(np.float32)
        else:
            samples = audio.samples
        # O prompt inicial puxa a grafia do nome do app (sem ele sai "Mutua"); o que
        # ainda escapar é corrigido no texto.
        segments, _ = model.transcribe(
            samples, language=language, vad_filter=True,
            initial_prompt=os.environ.get("WHISPER_PROMPT", "Conversa com o Multua."),
        )
        return _fix_names(" ".join(s.text.strip() for s in segments))


_NAME_FIXES = [(re.compile(r"\b(M[uú]tua|Moltua|Multu[ae]?)\b"), "Multua")]


def _fix_names(text: str) -> str:
    for pattern, right in _NAME_FIXES:
        text = pattern.sub(right, text)
    return text


def _yaw(lm: dict) -> float:
    """Giro aproximado a partir de 5 pontos: posição do nariz entre os olhos."""
    left = np.mean(lm.get("left_eye", [(0, 0)]), axis=0)
    right = np.mean(lm.get("right_eye", [(0, 0)]), axis=0)
    nose = np.mean(lm.get("nose_tip", [(0, 0)]), axis=0)
    mid = (left + right) / 2
    span = max(float(np.linalg.norm(right - left)), 1.0)
    return float(np.clip((nose[0] - mid[0]) / span * 2, -1, 1))


def _musetalk(root: Path, face: Image.Image, audio: Audio) -> bytes:
    """Roda o MuseTalk (repositório oficial clonado em MUSETALK_DIR) como subprocesso."""
    with tempfile.TemporaryDirectory() as tmp:
        p = Path(tmp)
        face.save(p / "face.png")
        (p / "audio.wav").write_bytes(audio.wav_bytes())
        (p / "task.yaml").write_text(
            f"task_0:\n  video_path: {p / 'face.png'}\n  audio_path: {p / 'audio.wav'}\n"
        )
        subprocess.run(
            ["python", "-m", "scripts.inference", "--inference_config", str(p / "task.yaml"),
             "--result_dir", str(p / "out"), "--version", "v15"],
            cwd=root, check=True, timeout=900,
        )
        found = sorted((p / "out").rglob("*.mp4"))
        if not found:
            raise RuntimeError("MuseTalk não gerou vídeo")
        return found[-1].read_bytes()


def load_backend() -> Backend:
    kind = os.environ.get("MULTUA_BACKEND", "stub")
    if kind == "models":
        return ModelsBackend()
    return StubBackend()
