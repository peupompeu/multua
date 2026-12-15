"""Manchas de Rorschach em aquarela, no estilo das referências do Pedro.

Cada mancha é uma soma de "derramamentos" de tinta colorida, espelhados no eixo
vertical. Cada derramamento tem:
  - borda irregular e franjada (tinta que escorre no papel),
  - borda mais escura (o pigmento se acumula na borda ao secar),
  - granulação por dentro e transparência (as cores se misturam onde cruzam),
  - respingos e traços finos que saem do centro.

Saídas: RGBA "luminosa" (cor + alfa, para o fundo preto do app) e versão em
papel branco (mistura subtrativa), além de caleidoscópio (simetria radial).

    python3 tool/watercolor.py --sheet 0-11 --out /tmp/sheet.png
    python3 tool/watercolor.py --seed 3 --out /tmp/blot.png --size 1024
"""

import argparse

import numpy as np
from PIL import Image
from scipy import ndimage

# Famílias de cor tiradas das referências: rosa/azul, roxo/magenta,
# laranja/ocre, azul profundo e preto de nanquim.
PALETTES = [
    [(232, 69, 122), (42, 75, 215), (150, 60, 200)],  # rosa e azul
    [(160, 40, 230), (230, 60, 190), (60, 40, 170)],  # roxo e magenta
    [(240, 140, 36), (220, 70, 40), (250, 190, 70)],  # laranja e ocre
    [(40, 90, 220), (20, 40, 120), (90, 160, 240)],  # azuis
    [(232, 69, 122), (240, 140, 36), (150, 60, 200)],  # rosa, laranja, roxo
]
INK = (235, 235, 240)  # "nanquim" no fundo preto é branco


def _noise(rng, n, cells, octaves=4):
    out = np.zeros((n, n), np.float32)
    amp, total = 1.0, 0.0
    for o in range(octaves):
        c = cells * 2**o
        base = rng.standard_normal((c + 1, c + 1)).astype(np.float32)
        out += amp * ndimage.zoom(base, n / (c + 1), order=1)[:n, :n]
        total += amp
        amp *= 0.5
    out /= total
    return out / (np.abs(out).max() + 1e-6)


def _sym(a):
    return (a + a[:, ::-1]) / 2


def _gauss(px, py, cx, cy, sx, sy, a=0.0):
    qx = (px - cx) * np.cos(a) + (py - cy) * np.sin(a)
    qy = -(px - cx) * np.sin(a) + (py - cy) * np.cos(a)
    return np.exp(-((qx / sx) ** 2 + (qy / sy) ** 2) / 2)


def pours(seed, n, mono=False):
    """Lista de (densidade [0,1] n x n, cor) já espelhadas."""
    rng = np.random.default_rng(seed)
    pal = PALETTES[seed % len(PALETTES)]
    ys, xs = np.mgrid[0:n, 0:n].astype(np.float32)
    u = xs / (n - 1) * 2 - 1
    v = ys / (n - 1) * 2 - 1
    ax = np.abs(u)
    # Distorção grossa e fina, ambas simétricas.
    du = _sym(_noise(rng, n, 3)) * 0.07 + _sym(_noise(rng, n, 20, 3)) * 0.02
    dv = _sym(_noise(rng, n, 3)) * 0.07 + _sym(_noise(rng, n, 20, 3)) * 0.02
    px, py = ax + du, v + dv
    vign = np.clip((1 - np.sqrt((u / 0.96) ** 2 + (v / 0.94) ** 2)) * 5, 0, 1)

    out = []
    k = int(rng.integers(6, 10))
    for i in range(k):
        f = np.zeros((n, n), np.float32)
        # Cada derramamento: alguns lobos agrupados.
        cx0 = rng.uniform(0.0, 0.55) if i else 0.0
        cy0 = rng.uniform(-0.5, 0.5)
        for _ in range(int(rng.integers(2, 5))):
            cx = max(0.0, cx0 + rng.uniform(-0.15, 0.2))
            cy = cy0 + rng.uniform(-0.2, 0.2)
            f += _gauss(
                px, py, cx, cy, rng.uniform(0.05, 0.16), rng.uniform(0.04, 0.14),
                rng.uniform(-1.2, 1.2),
            )
        # Franja: ruído fino só na borda.
        fringe = _sym(_noise(rng, n, 64, 3))
        f = f + fringe * 0.16 + _sym(_noise(rng, n, 10, 2)) * 0.08
        f *= vign
        m = np.clip((f - 0.45) / 0.05, 0, 1)
        # Borda mais escura: diferença entre a máscara e ela borrada.
        blur = ndimage.gaussian_filter(m, n / 160)
        edge = np.clip(m - blur, 0, 1) * 2.2
        gran = 0.75 + 0.25 * _sym(_noise(rng, n, 30, 3))
        dens = m * (0.35 + 0.35 * rng.random()) * gran + edge * 0.55
        # Backruns: linhas de pigmento dentro da mancha (a "couve-flor").
        bn = _sym(_noise(rng, n, 6, 3))
        band = np.exp(-(((bn - rng.uniform(-0.3, 0.3)) / 0.025) ** 2))
        dens += band * m * 0.35
        # Halo molhado: pigmento que vazou para fora, bem fraco.
        dens += ndimage.gaussian_filter(m, n / 60) * (1 - m) * 0.18
        # Gradiente interno: mais pigmento perto do centro do derramamento.
        dens *= 0.75 + 0.5 * _gauss(px, py, cx0, cy0, 0.25, 0.25)
        color = INK if mono else pal[i % len(pal)]
        out.append((np.clip(dens, 0, 1), color))

    # Respingos.
    sp = np.zeros((n, n), np.float32)
    for _ in range(int(rng.integers(10, 22))):
        cx = rng.uniform(0.1, 0.85)
        cy = rng.uniform(-0.85, 0.85)
        s = rng.uniform(0.004, 0.02)
        sp += _gauss(ax, v, cx, cy, s, s * rng.uniform(0.7, 1.3))
    sp = np.clip((sp - 0.5) / 0.1, 0, 1) * vign
    out.append((sp * 0.85, INK if mono else pal[0]))
    return out


def lines(seed, n, count=7):
    """Traços finos que saem do centro, espelhados (referência do nanquim)."""
    rng = np.random.default_rng(seed + 77)
    img = Image.new("L", (n, n), 0)
    from PIL import ImageDraw

    d = ImageDraw.Draw(img)
    for _ in range(count):
        a = rng.uniform(-1.3, 1.3)
        r = rng.uniform(0.45, 0.92)
        bend = rng.uniform(-0.4, 0.4)
        pts = []
        for t in np.linspace(0.08, 1, 40):
            ang = a + bend * t * t
            pts.append((t * r * np.cos(ang), t * r * np.sin(ang)))
        for side in (1, -1):
            xy = [((side * x + 1) / 2 * n, (y + 1) / 2 * n) for x, y in pts]
            d.line(xy, fill=int(rng.uniform(40, 100)), width=max(1, n // 900))
    return np.asarray(img, np.float32) / 255


def render_rgba(seed, size=512, mono=False, with_lines=True):
    """Mancha luminosa para fundo escuro: RGBA não pré-multiplicado."""
    n = size
    acc = np.zeros((n, n, 3), np.float32)
    alpha = np.zeros((n, n), np.float32)
    layers = pours(seed, n, mono)
    if with_lines:
        layers.insert(0, (lines(seed, n) * 0.6, INK if mono else (255, 255, 255)))
    for dens, col in layers:
        c = np.array(col, np.float32) / 255
        # "over" com transparência: cores se misturam onde se cruzam.
        acc = acc * (1 - dens[..., None]) + c * dens[..., None]
        alpha = alpha * (1 - dens) + dens
    rgb = np.where(alpha[..., None] > 1e-4, acc / np.maximum(alpha[..., None], 1e-4), 0)
    out = np.dstack([np.clip(rgb, 0, 1), np.clip(alpha * 1.15, 0, 1)])
    return Image.fromarray((out * 255).astype(np.uint8), "RGBA")


def render_paper(seed, size=512, mono=False):
    """Versão em papel: mistura subtrativa como aquarela de verdade."""
    n = size
    paper = np.ones((n, n, 3), np.float32) * np.array([0.98, 0.97, 0.95], np.float32)
    absorb = np.zeros((n, n, 3), np.float32)
    layers = pours(seed, n, mono)
    layers.insert(0, (lines(seed, n) * 0.6, (20, 20, 30)))
    for dens, col in layers:
        c = np.array((20, 20, 30) if mono else col, np.float32) / 255
        absorb += dens[..., None] * -np.log(np.clip(c, 0.03, 1)) * 1.4
    out = paper * np.exp(-absorb)
    return Image.fromarray((np.clip(out, 0, 1) * 255).astype(np.uint8), "RGB")


def kaleido(img, slices=8, ring=0.5, inner=0.55):
    """Caleidoscópio: a mancha gira em [slices] cópias ao redor do centro,
    cada uma espelhada em relação à vizinha, e uma menor fica no meio."""
    n = img.size[0]
    out = Image.new("RGBA", (n, n), (0, 0, 0, 0))
    small = img.resize((int(n * ring), int(n * ring)), Image.LANCZOS)
    for i in range(slices):
        piece = small if i % 2 == 0 else small.transpose(Image.FLIP_LEFT_RIGHT)
        layer = Image.new("RGBA", (n, n), (0, 0, 0, 0))
        layer.alpha_composite(piece, ((n - piece.size[0]) // 2, int(n * 0.02)))
        layer = layer.rotate(-360 * i / slices, resample=Image.BICUBIC)
        a = np.asarray(layer).copy()
        a[..., 3] = (a[..., 3] * 0.8).astype(np.uint8)
        out.alpha_composite(Image.fromarray(a))
    core = img.resize((int(n * inner * ring * 1.6),) * 2, Image.LANCZOS)
    out.alpha_composite(core, ((n - core.size[0]) // 2,) * 2)
    return out


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--seed", type=int, default=3)
    p.add_argument("--size", type=int, default=512)
    p.add_argument("--sheet")
    p.add_argument("--paper", action="store_true")
    p.add_argument("--out", required=True)
    a = p.parse_args()
    if a.sheet:
        lo, hi = (int(x) for x in a.sheet.split("-"))
        seeds = list(range(lo, hi + 1))
        cols, cell = 6, 300
        rows = (len(seeds) + cols - 1) // cols
        sheet = Image.new("RGB", (cols * cell, rows * cell * 2), (0, 0, 0))
        for i, s in enumerate(seeds):
            x, y = (i % cols) * cell, (i // cols) * cell * 2
            im = render_rgba(s, cell)
            bg = Image.new("RGBA", (cell, cell), (0, 0, 0, 255))
            bg.alpha_composite(im)
            sheet.paste(bg.convert("RGB"), (x, y))
            sheet.paste(render_paper(s, cell), (x, y + cell))
        sheet.save(a.out)
    else:
        im = render_paper(a.seed, a.size) if a.paper else render_rgba(a.seed, a.size)
        im.save(a.out)


if __name__ == "__main__":
    main()
