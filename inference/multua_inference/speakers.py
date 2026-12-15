"""Quem fala em cada trecho: separa a voz da pessoa da de quem estava junto.

Compara o "timbre" (vetor do codificador de voz do Qwen3-TTS) de cada trecho com o
da pessoa. Os vetores crus são todos parecidos (cosseno > 0,9 até entre pessoas
diferentes), então antes se tira a média de um fundo de vozes variadas; aí a mesma
pessoa fica perto de 0,7 e outra perto de 0.
"""

from __future__ import annotations

import os
from typing import Callable

import numpy as np

SR = 24000
WIN = 1.5  # segundos por janela: menos que isso o vetor fica instável
HOP = 0.75
# Calibrado com trechos reais (mesma pessoa: janelas ≥ 0,5, mediana 0,7) e vozes
# sintéticas de outras pessoas (≤ 0,14). Ajustável sem deploy de código.
THRESHOLD = float(os.environ.get("SPEAKER_THRESHOLD", "0.4"))

Embed = Callable[[np.ndarray], np.ndarray]


def _unit(x: np.ndarray) -> np.ndarray:
    return x / (np.linalg.norm(x) + 1e-9)


def _windows(a: np.ndarray) -> list[tuple[int, int]]:
    w, h = int(WIN * SR), int(HOP * SR)
    spans = [(0, len(a))] if len(a) <= w else [(s, s + w) for s in range(0, len(a) - w + 1, h)]
    # Silêncio não diz de quem é a voz.
    return [(s, e) for s, e in spans if np.sqrt(np.mean(a[s:e] ** 2)) > 0.01]


def _merge(spans: list[tuple[int, int]]) -> list[tuple[int, int]]:
    out: list[list[int]] = []
    for s, e in spans:
        if out and s <= out[-1][1]:
            out[-1][1] = max(out[-1][1], e)
        else:
            out.append([s, e])
    return [(s, e) for s, e in out]


def sort_clips(embed: Embed, background: np.ndarray, owner: list[np.ndarray], clips: list[np.ndarray]) -> list[dict]:
    """Para cada trecho (24 kHz mono): a nota do trecho inteiro, as partes que são
    da pessoa (em amostras) e se há outra voz junto. Sem `owner`, a pessoa é a voz
    que domina os trechos."""
    vec = lambda a: _unit(embed(a) - background)  # noqa: E731
    whole = [vec(a) for a in clips]
    if owner:
        ref = _unit(np.mean([vec(a) for a in owner], axis=0))
    else:
        ref = _unit(np.mean(whole, axis=0))
        for _ in range(2):  # tira quem destoa e recalcula
            keep = [e for e in whole if e @ ref >= THRESHOLD] or whole
            ref = _unit(np.mean(keep, axis=0))
    out = []
    for a, e in zip(clips, whole):
        scored = [(s, t, float(vec(a[s:t]) @ ref)) for s, t in _windows(a)]
        own = _merge([(s, t) for s, t, x in scored if x >= THRESHOLD])
        out.append({
            "score": float(e @ ref),
            "own": own,
            "other": bool(scored) and not own,
            "mixed": bool(own) and any(x < THRESHOLD for *_, x in scored),
            "windows": [(s / SR, t / SR, round(x, 3)) for s, t, x in scored],
        })
    return out


def centroid(embed: Embed, background: np.ndarray, clips: list[np.ndarray]) -> np.ndarray:
    """O timbre médio de vários áudios, já sem o fundo."""
    return _unit(np.mean([_unit(embed(a) - background) for a in clips], axis=0))


def snr_db(a: np.ndarray) -> float:
    """Distância entre as partes altas (fala) e baixas (fundo) do trecho, em dB."""
    n = int(0.03 * SR)
    if len(a) < n * 10:
        return 0.0
    frames = a[: len(a) // n * n].reshape(-1, n)
    level = 20 * np.log10(np.sqrt(np.mean(frames**2, axis=1)) + 1e-5)
    return round(float(np.percentile(level, 90) - np.percentile(level, 10)), 1)


def cut(a: np.ndarray, spans: list[tuple[int, int]]) -> np.ndarray:
    """Só as partes da pessoa, com uma pausa curta entre elas."""
    gap = np.zeros(int(0.15 * SR), dtype=np.float32)
    parts: list[np.ndarray] = []
    for s, e in spans:
        if parts:
            parts.append(gap)
        parts.append(a[s:e])
    return np.concatenate(parts) if parts else np.zeros(0, dtype=np.float32)
