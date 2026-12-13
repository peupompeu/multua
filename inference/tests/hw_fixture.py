"""Amostra sintética de "letra à mão" para testes: fonte de traço do OpenCV, letra por
letra com tremor, inclinação, sombra no papel e o verso da folha aparecendo fraco."""

from __future__ import annotations

import cv2
import numpy as np
from PIL import Image

TEXT = """Hoje acordei cedo e fui caminhar no parque
perto de casa. O dia estava bonito, com sol
e um vento fresco. Depois tomei um cafe com
pao e fiquei lendo o jornal na varanda."""


def sample_image(text: str = TEXT, seed: int = 1, scale: float = 1.3) -> Image.Image:
    rng = np.random.default_rng(seed)
    W, H = 1400, 160 + 120 * len(text.splitlines())
    ink = np.zeros((H, W), np.uint8)
    font = cv2.FONT_HERSHEY_SCRIPT_SIMPLEX
    y = 130
    for line in text.splitlines():
        x = 70 + int(rng.normal(0, 4))
        for word in line.split():
            for ch in word:
                (tw, _), _ = cv2.getTextSize(ch, font, scale, 2)
                cv2.putText(ink, ch, (x, y + int(rng.normal(0, 1.2))), font, scale * rng.uniform(0.96, 1.04), 255, 2, cv2.LINE_AA)
                x += tw - 2
            x += int(28 * rng.uniform(0.85, 1.15))
        y += 120
    t = np.tan(np.radians(10))
    ink = cv2.warpAffine(ink, np.float32([[1, -t, t * H * 0.5], [0, 1, 0]]), (W, H))
    gy, gx = np.mgrid[0:H, 0:W].astype(np.float32)
    paper = 235 - 40 * (gx / W) - 15 * (gy / H)  # sombra/gradiente
    back = cv2.GaussianBlur(np.roll(ink, 300, axis=1)[:, ::-1].astype(np.float32), (0, 0), 2) * 0.05
    rgb = np.stack([paper - back] * 3, -1)
    color = np.array([30, 40, 110], np.float32)
    a = ink.astype(np.float32)[..., None] / 255
    rgb = rgb * (1 - a) + color * a
    rgb += rng.normal(0, 2, rgb.shape)
    return Image.fromarray(np.clip(rgb, 0, 255).astype(np.uint8))
