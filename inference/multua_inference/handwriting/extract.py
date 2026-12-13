"""Etapas 1 e 2: separar a tinta do papel, achar linhas e palavras, alinhar com a
transcrição, cortar as letras e medir o jeito de escrever.

Tudo é medido em unidades de altura-x (a altura de um "a" ou "o"), para que amostras
de fotos e tamanhos diferentes conversem entre si. O texto corrido é a referência.
"""

from __future__ import annotations

import unicodedata
from dataclasses import dataclass, field

import cv2
import numpy as np
from PIL import Image
from scipy import ndimage

# Altura-x de trabalho, em pixels. Todos os recortes são reescalados para ela.
XH = 40

ASC = set("bdfhklt" + "ABCDEFGHIJKLMNOPQRSTUVWXYZ" + "0123456789" + "!?/()[]{}%&#@$")
DESC = set("gjpqyç")


@dataclass
class Piece:
    """Um recorte de tinta real: uma letra ou um trecho de palavra."""

    text: str
    mask: np.ndarray  # float32 0..1, já na escala de trabalho
    baseline: float  # linha de base, em linhas do recorte
    cuts: list[int]  # fronteiras entre caracteres (len(text) + 1)
    source: str  # "corrido" ou "isolado"
    sid: int

    def slice(self, a: int, b: int) -> "Piece":
        if a == 0 and b == len(self.text):
            return self
        x0, x1 = self.cuts[a], self.cuts[b]
        return Piece(
            self.text[a:b],
            _own_ink(self.mask, x0, x1, len(self.text)),
            self.baseline,
            [c - x0 for c in self.cuts[a : b + 1]],
            self.source,
            self.sid * 1000 + a,
        )


def _own_ink(m: np.ndarray, x0: int, x1: int, n_chars: int) -> np.ndarray:
    """Recorte [x0, x1) sem os pedaços de letras vizinhas: um traço solto que está
    na maior parte fora do recorte é de outra letra e sai."""
    lab, n = ndimage.label(m > 0.3, structure=np.ones((3, 3)))
    out = m[:, x0:x1].copy()
    if n == 0:
        return out
    avg = m.shape[1] / max(n_chars, 1)
    for i, sl in enumerate(ndimage.find_objects(lab), start=1):
        c0, c1 = sl[1].start, sl[1].stop
        inside = max(0, min(c1, x1) - max(c0, x0))
        if inside == 0:
            continue
        wide = (c1 - c0) > 1.6 * avg  # traço ligado de várias letras (cursiva): fica o corte por coluna
        small = (sl[0].stop - sl[0].start) < m.shape[0] * 0.2 and (c1 - c0) < avg * 0.6
        if small:
            # Pingos e acentos ficam com a letra em cujo intervalo está o seu centro.
            drop = not (x0 <= (c0 + c1) / 2 < x1)
        else:
            drop = not wide and inside < 0.5 * (c1 - c0)
        if drop:
            region = lab[:, x0:x1] == i
            out[region] = 0
    keep = ndimage.binary_dilation(out > 0.3, iterations=2)
    return out * keep


def _trim_edges(m: np.ndarray) -> np.ndarray:
    """Tira do recorte as pontas de letras vizinhas que ficaram na borda do corte."""
    if m.size == 0:
        return m
    lab, n = ndimage.label(m > 0.3, structure=np.ones((3, 3)))
    if n <= 1:
        return m
    areas = ndimage.sum(np.ones_like(m), lab, range(1, n + 1))
    big = areas.max()
    out = m.copy()
    for i, sl in enumerate(ndimage.find_objects(lab), start=1):
        touches = sl[1].start == 0 or sl[1].stop == m.shape[1]
        if touches and areas[i - 1] < 0.3 * big:
            out[sl][lab[sl] == i] = 0
    # Restos de borda fraca (antialias) somem junto.
    keep = ndimage.binary_dilation(out > 0.3, iterations=2)
    return out * keep


@dataclass
class Sample:
    """Uma foto ou digitalização com o que está escrito nela, linha por linha."""

    image: Image.Image
    transcript: str
    kind: str = "corrido"  # "corrido" ou "isolado" (folha de caracteres repetidos)


@dataclass
class Profile:
    words: list[Piece] = field(default_factory=list)
    glyphs: dict[str, list[Piece]] = field(default_factory=dict)
    stats: dict = field(default_factory=dict)
    ink_rgb: tuple[int, int, int] = (30, 35, 60)
    warnings: list[str] = field(default_factory=list)
    # Primeiras linhas do texto corrido, para a comparação lado a lado.
    reference: np.ndarray | None = None
    reference_text: str = ""

    def count(self, ch: str) -> int:
        return len(self.glyphs.get(ch, []))


# ---------- tinta e papel ----------


def ink_map(img: Image.Image) -> tuple[np.ndarray, np.ndarray, tuple[int, int, int]]:
    """Corrige a iluminação local e devolve (cobertura de tinta 0..1, máscara, cor da tinta)."""
    rgb = np.asarray(img.convert("RGB"))
    gray = cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY).astype(np.float32)
    h, w = gray.shape
    k = max(15, (min(h, w) // 40) | 1)
    # Fundo estimado sem a tinta: fecha os traços escuros e suaviza.
    bg = cv2.morphologyEx(gray, cv2.MORPH_CLOSE, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (k, k)))
    bg = cv2.GaussianBlur(bg, (0, 0), k / 2)
    norm = np.clip(gray / np.maximum(bg, 1) * 255, 0, 255).astype(np.uint8)
    t, _ = cv2.threshold(norm, 0, 255, cv2.THRESH_BINARY + cv2.THRESH_OTSU)
    # O verso da folha aparece fraco: só conta como tinta o que é bem mais escuro que o papel.
    t = min(t, 200)
    mask = norm < t
    mask = ndimage.binary_opening(mask, np.ones((2, 2))) | (norm < t * 0.6)
    lab, n = ndimage.label(mask)
    if n:
        sizes = ndimage.sum(mask, lab, range(1, n + 1))
        keep = np.zeros(n + 1, bool)
        keep[1:] = sizes >= 4
        mask = keep[lab]
    cover = np.clip((t - norm.astype(np.float32)) / max(t * 0.5, 1), 0, 1) * mask
    core = mask & (norm < np.percentile(norm[mask], 30)) if mask.any() else mask
    ink = tuple(int(v) for v in (np.median(rgb[core], axis=0) if core.any() else (30, 35, 60)))
    return cover.astype(np.float32), mask, ink  # type: ignore[return-value]


# ---------- linhas, palavras, letras ----------


def _smooth(v: np.ndarray, sigma: float) -> np.ndarray:
    return ndimage.gaussian_filter1d(v.astype(np.float32), max(sigma, 1))


def _deepest_cuts(profile: np.ndarray, n: int, min_dist: int) -> list[int]:
    """As n posições de menor valor, distantes ao menos min_dist entre si."""
    order = np.argsort(profile, kind="stable")
    picked: list[int] = []
    for i in order:
        if all(abs(int(i) - p) >= min_dist for p in picked):
            picked.append(int(i))
            if len(picked) == n:
                break
    return sorted(picked)


def _components(mask: np.ndarray):
    lab, n = ndimage.label(mask, structure=np.ones((3, 3)))
    return lab, ndimage.find_objects(lab), n


def split_lines(mask: np.ndarray, n_lines: int) -> list[np.ndarray]:
    """Divide a página em n_lines faixas; cada componente vai para a linha do seu centro."""
    lab, objs, n = _components(mask)
    if n == 0:
        return []
    heights = np.array([s[0].stop - s[0].start for s in objs])
    big = heights[heights > np.percentile(heights, 30)] if len(heights) > 3 else heights
    h = float(np.median(big)) if len(big) else 10.0
    rows = np.nonzero(mask.any(axis=1))[0]
    top, bottom = int(rows[0]), int(rows[-1]) + 1
    prof = _smooth(mask[top:bottom].sum(axis=1), h / 2)
    # Corta nos vales mais fundos, longe das bordas (onde o perfil sempre é baixo).
    pad = int(h / 2)
    inner = prof[pad : max(pad + 1, len(prof) - pad)]
    cuts = [top] + [top + pad + c for c in _deepest_cuts(inner, n_lines - 1, int(h))] + [bottom]
    lines = [np.zeros_like(mask) for _ in range(n_lines)]
    for i, s in enumerate(objs, start=1):
        cy = (s[0].start + s[0].stop) / 2
        # Componentes pequenos (pingos, acentos) ficam com a linha logo abaixo.
        small = (s[0].stop - s[0].start) < h * 0.4
        y = s[0].stop + h * 0.3 if small else cy
        li = int(np.clip(np.searchsorted(cuts, y) - 1, 0, n_lines - 1))
        lines[li] |= lab == i
    return lines


def split_words(line: np.ndarray, n_words: int) -> list[tuple[int, int]]:
    """Intervalos de colunas de cada palavra: as n_words-1 maiores lacunas da linha."""
    cols = line.any(axis=0)
    xs = np.nonzero(cols)[0]
    if len(xs) == 0:
        return []
    runs: list[list[int]] = []
    for x in xs:
        if runs and x == runs[-1][1] + 1:
            runs[-1][1] = x
        else:
            runs.append([x, x])
    gaps = [(runs[i + 1][0] - runs[i][1], i) for i in range(len(runs) - 1)]
    big = sorted(i for _, i in sorted(gaps, reverse=True)[: max(0, n_words - 1)])
    out, start = [], runs[0][0]
    for i in big:
        out.append((start, runs[i][1] + 1))
        start = runs[i + 1][0]
    out.append((start, runs[-1][1] + 1))
    return out


def _width_prior(ch: str) -> float:
    if ch in "il.,;:'!|":
        return 0.45
    if ch in "jtfr1":
        return 0.65
    if ch in "mM":
        return 1.6
    if ch in "wW":
        return 1.4
    if ch.isupper():
        return 1.3
    return 1.0


def char_cuts(word_mask: np.ndarray, text: str) -> list[int]:
    """Fronteiras entre letras, escolhidas juntas por programação dinâmica: cada corte
    quer passar onde há pouca tinta (lacunas entre letras, ou o ponto mais fino de uma
    ligação na cursiva) e cada letra quer ter a largura esperada para ela."""
    w = word_mask.shape[1]
    n = len(text)
    if n <= 1 or w < n:
        return [0, w] if n <= 1 else [round(i * w / n) for i in range(n + 1)]
    col = word_mask.sum(axis=0).astype(np.float64)
    ink = col / (col.max() + 1e-9)
    # Lacuna de verdade (coluna vazia) vale bem mais que um vale raso.
    ink = np.where(col == 0, -0.3, ink)
    pri = np.array([_width_prior(c) for c in text])
    unit = w / pri.sum()
    lam = 0.8
    INF = 1e18
    cost = np.full((n + 1, w + 1), INF)
    back = np.zeros((n + 1, w + 1), int)
    cost[0, 0] = 0.0
    for k in range(1, n + 1):
        exp = pri[k - 1] * unit
        lo_w, hi_w = max(1, int(exp * 0.35)), int(exp * 2.4) + 1
        for x in range(1, w + 1):
            if k < n and x == w:
                continue
            p0 = max(0, x - hi_w)
            p1 = x - lo_w
            if p1 < p0:
                continue
            prev = cost[k - 1, p0 : p1 + 1]
            widths = x - np.arange(p0, p1 + 1)
            c = prev + lam * ((widths - exp) / exp) ** 2
            j = int(np.argmin(c))
            here = 0.0 if x == w else ink[x]
            cost[k, x] = c[j] + here
            back[k, x] = p0 + j
    if cost[n, w] >= INF:
        return [round(i * w / n) for i in range(n + 1)]
    cuts = [w]
    x = w
    for k in range(n, 0, -1):
        x = back[k, x]
        cuts.append(int(x))
    return cuts[::-1]


def body_metrics(mask: np.ndarray) -> tuple[float, float]:
    """(linha de base, altura-x) a partir do perfil de linhas do corpo das letras."""
    prof = _smooth(mask.sum(axis=1), 1)
    if prof.max() <= 0:
        return float(mask.shape[0]), 1.0
    rows = np.nonzero(prof >= prof.max() * 0.4)[0]
    peak = int(np.argmax(prof))
    # Faixa contígua em volta do pico.
    lo = hi = peak
    while lo - 1 in rows:
        lo -= 1
    while hi + 1 in rows:
        hi += 1
    return float(hi + 1), float(max(hi + 1 - lo, 1))


def slant_deg(mask: np.ndarray) -> float:
    """Inclinação: o cisalhamento que deixa as colunas de tinta mais concentradas."""
    h, w = mask.shape
    if h < 4 or w < 4:
        return 0.0
    best, best_a = -1.0, 0.0
    m = mask.astype(np.float32)
    for a in range(-30, 31, 2):
        t = np.tan(np.radians(a))
        M = np.float32([[1, t, -t * h], [0, 1, 0]])
        sh = cv2.warpAffine(m, M, (w + int(abs(t) * h) + 2, h))
        col = sh.sum(axis=0)
        score = float((col**2).sum())
        if score > best:
            best, best_a = score, a
    return float(best_a)


def deslant(m: np.ndarray, deg: float) -> np.ndarray:
    """Endireita a palavra: traços inclinados viram verticais (o inverso é refeito na composição)."""
    h, w = m.shape
    t = np.tan(np.radians(deg))
    if abs(t) < 1e-3:
        return m
    M = np.float32([[1, t, -t * h if t > 0 else 0], [0, 1, 0]])
    out = cv2.warpAffine(m.astype(np.float32), M, (w + int(abs(t) * h) + 2, h), flags=cv2.INTER_LINEAR)
    cols = np.nonzero(out.max(axis=0) > 0.05)[0]
    return out[:, cols[0] : cols[-1] + 1] if len(cols) else out


def stroke_width(mask: np.ndarray) -> float:
    if not mask.any():
        return 3.0
    from skimage.morphology import skeletonize

    dt = ndimage.distance_transform_edt(mask)
    sk = skeletonize(mask)
    v = dt[sk]
    return float(2 * np.median(v)) if len(v) else 3.0


# ---------- montagem do perfil ----------


def _lines_of(transcript: str) -> list[list[str]]:
    lines = [ln.split() for ln in unicodedata.normalize("NFC", transcript).splitlines()]
    return [ln for ln in lines if ln]


def build_profile(samples: list[Sample]) -> Profile:
    prof = Profile()
    sid = 0
    xhs, gaps_word, gaps_letter, line_gaps, slants, strokes, margins, ends, inks = ([] for _ in range(9))
    indents: list[float] = []
    for si, s in enumerate(samples):
        cover, mask, ink = ink_map(s.image)
        inks.append(ink)
        lines = _lines_of(s.transcript)
        if not lines:
            continue
        line_masks = split_lines(mask, len(lines))
        if len(line_masks) != len(lines):
            prof.warnings.append(f"amostra {si + 1}: não achei as {len(lines)} linhas da transcrição")
            continue
        page_w = mask.shape[1]
        # Primeiro passo: medir a altura-x desta amostra.
        raw_words = []
        for li, (lm, words) in enumerate(zip(line_masks, lines)):
            spans = split_words(lm, len(words))
            if len(spans) != len(words):
                prof.warnings.append(f"amostra {si + 1}, linha {li + 1}: esperava {len(words)} palavras, achei {len(spans)}")
                continue
            rows = np.nonzero(lm.any(axis=1))[0]
            y0, y1 = int(rows[0]), int(rows[-1]) + 1
            for wi, ((x0, x1), text) in enumerate(zip(spans, words)):
                wm = lm[y0:y1, x0:x1]
                wc = cover[y0:y1, x0:x1] * wm
                base, xh = body_metrics(wm)
                raw_words.append((li, wi, text, wm, wc, base + y0, xh, x0, x1))
        if not raw_words:
            continue
        # Palavras só com letras sem haste dão a altura-x mais confiável.
        plain = [r[6] for r in raw_words if not (set(r[2]) & (ASC | DESC))]
        xh = float(np.median(plain or [r[6] for r in raw_words]))
        scale = XH / max(xh, 1)
        # Inclinação da amostra: as letras são cortadas com a palavra endireitada,
        # senão uma letra inclinada invade a coluna da vizinha.
        sample_slant = float(np.median([slant_deg(r[3]) for r in raw_words]))
        if s.kind == "corrido":
            xhs.append(xh / page_w)
        line_base: dict[int, list[float]] = {}
        line_x: dict[int, tuple[int, int]] = {}
        for li, wi, text, wm, wc, base, _, x0, x1 in raw_words:
            line_base.setdefault(li, []).append(base)
            a, b = line_x.get(li, (x0, x1))
            line_x[li] = (min(a, x0), max(b, x1))
        for li, wi, text, wm, wc, base, _, x0, x1 in raw_words:
            y0 = int(np.nonzero(line_masks[li].any(axis=1))[0][0])
            # Base da palavra puxada para a base da linha (palavras curtas medem mal).
            b = 0.5 * (base - y0) + 0.5 * (float(np.median(line_base[li])) - y0)
            wm = deslant(wm, sample_slant) > 0.5
            wc = deslant(wc, sample_slant)
            h, w = wc.shape
            sm = cv2.resize(wc, (max(1, round(w * scale)), max(1, round(h * scale))), interpolation=cv2.INTER_AREA)
            sid += 1
            cuts = [round(c * scale) for c in char_cuts(wm, text)]
            cuts[-1] = sm.shape[1]
            piece = Piece(text, sm, b * scale, cuts, s.kind, sid)
            if s.kind == "corrido":
                prof.words.append(piece)
            for k in range(len(text)):
                g = piece.slice(k, k + 1)
                if g.mask.shape[1] > 0 and g.mask.max() > 0.2:
                    prof.glyphs.setdefault(text[k], []).append(g)
            if s.kind == "corrido":
                slants.append(sample_slant)
                strokes.append(stroke_width(wm) * scale)
                for k in range(1, len(text)):
                    c = cuts[k]
                    left = np.nonzero(sm[:, max(0, c - 6) : c].max(axis=0) > 0.3)[0]
                    right = np.nonzero(sm[:, c : c + 6].max(axis=0) > 0.3)[0]
                    if len(left) and len(right):
                        gaps_letter.append(((right[0] + c) - (left[-1] + c - 6)) / XH)
        if s.kind != "corrido":
            continue
        for li in sorted(line_x):
            words_in = sorted((r for r in raw_words if r[0] == li), key=lambda r: r[7])
            for a, b in zip(words_in, words_in[1:]):
                gaps_word.append((b[7] - a[8]) * scale / XH)
            margins.append(line_x[li][0] / page_w)
            ends.append(line_x[li][1] / page_w)
        bases = [float(np.median(line_base[li])) for li in sorted(line_base)]
        line_gaps += [(b - a) * scale / XH for a, b in zip(bases, bases[1:])]
        # Recuo de parágrafo: linhas que começam depois de uma linha em branco.
        paras = [i for i, ln in enumerate(s.transcript.splitlines()) if ln.strip()]
        firsts = {0} | {i for i, (a, b) in enumerate(zip(paras, paras[1:]), start=1) if b - a > 1}
        if len(line_x) > 2 and len(firsts) > 1:
            rest = [line_x[i][0] for i in line_x if i not in firsts]
            for f in firsts:
                if f in line_x and rest:
                    indents.append((line_x[f][0] - np.median(rest)) * scale / XH)
        if prof.reference is None:
            nref = min(3, len(line_masks))
            rows = np.nonzero(np.any(line_masks[:nref], axis=0).any(axis=1))[0]
            crop = cover[rows[0] : rows[-1] + 1]
            prof.reference = cv2.resize(crop, (round(crop.shape[1] * scale), round(crop.shape[0] * scale)), interpolation=cv2.INTER_AREA)
            prof.reference_text = "\n".join(" ".join(ln) for ln in lines[:nref])

    def med(v, d):
        return float(np.median(v)) if v else d

    def spread(v, d):
        return float(np.std(v)) if len(v) > 2 else d

    prof.stats = {
        "xh_page": med(xhs, 0.012),
        "word_gap": med(gaps_word, 0.9),
        "word_gap_sd": spread(gaps_word, 0.15),
        "letter_gap": float(np.clip(med(gaps_letter, 0.12), -0.15, 0.6)),
        "line_gap": med(line_gaps, 3.2),
        "line_gap_sd": spread(line_gaps, 0.12),
        "slant": med(slants, 0.0),
        "slant_sd": spread(slants, 2.0),
        "stroke": float(np.clip(med(strokes, 4.0), 1.5, XH * 0.22)),
        "margin": float(np.clip(med(margins, 0.1), 0.04, 0.25)),
        "margin_sd": spread(margins, 0.006),
        "line_end": float(np.clip(med(ends, 0.9), 0.6, 0.97)),
        "indent": float(np.clip(med(indents, 0.0), 0, 6)),
    }
    if inks:
        prof.ink_rgb = tuple(int(v) for v in np.median(np.array(inks), axis=0))  # type: ignore[assignment]
    return prof
