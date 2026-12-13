"""Voz clonada para a conversa ao vivo: a pessoa fala com o próprio clone e ele
responde na voz dela, frase a frase.

O que importa aqui é o atraso. Por isso:
- a referência de voz é guardada uma vez por `voice_key` e reaproveitada em toda
  frase (a API só manda o áudio de referência na primeira vez);
- no Mac com Apple Silicon usa o Qwen3-TTS em MLX (mlx-audio), bem mais rápido
  que o PyTorch na CPU; nos outros lugares cai no motor de voz do backend.

LIVE_TTS_ENGINE: auto (padrão), mlx ou backend.
LIVE_TTS_MODEL: modelo MLX (padrão mlx-community/Qwen3-TTS-12Hz-0.6B-Base-6bit).

Medido num MacBook Air M4 (frases de ~4 s, referência de 6 s): o 6bit em streaming
solta o primeiro trecho em ~0,4 s e gera duas vezes mais rápido que a fala (RTF
~0,5); o bf16 sem streaming levava 4,5 s e RTF ~1,2. Com o modelo de texto
gerando ao mesmo tempo o RTF passa de 1, por isso o app reveza os dois.
"""

from __future__ import annotations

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

MAX_VOICES = 8


def _mlx_available() -> bool:
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        return False
    try:
        import mlx_audio  # noqa: F401
    except ImportError:
        return False
    return True


class LiveVoice:
    def __init__(self, backend) -> None:
        self.backend = backend
        self._voices: OrderedDict[str, tuple[Audio, str | None, Path]] = OrderedDict()
        self._lock = threading.Lock()
        # Uma síntese por vez: o MLX não divide bem o chip entre duas.
        self._gen = threading.Lock()
        self._model = None
        engine = os.environ.get("LIVE_TTS_ENGINE", "auto")
        if backend.name != "models":
            engine = "backend"
        elif engine == "auto":
            engine = "mlx" if _mlx_available() else "backend"
        self.engine = engine
        self.model_id = os.environ.get("LIVE_TTS_MODEL", "mlx-community/Qwen3-TTS-12Hz-0.6B-Base-6bit")
        self._tmp = Path(tempfile.mkdtemp(prefix="multua-live-"))

    # Referências ------------------------------------------------------------

    def knows(self, key: str) -> bool:
        return key in self._voices

    def remember(self, key: str, ref: Audio, ref_text: str | None) -> None:
        # Referência longa só atrasa: 8 s bastam para o timbre.
        n = int(ref.sr * 8)
        ref = Audio(ref.samples[:n], ref.sr)
        path = self._tmp / f"{abs(hash(key))}.wav"
        sf.write(path, ref.samples, ref.sr)
        with self._lock:
            self._voices[key] = (ref, (ref_text or None), path)
            self._voices.move_to_end(key)
            while len(self._voices) > MAX_VOICES:
                _, (_, _, old) = self._voices.popitem(last=False)
                old.unlink(missing_ok=True)

    # Síntese ----------------------------------------------------------------

    def load(self) -> None:
        if self.engine == "mlx":
            self._load_mlx()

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
        return self.backend.voice(text, language, ref, ref_text)

    def stream(self, key: str, text: str, language: str = "Portuguese") -> Iterator[Audio]:
        """A frase em trechos de ~0,3 s, assim que cada um fica pronto."""
        ref, ref_text, path = self._voices[key]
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
