"""Marcação de conteúdo sintético.

Todo arquivo gerado sai com um metadado dizendo que é sintético e de qual clone veio.
Não substitui uma assinatura C2PA completa (próximo passo), mas deixa a origem
legível por qualquer ferramenta comum.
"""

from __future__ import annotations

import io
import json
import struct

from PIL import Image, PngImagePlugin

TAG = "multua:synthetic"


def label(clone_id: str | None, voice_owner: str | None = None) -> str:
    """Rótulo do arquivo. Com a voz de outra pessoa, diz de quem é a voz e que
    serve só para demonstração dentro do app."""
    meta: dict = {"synthetic": True, "generator": "multua", "clone_id": clone_id}
    if voice_owner:
        meta["voice_owner"] = voice_owner
        meta["scope"] = "in_app_demo"
    return json.dumps(meta, ensure_ascii=False)


def mark_png(img: Image.Image, clone_id: str | None) -> bytes:
    info = PngImagePlugin.PngInfo()
    info.add_text(TAG, label(clone_id))
    buf = io.BytesIO()
    img.save(buf, format="PNG", pnginfo=info)
    return buf.getvalue()


def mark_wav(wav: bytes, clone_id: str | None, voice_owner: str | None = None) -> bytes:
    """Acrescenta um chunk LIST/INFO (ICMT) ao WAV e corrige o tamanho do RIFF."""
    if wav[:4] != b"RIFF" or wav[8:12] != b"WAVE":
        return wav
    text = label(clone_id, voice_owner).encode() + b"\x00"
    if len(text) % 2:
        text += b"\x00"
    icmt = b"ICMT" + struct.pack("<I", len(text)) + text
    lst = b"LIST" + struct.pack("<I", 4 + len(icmt)) + b"INFO" + icmt
    body = wav[12:] + lst
    return b"RIFF" + struct.pack("<I", 4 + len(body)) + b"WAVE" + body


def read_png_label(data: bytes) -> str | None:
    return Image.open(io.BytesIO(data)).text.get(TAG)  # type: ignore[attr-defined]
