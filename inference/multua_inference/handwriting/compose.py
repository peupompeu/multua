"""Etapas 3 a 7: compor palavras com blocos reais, variar, unificar o traço,
diagramar como uma pessoa e dar o acabamento."""

from __future__ import annotations

import unicodedata
from dataclasses import dataclass, field

import cv2
import numpy as np
from PIL import Image
from scipy import ndimage

from .extract import XH, Piece, Profile

PAGES = {"a4": (210, 297), "a5": (148, 210), "carta": (216, 279)}
# Altura-x típica de quem escreve à mão, em mm, quando a amostra não diz a escala.
DEFAULT_XH_MM = 2.6

ACCENTS = {"́": "acute", "̀": "grave", "̃": "tilde", "̂": "circ", "̈": "diaer", "̧": "cedilla"}


@dataclass
class Report:
    missing: list[str] = field(default_factory=list)
    improvised: dict[str, str] = field(default_factory=dict)
    scarce: list[str] = field(default_factory=list)
    counts: dict[str, int] = field(default_factory=dict)
    notes: list[str] = field(default_factory=list)

    def as_dict(self) -> dict:
        return {
            "missing": self.missing,
            "improvised": self.improvised,
            "scarce": self.scarce,
            "counts": self.counts,
            "notes": self.notes,
        }


def inventory(prof: Profile, text: str) -> Report:
    rep = Report()
    chars = sorted({c for c in unicodedata.normalize("NFC", text) if not c.isspace()})
    for c in chars:
        n = prof.count(c)
        rep.counts[c] = n
        if n == 0:
            rep.missing.append(c)
            rep.improvised[c] = _plan(prof, c)
        elif n < 3:
            rep.scarce.append(c)
    if rep.missing:
        frac = len(rep.missing) / max(len(chars), 1)
        if frac > 0.2:
            rep.notes.append(
                f"{len(rep.missing)} de {len(chars)} caracteres não têm amostra; uma folha com cada caractere repetido melhora muito o resultado"
            )
    return rep


def _plan(prof: Profile, c: str) -> str:
    base = unicodedata.normalize("NFD", c)
    if len(base) > 1 and base[1:] and all(m in ACCENTS for m in base[1:]):
        if prof.count(base[0]) or prof.count(base[0].swapcase()):
            return f"letra '{base[0]}' da pessoa com acento desenhado no traço dela"
    if c.swapcase() != c and prof.count(c.swapcase()):
        return f"'{c.swapcase()}' da pessoa redimensionada"
    return "forma desenhada no traço dela (sem amostra parecida)"


# ---------- peças ----------


class Picker:
    """Escolhe recortes evitando repetir o mesmo perto (etapa 4)."""

    def __init__(self, prof: Profile, rng: np.random.Generator):
        self.prof, self.rng = prof, rng
        self.recent: list[int] = []

    def _choose(self, options: list[Piece]) -> Piece:
        fresh = [p for p in options if p.sid not in self.recent[-40:]]
        pool = fresh or options
        # Recortes do texto corrido valem mais que os da folha de caracteres.
        w = np.array([2.0 if p.source == "corrido" else 1.0 for p in pool])
        p = pool[int(self.rng.choice(len(pool), p=w / w.sum()))]
        self.recent.append(p.sid)
        return p

    def block(self, word: str, i: int) -> Piece | None:
        """O maior trecho real que começa em word[i]. A palavra inteira, quando a pessoa
        já a escreveu, vem sem cortes (o melhor caso)."""
        if i == 0:
            whole = [w for w in self.prof.words if w.text == word]
            if whole:
                return self._choose(whole)
        for j in range(len(word), i + 1, -1):
            sub = word[i:j]
            opts = []
            for w in self.prof.words:
                k = w.text.find(sub)
                while k >= 0:
                    opts.append(w.slice(k, k + len(sub)))
                    k = w.text.find(sub, k + 1)
            if opts:
                return self._choose(opts)
        return None

    def glyph(self, c: str) -> Piece | None:
        opts = self.prof.glyphs.get(c)
        return self._choose(opts) if opts else None


def _resized(p: Piece, f: float) -> Piece:
    h, w = p.mask.shape
    m = cv2.resize(p.mask, (max(1, round(w * f)), max(1, round(h * f))), interpolation=cv2.INTER_AREA)
    return Piece(p.text, m, p.baseline * f, [round(c * f) for c in p.cuts], p.source, p.sid)


def _drawn(c: str, stroke: float) -> Piece:
    """Caractere sem amostra: desenhado com a fonte de traço do OpenCV, ajustado à altura-x."""
    font = cv2.FONT_HERSHEY_SCRIPT_SIMPLEX
    ch = c if ord(c) < 127 else "?"
    # Altura real do "x" desenhado em escala 1, para casar com a altura-x de trabalho.
    probe = np.zeros((60, 40), np.uint8)
    cv2.putText(probe, "x", (5, 40), font, 1.0, 255, 1, cv2.LINE_AA)
    rows = np.nonzero(probe.max(axis=1))[0]
    f = XH / max(rows[-1] - rows[0] + 1, 1)
    (tw, th), base = cv2.getTextSize(ch, font, f, 1)
    W, H = tw + 16, th + base + 16
    img = np.zeros((H, W), np.uint8)
    cv2.putText(img, ch, (8, th + 8), font, f, 255, max(1, round(stroke * 0.5)), cv2.LINE_AA)
    baseline = th + 8
    xs = np.nonzero(img.max(axis=0))[0]
    if len(xs):
        img = img[:, xs[0] : xs[-1] + 1]
    return Piece(c, img.astype(np.float32) / 255, float(baseline), [0, img.shape[1]], "desenho", -ord(c))


def _accent(kind: str, width: int, stroke: float) -> np.ndarray:
    h = int(XH * 0.45)
    img = np.zeros((h, max(width, int(XH * 0.6))), np.uint8)
    w = img.shape[1]
    t = max(1, round(stroke))
    cx = w // 2
    if kind == "acute":
        cv2.line(img, (cx - XH // 8, h - 3), (cx + XH // 8, 3), 255, t, cv2.LINE_AA)
    elif kind == "grave":
        cv2.line(img, (cx - XH // 8, 3), (cx + XH // 8, h - 3), 255, t, cv2.LINE_AA)
    elif kind == "circ":
        cv2.polylines(img, [np.array([[cx - XH // 6, h - 3], [cx, 3], [cx + XH // 6, h - 3]])], False, 255, t, cv2.LINE_AA)
    elif kind == "tilde":
        xs = np.linspace(cx - XH // 5, cx + XH // 5, 20)
        ys = h / 2 - np.sin((xs - xs[0]) / (xs[-1] - xs[0]) * 2 * np.pi) * h * 0.2
        cv2.polylines(img, [np.stack([xs, ys], 1).astype(np.int32)], False, 255, t, cv2.LINE_AA)
    elif kind == "diaer":
        for dx in (-XH // 7, XH // 7):
            cv2.circle(img, (cx + dx, h // 2), t, 255, -1, cv2.LINE_AA)
    return img.astype(np.float32) / 255


def char_piece(pk: Picker, c: str, stroke: float, rep: Report) -> Piece:
    g = pk.glyph(c)
    if g is not None:
        return g
    nfd = unicodedata.normalize("NFD", c)
    if len(nfd) > 1 and all(m in ACCENTS for m in nfd[1:]):
        base = char_piece(pk, nfd[0], stroke, rep)
        m = base.mask
        for mark in nfd[1:]:
            kind = ACCENTS[mark]
            if kind == "cedilla":
                tail = np.zeros((int(XH * 0.4), m.shape[1]), np.float32)
                cx = m.shape[1] // 2
                pts = np.array([[cx, 0], [cx + XH // 10, int(XH * 0.18)], [cx - XH // 10, int(XH * 0.35)]])
                cv2.polylines(tail, [pts], False, 1.0, max(1, round(stroke)), cv2.LINE_AA)
                pad = max(0, int(base.baseline) - m.shape[0] + 0)
                m = np.vstack([m, np.zeros((pad, m.shape[1]), np.float32)])[: int(base.baseline)]
                m = np.vstack([m, tail])
            else:
                acc = _accent(kind, m.shape[1], stroke)
                if acc.shape[1] > m.shape[1]:
                    acc = acc[:, (acc.shape[1] - m.shape[1]) // 2 :][:, : m.shape[1]]
                # Acento acima do corpo da letra (base - altura-x), sem colar.
                top = int(base.baseline - XH * 1.05)
                if top < acc.shape[0]:
                    add = acc.shape[0] - top
                    m = np.vstack([np.zeros((add, m.shape[1]), np.float32), m])
                    base = Piece(base.text, m, base.baseline + add, base.cuts, base.source, base.sid)
                    top += add
                y0 = top - acc.shape[0]
                region = m[y0:top, : acc.shape[1]]
                m[y0:top, : acc.shape[1]] = np.maximum(region, acc[: region.shape[0], : region.shape[1]])
        return Piece(c, m, base.baseline, [0, m.shape[1]], base.source, base.sid)
    if c.swapcase() != c:
        g = pk.glyph(c.swapcase())
        if g is not None:
            return _resized(g, 1.3 if c.isupper() else 0.78)
    return _drawn(c, stroke)


# ---------- variação ----------


def vary(mask: np.ndarray, rng: np.random.Generator, shear_deg: float, amount: float = 1.0) -> np.ndarray:
    """Deformação pequena e nova a cada uso: tamanho, largura, inclinação, tremor."""
    h, w = mask.shape
    sx = 1 + rng.normal(0, 0.035 * amount)
    sy = 1 + rng.normal(0, 0.03 * amount)
    t = np.tan(np.radians(shear_deg))
    pad = int(abs(t) * h) + 4
    M = np.float32([[sx, -t, pad], [0, sy, 0]])
    out = cv2.warpAffine(mask, M, (int(w * sx) + 2 * pad, int(h * sy) + 2), flags=cv2.INTER_LINEAR)
    if amount > 0:
        # Tremor suave: campo de deslocamento liso, menos de um pixel.
        H, W = out.shape
        dx = ndimage.gaussian_filter(rng.normal(0, 1, (H, W)), 6) * 6 * amount
        dy = ndimage.gaussian_filter(rng.normal(0, 1, (H, W)), 6) * 6 * amount
        gy, gx = np.mgrid[0:H, 0:W].astype(np.float32)
        out = cv2.remap(out, gx + dx.astype(np.float32), gy + dy.astype(np.float32), cv2.INTER_LINEAR)
    return out


@dataclass
class WordImg:
    text: str
    mask: np.ndarray
    baseline: float


def compose_word(word: str, pk: Picker, prof: Profile, rng: np.random.Generator, rep: Report, shear: float) -> WordImg:
    st = prof.stats
    parts: list[Piece] = []
    i = 0
    while i < len(word):
        b = pk.block(word, i)
        if b is not None and (len(b.text) > 1 or b.text == word):
            parts.append(b)
            i += len(b.text)
        else:
            parts.append(char_piece(pk, word[i], st["stroke"], rep))
            i += 1
    above = max(p.baseline for p in parts)
    below = max(p.mask.shape[0] - p.baseline for p in parts)
    H = int(np.ceil(above + below)) + 2
    gaps = [0] + [int(round(max(rng.normal(st["letter_gap"], 0.03), -0.12) * XH)) for _ in parts[1:]]
    W = sum(p.mask.shape[1] for p in parts) + sum(gaps) + 4
    canvas = np.zeros((H, max(W, 4)), np.float32)
    x = 2
    for p, g in zip(parts, gaps):
        x += g
        x = max(x, 0)
        y = int(round(above - p.baseline))
        h, w = p.mask.shape
        w = min(w, canvas.shape[1] - x)
        if w > 0:
            region = canvas[y : y + h, x : x + w]
            canvas[y : y + h, x : x + w] = np.maximum(region, p.mask[: region.shape[0], :w])
        x += p.mask.shape[1]
    canvas = canvas[:, : max(x + 2, 4)]
    # Dentro da palavra quase nada varia; a inclinação (a da pessoa, com uma pequena
    # variação) vale para a palavra toda.
    out = vary(canvas, rng, shear, amount=0.6)
    return WordImg(word, out, above)


# ---------- traço único ----------


def unify_stroke(cover: np.ndarray, width: float, rng: np.random.Generator, xh: float = XH) -> np.ndarray:
    """Reduz à linha central e redesenha com uma só ponta, de espessura medida."""
    from skimage.morphology import skeletonize

    mask = cover > 0.35
    if not mask.any():
        return cover
    sk = skeletonize(mask)
    dt = ndimage.distance_transform_edt(~sk)
    H, W = cover.shape
    # Oscilação leve da espessura ao longo do traço.
    wob = ndimage.gaussian_filter(rng.normal(0, 1, (H // 8 + 1, W // 8 + 1)), 3)
    wob = cv2.resize((wob / (np.abs(wob).max() + 1e-6)).astype(np.float32), (W, H))
    # Teto da espessura para não fechar o miolo de letras pequenas.
    r = np.clip(width / 2 * (1 + 0.12 * wob), 0.7, xh * 0.11)
    ink = np.clip(r - dt + 0.5, 0, 1).astype(np.float32)
    ink = cv2.GaussianBlur(ink, (0, 0), 0.6)
    dens = 0.88 + 0.12 * cv2.resize(
        (ndimage.gaussian_filter(rng.normal(0, 1, (H // 16 + 1, W // 16 + 1)), 2) + 1).astype(np.float32) / 2, (W, H)
    )
    return np.clip(ink * dens, 0, 1)


# ---------- página ----------


def layout(text: str, prof: Profile, rng: np.random.Generator, rep: Report, page: str, dpi: int, xh_mm: float | None) -> list[np.ndarray]:
    st = prof.stats
    pw_mm, ph_mm = PAGES.get(page, PAGES["a4"])
    W, H = int(pw_mm / 25.4 * dpi), int(ph_mm / 25.4 * dpi)
    xh_px = (xh_mm or DEFAULT_XH_MM) / 25.4 * dpi
    f = xh_px / XH  # da escala de trabalho para a página
    pk = Picker(prof, rng)
    margin = st["margin"] * W
    # O fim da linha medido na foto depende do enquadramento; no mínimo vai até
    # perto da margem direita simétrica.
    right = max(st["line_end"], 1 - st["margin"] - 0.04) * W
    line_h = st["line_gap"] * xh_px
    pages: list[np.ndarray] = []
    page_img = np.zeros((H, W), np.float32)
    top = max(margin, 2.5 * xh_px)
    y = top + xh_px * 2
    drift = 0.0  # margem que deriva ao longo da página
    paragraphs = [p for p in unicodedata.normalize("NFC", text).split("\n")]
    for pi, para in enumerate(paragraphs):
        words = para.split()
        if not words:
            y += line_h * 0.6
            continue
        para_slant = st["slant"] + rng.normal(0, 1.0)
        first = True
        line_words: list[tuple[WordImg, float]] = []

        def flush(line_words, y, indent):
            nonlocal drift
            drift = 0.8 * drift + rng.normal(0, st["margin_sd"] * W * 0.5)
            x = margin + drift + indent + rng.normal(0, xh_px * 0.15)
            wave_phase, wave_amp = rng.uniform(0, 6.28), xh_px * 0.12
            tilt = rng.normal(0, 0.004)
            for k, (wimg, gap) in enumerate(line_words):
                m = cv2.resize(wimg.mask, (max(1, int(wimg.mask.shape[1] * f)), max(1, int(wimg.mask.shape[0] * f))), interpolation=cv2.INTER_LINEAR)
                by = y + wave_amp * np.sin(wave_phase + x / (W * 0.35)) + tilt * (x - margin)
                yy, xx = int(by - wimg.baseline * f), int(x)
                h, w = m.shape
                y0, x0 = max(yy, 0), max(xx, 0)
                y1, x1 = min(yy + h, H), min(xx + w, W)
                if y1 > y0 and x1 > x0:
                    region = page_img[y0:y1, x0:x1]
                    page_img[y0:y1, x0:x1] = np.maximum(region, m[y0 - yy : y1 - yy, x0 - xx : x1 - xx])
                x += w + gap

        x_used = 0.0
        for word in words:
            shear = para_slant + rng.normal(0, 0.8)
            wimg = compose_word(word, pk, prof, rng, rep, shear)
            ww = wimg.mask.shape[1] * f
            gap = max(rng.normal(st["word_gap"], st["word_gap_sd"] * 0.6), 0.35) * xh_px
            indent = st["indent"] * xh_px if first else 0.0
            if line_words and margin + indent + x_used + ww > right + rng.normal(0, xh_px * 0.6):
                flush(line_words, y, indent)
                first = False
                y += line_h * (1 + rng.normal(0, st["line_gap_sd"] * 0.3))
                line_words, x_used = [], 0.0
                if y > H - margin:
                    pages.append(page_img)
                    page_img = np.zeros((H, W), np.float32)
                    y = top + xh_px * 2
            line_words.append((wimg, gap))
            x_used += ww + gap
        if line_words:
            flush(line_words, y, st["indent"] * xh_px if first else 0.0)
            y += line_h
            if y > H - margin and pi < len(paragraphs) - 1:
                pages.append(page_img)
                page_img = np.zeros((H, W), np.float32)
                y = top + xh_px * 2
    pages.append(page_img)
    stroke_px = st["stroke"] * f
    return [unify_stroke(p, stroke_px, rng, xh_px) for p in pages]


# ---------- acabamento ----------


def _paper_from(photo: Image.Image | None, W: int, H: int, rng: np.random.Generator) -> np.ndarray:
    if photo is None:
        base = np.full((H, W, 3), 251, np.float32)
        base += ndimage.gaussian_filter(rng.normal(0, 1.2, (H, W)), 1)[..., None]
        return np.clip(base, 0, 255)
    p = np.asarray(photo.convert("RGB")).astype(np.float32)
    ph, pw = p.shape[:2]
    # Recorta no formato da página, sem deformar.
    target = W / H
    if pw / ph > target:
        nw = int(ph * target)
        p = p[:, (pw - nw) // 2 : (pw - nw) // 2 + nw]
    else:
        nh = int(pw / target)
        p = p[(ph - nh) // 2 : (ph - nh) // 2 + nh]
    return cv2.resize(p, (W, H), interpolation=cv2.INTER_AREA)


def finish(ink: np.ndarray, ink_rgb: tuple[int, int, int], mode: str, rng: np.random.Generator, paper: Image.Image | None = None) -> Image.Image:
    H, W = ink.shape
    base = _paper_from(paper, W, H, rng)
    col = np.array(ink_rgb, np.float32) / 255
    # A tinta escurece o papel (multiplica), acompanhando luz e sombra.
    out = base * (1 - ink[..., None] * (1 - col))
    if mode == "digitalizacao":
        g = out.mean(axis=2)
        g = 8 + g * (240 / 255)
        g += rng.normal(0, 2.0, g.shape)
        ang = rng.normal(0, 0.3)
        M = cv2.getRotationMatrix2D((W / 2, H / 2), ang, 1)
        g = cv2.warpAffine(g, M, (W, H), borderValue=float(np.median(g)))
        img = Image.fromarray(np.clip(g, 0, 255).astype(np.uint8)).convert("RGB")
        return _jpeg(img, 82)
    if mode == "foto":
        # Luz lateral suave, leve perspectiva e rotação, fundo aparecendo pouco.
        gy, gx = np.mgrid[0:H, 0:W].astype(np.float32)
        light = 0.92 + 0.08 * (1 - (gx / W * 0.6 + gy / H * 0.4))
        out = out * light[..., None]
        pad = int(0.05 * max(W, H))
        bgc = np.array([rng.uniform(60, 110)] * 3) * np.array([1.0, 0.95, 0.88])
        canvas = np.ones((H + 2 * pad, W + 2 * pad, 3), np.float32) * bgc
        canvas += rng.normal(0, 4, canvas.shape)
        shadow = np.zeros(canvas.shape[:2], np.float32)
        shadow[pad + 6 : pad + H + 10, pad + 8 : pad + W + 10] = 1
        shadow = cv2.GaussianBlur(shadow, (0, 0), 9)
        canvas *= (1 - 0.45 * shadow)[..., None]
        j = lambda: rng.uniform(-0.012, 0.012) * W  # noqa: E731
        src = np.float32([[0, 0], [W, 0], [W, H], [0, H]])
        dst = np.float32([[pad + j(), pad + j()], [pad + W + j(), pad + j()], [pad + W + j(), pad + H + j()], [pad + j(), pad + H + j()]])
        M = cv2.getPerspectiveTransform(src, dst)
        warped = cv2.warpPerspective(out, M, (canvas.shape[1], canvas.shape[0]))
        m = cv2.warpPerspective(np.ones((H, W), np.float32), M, (canvas.shape[1], canvas.shape[0]))
        canvas = canvas * (1 - m[..., None]) + warped * m[..., None]
        canvas = cv2.GaussianBlur(canvas, (0, 0), 0.5)
        canvas += rng.normal(0, 1.5, canvas.shape)
        img = Image.fromarray(np.clip(canvas, 0, 255).astype(np.uint8))
        return _jpeg(img, 88)
    return Image.fromarray(np.clip(out, 0, 255).astype(np.uint8))


def _jpeg(img: Image.Image, q: int) -> Image.Image:
    import io

    buf = io.BytesIO()
    img.save(buf, "JPEG", quality=q)
    buf.seek(0)
    return Image.open(buf).convert("RGB")


def comparison(prof: Profile, rng: np.random.Generator) -> Image.Image | None:
    """O mesmo trecho da amostra, original e gerado, na mesma escala (etapa de verificação)."""
    if prof.reference is None or not prof.reference_text:
        return None
    rep = Report()
    pk = Picker(prof, rng)
    lines = []
    for ln in prof.reference_text.splitlines():
        words = [compose_word(w, pk, prof, rng, rep, prof.stats["slant"] + rng.normal(0, 0.8)) for w in ln.split()]
        H = max(int(max(w.baseline for w in words) + max(w.mask.shape[0] - w.baseline for w in words)) + 4, 4)
        above = max(w.baseline for w in words)
        gap = int(prof.stats["word_gap"] * XH)
        Wd = sum(w.mask.shape[1] for w in words) + gap * len(words) + 4
        c = np.zeros((H, Wd), np.float32)
        x = 2
        for w in words:
            y = int(above - w.baseline)
            h, ww = w.mask.shape
            region = c[y : y + h, x : x + ww]
            c[y : y + h, x : x + ww] = np.maximum(region, w.mask[: region.shape[0], : region.shape[1]])
            x += ww + gap
        lines.append(c)
    Wm = max(c.shape[1] for c in lines)
    lg = prof.stats["line_gap"] * XH
    gen = np.vstack([np.pad(c, ((max(int(lg - c.shape[0]), 4), 0), (0, Wm - c.shape[1]))) for c in lines])
    gen = unify_stroke(gen, prof.stats["stroke"], rng)
    ref = prof.reference
    Wt = max(ref.shape[1], gen.shape[1]) + 40
    sep = np.zeros((30, Wt), np.float32)
    both = np.vstack(
        [np.pad(ref, ((10, 10), (20, Wt - 20 - ref.shape[1]))), sep, np.pad(gen, ((10, 10), (20, Wt - 20 - gen.shape[1])))]
    )
    img = finish(both, prof.ink_rgb, "limpo", rng)
    arr = np.asarray(img).copy()
    y = ref.shape[0] + 20 + 15
    arr[y : y + 1, 20 : Wt - 20] = 200
    return Image.fromarray(arr)
