"""Gera a mancha de Rorschach do ícone do Multua.

A mancha nasce de uma semente: blobs gaussianos num lado, borda irregular de
ruído e respingos, tudo espelhado no eixo vertical. Branco sobre preto, como o
resto do app. Uso:

    python3 tool/rorschach_icon.py --seed 7 --out /tmp/blot.png --size 1024
    python3 tool/rorschach_icon.py --sheet 0-23 --out /tmp/sheet.png

Precisa de numpy, scipy e Pillow.
"""

import argparse

import numpy as np
from PIL import Image
from scipy import ndimage


def _noise(rng, n, cells, octaves=4):
    """Ruído fractal suave (value noise somado em oitavas), em [-1, 1]."""
    out = np.zeros((n, n), np.float32)
    amp, total = 1.0, 0.0
    for o in range(octaves):
        c = cells * 2**o
        base = rng.standard_normal((c + 1, c + 1)).astype(np.float32)
        out += amp * ndimage.zoom(base, n / (c + 1), order=3)[:n, :n]
        total += amp
        amp *= 0.5
    out /= total
    return out / (np.abs(out).max() + 1e-6)


def blot_mask(seed, n=1024):
    """Máscara [0, 1] da mancha num quadrado n x n, espelhada no eixo vertical."""
    rng = np.random.default_rng(seed)
    ys, xs = np.mgrid[0:n, 0:n].astype(np.float32)
    # Coordenadas normalizadas: x em [-1, 1] (0 é o eixo), y em [-1, 1].
    u = xs / (n - 1) * 2 - 1
    v = ys / (n - 1) * 2 - 1
    ax = np.abs(u)  # espelhamento: só o lado direito é desenhado

    # Distorção da borda por ruído (borda de tinta que escorreu no papel).
    du = _noise(rng, n, 3) * 0.06 + _noise(rng, n, 14, octaves=3) * 0.018
    dv = _noise(rng, n, 3) * 0.06 + _noise(rng, n, 14, octaves=3) * 0.018
    # O ruído também precisa ser simétrico.
    du = (du + du[:, ::-1]) / 2
    dv = (dv + dv[:, ::-1]) / 2
    px, py = ax + du, v + dv

    field = np.zeros((n, n), np.float32)
    # Corpo central colado ao eixo: é o que deixa a mancha contínua.
    k = rng.integers(3, 5)
    for i in range(k):
        cy = -0.55 + 1.1 * (i + rng.uniform(0.1, 0.9)) / k
        sx = rng.uniform(0.10, 0.22)
        sy = rng.uniform(0.10, 0.22)
        field += np.exp(-((px / sx) ** 2 + ((py - cy) / sy) ** 2) / 2)
    # Lobos laterais (asas, braços, rostos).
    for _ in range(rng.integers(4, 7)):
        cx = rng.uniform(0.2, 0.7)
        cy = rng.uniform(-0.6, 0.6)
        sx = rng.uniform(0.06, 0.18)
        sy = rng.uniform(0.05, 0.16)
        a = rng.uniform(-1.2, 1.2)
        qx = (px - cx) * np.cos(a) + (py - cy) * np.sin(a)
        qy = -(px - cx) * np.sin(a) + (py - cy) * np.cos(a)
        field += rng.uniform(0.7, 1.1) * np.exp(-((qx / sx) ** 2 + (qy / sy) ** 2) / 2)

    # Vazios internos: os "olhos" que toda prancha de Rorschach tem.
    for _ in range(rng.integers(1, 4)):
        cx = rng.uniform(0.05, 0.35)
        cy = rng.uniform(-0.45, 0.45)
        sx = rng.uniform(0.02, 0.06)
        sy = rng.uniform(0.015, 0.05)
        field -= 1.6 * np.exp(-(((px - cx) / sx) ** 2 + ((py - cy) / sy) ** 2) / 2)

    # Textura fina na borda.
    fine = _noise(rng, n, 24, octaves=2)
    fine = (fine + fine[:, ::-1]) / 2
    field += fine * 0.09

    # Respingos: pontinhos soltos perto da mancha.
    for _ in range(rng.integers(5, 10)):
        cx = rng.uniform(0.25, 0.78)
        cy = rng.uniform(-0.78, 0.78)
        s = rng.uniform(0.008, 0.022)
        field += 1.2 * np.exp(-(((ax - cx) ** 2 + (v - cy) ** 2) / s**2) / 2)

    # Vinheta: nada encosta na borda do ícone.
    r = np.sqrt((u / 0.92) ** 2 + (v / 0.88) ** 2)
    field *= np.clip((1 - r) * 4, 0, 1)

    t = 0.5
    edge = 0.012  # borda nítida; o supersampling cuida do serrilhado
    return np.clip((field - t) / edge + 0.5, 0, 1)


def render(seed, size=1024, ss=2, tone=True):
    n = size * ss
    m = blot_mask(seed, n)
    img = m
    if tone:
        # Leve variação tonal dentro da tinta, como uma mancha real.
        rng = np.random.default_rng(seed + 1000)
        g = _noise(rng, n, 6, octaves=3)
        g = (g + g[:, ::-1]) / 2
        img = m * (0.90 + 0.10 * g)
        # Dobra do papel: um fio mais escuro no eixo, quase invisível.
        xs = np.abs(np.arange(n) - (n - 1) / 2) / n
        img = img * (1 - 0.05 * np.exp(-(xs / 0.004) ** 2))[None, :]
    out = Image.fromarray((np.clip(img, 0, 1) * 255).astype(np.uint8), "L")
    return out.resize((size, size), Image.LANCZOS)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--seed", type=int, default=7)
    p.add_argument("--size", type=int, default=1024)
    p.add_argument("--sheet", help="intervalo de sementes, ex. 0-23")
    p.add_argument("--out", required=True)
    a = p.parse_args()
    if a.sheet:
        lo, hi = (int(x) for x in a.sheet.split("-"))
        seeds = list(range(lo, hi + 1))
        cols = 6
        rows = (len(seeds) + cols - 1) // cols
        cell = 256
        sheet = Image.new("L", (cols * cell, rows * cell), 0)
        for i, s in enumerate(seeds):
            im = render(s, cell, ss=2)
            sheet.paste(im, ((i % cols) * cell, (i // cols) * cell))
        sheet.save(a.out)
        print("sementes", seeds)
    else:
        render(a.seed, a.size).save(a.out)


if __name__ == "__main__":
    main()
