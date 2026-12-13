"""Limpeza da voz de referência. O Qwen3-TTS imita tudo que está na referência,
inclusive o chiado do microfone e o eco da sala; com a referência limpa, a voz
clonada sai limpa.

Usa o DeepFilterNet (MIT/Apache-2.0, feito para fala) quando instalado
(`pip install deepfilternet`); se não, o noisereduce (MIT, filtro espectral);
sem nenhum dos dois, devolve o áudio como veio. VOICE_CLEAN=0 desliga.
"""

from __future__ import annotations

import os
import threading

import numpy as np

from .backends import Audio

_lock = threading.Lock()
_df = None  # (model, state) do DeepFilterNet, carregado uma vez
_engine: str | None = None


def engine() -> str:
    global _engine
    if _engine is None:
        if os.environ.get("VOICE_CLEAN", "1") == "0":
            _engine = "off"
        else:
            try:
                import df.enhance  # noqa: F401

                _engine = "deepfilternet"
            except Exception:  # noqa: BLE001 - pacote ausente ou quebrado
                try:
                    import noisereduce  # noqa: F401

                    _engine = "noisereduce"
                except ImportError:
                    _engine = "off"
    return _engine


def clean(a: Audio) -> Audio:
    if len(a.samples) == 0:
        return a
    e = engine()
    try:
        if e == "deepfilternet":
            return _deepfilter(a)
        if e == "noisereduce":
            return _spectral(a)
    except Exception:  # noqa: BLE001 - limpar é melhoria; sem ela, segue o original
        return a
    return a


def _deepfilter(a: Audio) -> Audio:
    global _df
    import torch
    from df.enhance import enhance, init_df

    with _lock:
        if _df is None:
            model, state, _ = init_df(log_level="ERROR")
            _df = (model, state)
        model, state = _df
        sr = state.sr()
        x = _resample(a.samples, a.sr, sr)
        y = enhance(model, state, torch.from_numpy(x).unsqueeze(0)).squeeze(0).numpy()
    return Audio(_resample(y.astype(np.float32), sr, a.sr), a.sr)


def _spectral(a: Audio) -> Audio:
    import noisereduce as nr

    y = nr.reduce_noise(y=a.samples, sr=a.sr, stationary=True, prop_decrease=0.85)
    return Audio(np.asarray(y, dtype=np.float32), a.sr)


def _resample(x: np.ndarray, sr: int, to: int) -> np.ndarray:
    if sr == to or len(x) == 0:
        return x.astype(np.float32)
    n = int(round(len(x) * to / sr))
    return np.interp(np.linspace(0, len(x) - 1, n), np.arange(len(x)), x).astype(np.float32)
