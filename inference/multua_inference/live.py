"""Voz clonada para a conversa ao vivo: a pessoa fala com o próprio clone e ele
responde na voz dela, frase a frase.

O que importa aqui é o atraso. Por isso:
- a referência de voz é guardada uma vez por `voice_key` e reaproveitada em toda
  frase (a API só manda o áudio de referência na primeira vez);
- no Mac com Apple Silicon usa o Qwen3-TTS em MLX (mlx-audio), bem mais rápido
  que o PyTorch na CPU; nos outros lugares cai no motor de voz do backend.

- na GPU da nuvem (CUDA) usa o faster-qwen3-tts (MIT), que grava o modelo em
  CUDA graphs e solta o áudio em trechos. Lá cabe o modelo 1.7B, que copia
  melhor a entonação e não fecha tempo real no Mac.

LIVE_TTS_ENGINE: auto (padrão), mlx, cuda ou backend.
LIVE_TTS_MODEL: modelo da voz ao vivo. Padrão: mlx-community/Qwen3-TTS-12Hz-0.6B-Base-6bit
  no MLX e Qwen/Qwen3-TTS-12Hz-1.7B-Base no CUDA (aceita uma pasta local).
LIVE_TTS_CHUNK: passos do codec por trecho no CUDA (12 por segundo de áudio; padrão 4,
  ~0,33 s: o primeiro trecho sai mais cedo).

Medido num MacBook Air M4 (frases de ~4 s, referência de 6 s): o 6bit em streaming
solta o primeiro trecho em ~0,4 s e gera duas vezes mais rápido que a fala (RTF
~0,5); o bf16 sem streaming levava 4,5 s e RTF ~1,2. Com o modelo de texto
gerando ao mesmo tempo o RTF passa de 1, por isso o app reveza os dois.
"""

from __future__ import annotations

import hashlib
import os
import platform
import tempfile
import threading
from collections import OrderedDict
from collections.abc import Iterator
from pathlib import Path

import numpy as np
import soundfile as sf

from .backends import Audio
from .clean import clean

MAX_VOICES = 8


def _mlx_available() -> bool:
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        return False
    try:
        import mlx_audio  # noqa: F401
    except ImportError:
        return False
    return True


def _cuda_available() -> bool:
    try:
        import torch

        if not torch.cuda.is_available():
            return False
        import faster_qwen3_tts  # noqa: F401
    except ImportError:
        return False
    return True


SEED = int(os.environ.get("LIVE_TTS_SEED", "1234"))
TEMPERATURE = float(os.environ.get("LIVE_TTS_TEMPERATURE", "0.6"))

DEFAULT_MODELS = {
    "mlx": "mlx-community/Qwen3-TTS-12Hz-0.6B-Base-6bit",
    "cuda": "Qwen/Qwen3-TTS-12Hz-1.7B-Base",
}


class LiveVoice:
    def __init__(self, backend) -> None:
        self.backend = backend
        self._voices: OrderedDict[str, tuple[Audio, str | None, Path]] = OrderedDict()
        self._lock = threading.Lock()
        # Uma síntese por vez: o MLX não divide bem o chip entre duas.
        self._gen = threading.Lock()
        self._model = None
        # Perfil de cada voz: trechos de onde sai o timbre médio (fixo em todas as
        # frases) e o prompt já montado com ele.
        self._profiles: dict[str, list[np.ndarray]] = {}
        self._prompts: dict[str, object] = {}
        engine = os.environ.get("LIVE_TTS_ENGINE", "auto")
        if backend.name != "models":
            engine = "backend"
        elif engine == "auto":
            engine = "mlx" if _mlx_available() else "cuda" if _cuda_available() else "backend"
        self.engine = engine
        self.model_id = os.environ.get("LIVE_TTS_MODEL") or DEFAULT_MODELS.get(engine, DEFAULT_MODELS["mlx"])
        self.chunk_steps = int(os.environ.get("LIVE_TTS_CHUNK", "4"))
        self._tmp = Path(tempfile.mkdtemp(prefix="multua-live-"))

    # Referências ------------------------------------------------------------

    def knows(self, key: str) -> bool:
        return key in self._voices

    def remember_clips(self, key: str, clips: list[tuple[Audio, str | None]]) -> None:
        """Monta uma referência com vários trechos (uma pergunta, algo animado,
        algo calmo): o modelo copia a entonação da referência, e um trecho só,
        lido, sai reto. Até ~10 s (mais que isso fica lento no MacBook Air)."""
        sr = 24000
        gap = np.zeros(int(sr * 0.25), dtype=np.float32)
        parts: list[np.ndarray] = []
        texts: list[str] = []
        total = 0.0
        for audio, text in clips:
            a = _trim(_resample(audio, sr))
            dur = len(a.samples) / sr
            if dur < 0.6:
                continue
            if parts and total + dur > 10:
                break
            if parts:
                parts.append(gap)
            parts.append(_normalize(a.samples))
            total += dur
            if text:
                texts.append(text.strip())
        if not parts:
            raise ValueError("referência de voz vazia")
        self.remember(key, Audio(np.concatenate(parts), sr), " ".join(texts) or None, limit=10.5)

    def remember(self, key: str, ref: Audio, ref_text: str | None, limit: float = 8) -> None:
        # Referência longa só atrasa: um trecho de 8 s basta para o timbre. E limpa:
        # o modelo copia o chiado do microfone junto com a voz.
        ref = clean(_trim(ref))
        n = int(ref.sr * limit)
        ref = Audio(ref.samples[:n], ref.sr)
        # O nome muda com o conteúdo: os motores guardam a referência codificada pelo
        # caminho do arquivo, então uma referência nova não pode reaproveitar o nome.
        digest = hashlib.sha1(ref.samples.tobytes() + (ref_text or "").encode()).hexdigest()[:16]
        path = self._tmp / f"{digest}.wav"
        sf.write(path, ref.samples, ref.sr)
        with self._lock:
            old = self._voices.get(key)
            if old is not None and old[2] != path:
                old[2].unlink(missing_ok=True)
            self._voices[key] = (ref, (ref_text or None), path)
            self._voices.move_to_end(key)
            self._prompts.pop(key, None)
            while len(self._voices) > MAX_VOICES:
                gone, (_, _, old) = self._voices.popitem(last=False)
                old.unlink(missing_ok=True)
                self._profiles.pop(gone, None)
                self._prompts.pop(gone, None)

    def remember_profile(self, key: str, clips: list[Audio]) -> None:
        """Trechos para o timbre médio da voz (o "pré-treino"): em vez de copiar o
        timbre de um trecho, toda frase usa a média de todos."""
        samples = [_resample(_trim(a), 24000).samples.astype(np.float32) for a in clips]
        samples = [s for s in samples if len(s) >= 24000]
        with self._lock:
            self._prompts.pop(key, None)
            if samples:
                self._profiles[key] = samples
            else:
                self._profiles.pop(key, None)

    def forget(self, key: str) -> None:
        with self._lock:
            gone = self._voices.pop(key, None)
            if gone is not None:
                gone[2].unlink(missing_ok=True)
            self._profiles.pop(key, None)
            self._prompts.pop(key, None)

    # Síntese ----------------------------------------------------------------

    def load(self) -> None:
        if self.engine == "mlx":
            self._load_mlx()
        elif self.engine == "cuda":
            self._load_cuda()

    def _load_cuda(self):
        with self._lock:
            if self._model is None:
                _patch_qwen_tts_rope()
                from faster_qwen3_tts import FasterQwen3TTS

                model = FasterQwen3TTS.from_pretrained(self.model_id)
                # Captura os CUDA graphs agora, e não na primeira frase da ligação.
                warmup = getattr(model, "warmup", None)
                if callable(warmup):
                    warmup(prefill_len=100)
                self._model = model
        return self._model

    def speaker_embedding(self, samples: np.ndarray) -> np.ndarray:
        """Vetor de timbre de um áudio 24 kHz mono (codificador do Qwen3-TTS)."""
        if self.engine != "cuda":
            raise NotImplementedError("separar vozes precisa da GPU")
        model = self._load_cuda().model.model  # FasterQwen3TTS -> Qwen3TTSModel -> rede
        with self._gen:
            e = model.extract_speaker_embedding(np.asarray(samples, dtype=np.float32), 24000)
        return e.float().cpu().numpy()

    def _load_mlx(self):
        with self._lock:
            if self._model is None:
                from mlx_audio.tts.utils import load_model

                self._model = load_model(self.model_id)
        return self._model

    def say(self, key: str, text: str, language: str = "Portuguese") -> Audio:
        ref, ref_text, path = self._voices[key]
        if self.engine == "mlx":
            return self._say_mlx(path, ref_text, text, language)
        if self.engine == "cuda":
            parts = list(self.stream(key, text, language))
            if not parts:
                raise ValueError("a voz não gerou áudio")
            return Audio(np.concatenate([p.samples for p in parts]), parts[0].sr)
        return self.backend.voice(text, language, ref, ref_text)

    def stream(self, key: str, text: str, language: str = "Portuguese") -> Iterator[Audio]:
        """A frase em trechos de ~0,3 s, assim que cada um fica pronto."""
        ref, ref_text, path = self._voices[key]
        if self.engine == "cuda":
            yield from self._stream_cuda(path, ref_text, text, language, key)
            return
        if self.engine != "mlx":
            yield self.backend.voice(text, language, ref, ref_text)
            return
        model = self._load_mlx()
        sr = int(getattr(model, "sample_rate", 24000))
        # O mlx-audio guarda a referência codificada (chave: texto e áudio), então
        # repetir o mesmo arquivo não refaz esse trabalho.
        with self._gen:
            for r in model.generate(text=text, ref_audio=str(path), ref_text=ref_text, stream=True, streaming_interval=0.32):
                if r.audio is None:
                    continue
                chunk = np.asarray(r.audio, dtype=np.float32).reshape(-1)
                if chunk.size:
                    yield Audio(chunk, int(getattr(r, "sample_rate", 0) or sr))

    def _profile_prompt(self, model, key: str, path: Path):
        """O prompt da voz só com o timbre (x-vector) médio do perfil, sem copiar o
        áudio da referência: as transcrições dos trechos são parciais, e no modo
        ICL a voz mudava de uma frase para outra (medido: 0,71 contra 0,86)."""
        if key in self._prompts:
            return self._prompts[key]
        import dataclasses

        import torch

        net = model.model.model
        items = model.model.create_voice_clone_prompt(ref_audio=str(path), ref_text="", x_vector_only_mode=True)
        base = items[0].ref_spk_embedding
        embs = [net.extract_speaker_embedding(a, 24000).to(base.device, base.dtype) for a in self._profiles[key]]
        stack = torch.stack(embs + [base])
        # A média de vetores parecidos encolhe um pouco: volta ao tamanho típico.
        mean = stack.mean(dim=0)
        mean = mean * (stack.norm(dim=-1).mean() / mean.norm())
        prompt = [dataclasses.replace(items[0], ref_spk_embedding=mean)]
        self._prompts[key] = prompt
        return prompt

    def _stream_cuda(self, path: Path, ref_text: str | None, text: str, language: str, key: str = "") -> Iterator[Audio]:
        model = self._load_cuda()
        # Só o timbre (x-vector): copiar o áudio da referência (ICL) deixava a voz
        # diferente a cada frase.
        kwargs: dict = {"xvec_only": True}
        with self._gen:
            if key in self._profiles:
                try:
                    kwargs = {"voice_clone_prompt": self._profile_prompt(model, key, path)}
                except Exception:  # noqa: BLE001 sem perfil, a voz sai do trecho como antes
                    self._profiles.pop(key, None)
            # Semente fixa e temperatura mais baixa: com a amostragem padrão (0,9) o
            # timbre variava de uma frase para outra.
            import torch

            torch.manual_seed(SEED)
            if "voice_clone_prompt" not in kwargs:
                kwargs["ref_audio"] = str(path)
            for chunk, sr, _timing in model.generate_voice_clone_streaming(
                text=text, language=language, chunk_size=self.chunk_steps,
                temperature=TEMPERATURE, **kwargs
            ):
                a = _to_numpy(chunk)
                if a.size:
                    yield Audio(a, int(sr))

    def _say_mlx(self, path: Path, ref_text: str | None, text: str, language: str) -> Audio:
        model = self._load_mlx()
        with self._gen:
            return self._collect(model, path, ref_text, text)

    @staticmethod
    def _collect(model, path: Path, ref_text: str | None, text: str) -> Audio:
        # O Qwen3-TTS detecta o idioma pelo texto; a referência dá o timbre.
        results = list(model.generate(text=text, ref_audio=str(path), ref_text=ref_text))
        parts = [np.asarray(r.audio, dtype=np.float32).reshape(-1) for r in results if r.audio is not None]
        if not parts:
            raise ValueError("a voz não gerou áudio")
        sr = int(getattr(results[0], "sample_rate", 0) or getattr(model, "sample_rate", 24000))
        return Audio(np.concatenate(parts), sr)


def _patch_qwen_tts_rope() -> None:
    """O qwen-tts-hf registra um RoPE "default" que lê `config.rope_theta`. No
    transformers 5 o valor mudou para `config.rope_parameters["rope_theta"]` (o
    MimiConfig do tokenizer nem tem mais o atributo) e a voz não carregava:
    "'MimiConfig' object has no attribute 'rope_theta'". Troca por uma versão que
    procura nos dois lugares."""
    try:
        import qwen_tts._transformers_compat as compat
        from transformers.modeling_rope_utils import ROPE_INIT_FUNCTIONS
    except ImportError:
        return
    original = getattr(compat, "_default_rope_parameters", None)
    if original is None or getattr(original, "_multua", False):
        return

    def robust(config, device=None, seq_len=None, layer_type=None):
        if getattr(config, "rope_theta", None) is None:
            params = getattr(config, "rope_parameters", None) or {}
            if layer_type and isinstance(params.get(layer_type), dict):
                params = params[layer_type]
            theta = params.get("rope_theta", 10000.0) if isinstance(params, dict) else 10000.0
            try:
                object.__setattr__(config, "rope_theta", theta)
            except Exception:  # noqa: BLE001
                pass
        return original(config, device, seq_len, layer_type)

    robust._multua = True  # type: ignore[attr-defined]
    compat._default_rope_parameters = robust
    compat.patch_transformers_rope_registry()
    ROPE_INIT_FUNCTIONS["default"] = robust


def _to_numpy(chunk) -> np.ndarray:
    if hasattr(chunk, "detach"):  # tensor do torch
        chunk = chunk.detach().float().cpu().numpy()
    return np.asarray(chunk, dtype=np.float32).reshape(-1)


def _resample(a: Audio, sr: int) -> Audio:
    if a.sr == sr or len(a.samples) == 0:
        return a
    n = int(round(len(a.samples) * sr / a.sr))
    x = np.linspace(0, len(a.samples) - 1, n)
    return Audio(np.interp(x, np.arange(len(a.samples)), a.samples).astype(np.float32), sr)


def _trim(a: Audio, floor_db: float = -40) -> Audio:
    """Tira o silêncio do começo e do fim (com 0,15 s de folga)."""
    s = a.samples
    if len(s) == 0:
        return a
    win = max(int(a.sr * 0.02), 1)
    n = len(s) // win
    if n == 0:
        return a
    rms = np.sqrt((s[: n * win].reshape(n, win) ** 2).mean(axis=1) + 1e-12)
    db = 20 * np.log10(rms / (rms.max() + 1e-12))
    on = np.where(db > floor_db)[0]
    if len(on) == 0:
        return a
    pad = int(a.sr * 0.15)
    start = max(on[0] * win - pad, 0)
    end = min((on[-1] + 1) * win + pad, len(s))
    return Audio(s[start:end], a.sr)


def _normalize(s: np.ndarray, peak: float = 0.9) -> np.ndarray:
    m = float(np.abs(s).max()) if len(s) else 0.0
    return s if m < 1e-4 else (s * (peak / m)).astype(np.float32)
