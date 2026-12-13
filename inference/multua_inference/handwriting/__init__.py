"""Clone de escrita à mão: reproduz a letra da pessoa a partir de amostras fotografadas.

Não cria uma fonte: recorta ocorrências reais, prefere trechos inteiros que a pessoa
escreveu, varia cada uso e redesenha tudo com uma caneta só. Visão computacional
clássica, sem modelo treinado com dados de terceiros.
"""

from __future__ import annotations

import numpy as np
from PIL import Image

from .compose import PAGES, Report, comparison, finish, inventory, layout
from .extract import Profile, Sample, build_profile

FINISHES = ("limpo", "papel", "foto", "digitalizacao")

__all__ = ["FINISHES", "PAGES", "Profile", "Report", "Sample", "build_profile", "generate"]


def generate(
    samples: list[Sample],
    text: str,
    finish_mode: str = "limpo",
    page: str = "a4",
    dpi: int = 200,
    xh_mm: float | None = None,
    papers: list[Image.Image] | None = None,
    seed: int = 0,
) -> tuple[list[Image.Image], dict, Image.Image | None]:
    rng = np.random.default_rng(seed)
    prof = build_profile(samples)
    if not prof.glyphs:
        raise ValueError("não consegui ler a letra nas amostras; confira a foto e a transcrição")
    rep = inventory(prof, text)
    ink_pages = layout(text, prof, rng, rep, page, dpi, xh_mm)
    mode = "limpo" if finish_mode == "papel" and not papers else finish_mode
    out = []
    for i, ink in enumerate(ink_pages):
        paper = papers[i % len(papers)] if papers and finish_mode in ("papel", "foto", "digitalizacao") else None
        out.append(finish(ink, prof.ink_rgb, mode, rng, paper))
    report = rep.as_dict() | {"warnings": prof.warnings, "pages": len(out), "stats": prof.stats}
    return out, report, comparison(prof, rng)
