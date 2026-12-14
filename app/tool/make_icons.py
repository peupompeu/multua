"""Gera todos os ícones do app a partir da mancha de Rorschach (tool/rorschach_icon.py).

- iOS: quadrado preto cheio (o sistema aplica a máscara arredondada).
- macOS: squircle preto com fio branco fino, margem e sombra no padrão do Big Sur.
- Android, web e favicon: mesmo desenho do iOS.

Uso, dentro de app/:  python3 tool/make_icons.py [--seed 22]
"""

import argparse
import json
import os

import numpy as np
from PIL import Image, ImageChops, ImageDraw, ImageFilter

from rorschach_icon import render

SEED = 22


def blot_on_black(seed, size, scale):
    """Mancha branca centralizada num quadrado preto, ocupando `scale` do lado."""
    big = render(seed, 1024, ss=2)
    # Recorta pela caixa da tinta, simétrico no eixo, para a mancha encher o ícone.
    x0, y0, x1, y1 = big.point(lambda v: 255 if v > 24 else 0).getbbox()
    half = max(512 - x0, x1 - 512)
    w, h = 2 * half, y1 - y0
    side = max(w, h)
    cx, cy = 512, (y0 + y1) // 2
    crop = big.crop((cx - side // 2, cy - side // 2, cx + side // 2, cy + side // 2))
    inner = int(size * scale)
    blot = crop.resize((inner, inner), Image.LANCZOS)
    canvas = Image.new("L", (size, size), 0)
    canvas.paste(blot, ((size - inner) // 2, (size - inner) // 2))
    return canvas


def squircle_mask(size, box, radius_ratio=0.2237, ss=4):
    n = size * ss
    m = Image.new("L", (n, n), 0)
    x0, y0, x1, y1 = (v * ss for v in box)
    ImageDraw.Draw(m).rounded_rectangle(
        (x0, y0, x1, y1), radius=(x1 - x0) * radius_ratio, fill=255
    )
    return m.resize((size, size), Image.LANCZOS)


def mac_icon(seed, size=1024):
    # Grade do macOS: 824 x 824 dentro de 1024, centralizado.
    pad = int(size * 100 / 1024)
    box = (pad, pad, size - pad, size - pad)
    mask = squircle_mask(size, box)
    face = blot_on_black(seed, size, 0.58).convert("RGBA")
    # Fio branco de 1 px (em 1024) acompanhando a borda, como os cards do app.
    edge = squircle_mask(size, (box[0] + 2, box[1] + 2, box[2] - 2, box[3] - 2))
    ring = ImageChops.subtract(mask, edge)
    ring = ring.point(lambda v: int(v * 0.28))
    white = Image.new("RGBA", (size, size), (255, 255, 255, 255))
    face = Image.composite(white, face, ring)
    shadow = mask.filter(ImageFilter.GaussianBlur(size * 0.018))
    out = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    shadow_layer = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    shadow_layer.putalpha(shadow.point(lambda v: int(v * 0.45)))
    out.alpha_composite(shadow_layer, (0, int(size * 0.01)))
    face.putalpha(mask)
    out.alpha_composite(face)
    return out


def save_rgb(img, path, size):
    img.resize((size, size), Image.LANCZOS).convert("RGB").save(path)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--seed", type=int, default=SEED)
    a = p.parse_args()

    full = blot_on_black(a.seed, 1024, 0.72)

    # iOS
    ios = "ios/Runner/Assets.xcassets/AppIcon.appiconset"
    with open(os.path.join(ios, "Contents.json")) as f:
        contents = json.load(f)
    for img in contents["images"]:
        name = img.get("filename")
        if not name:
            continue
        pts = float(img["size"].split("x")[0])
        mult = int(img["scale"].rstrip("x"))
        save_rgb(full, os.path.join(ios, name), round(pts * mult))

    # macOS
    mac = mac_icon(a.seed)
    macdir = "macos/Runner/Assets.xcassets/AppIcon.appiconset"
    for s in (16, 32, 64, 128, 256, 512, 1024):
        mac.resize((s, s), Image.LANCZOS).save(os.path.join(macdir, f"app_icon_{s}.png"))

    # Android
    for d, s in {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}.items():
        save_rgb(full, f"android/app/src/main/res/mipmap-{d}/ic_launcher.png", s)

    # Web
    save_rgb(full, "web/icons/Icon-192.png", 192)
    save_rgb(full, "web/icons/Icon-512.png", 512)
    maskable = blot_on_black(a.seed, 1024, 0.56)  # zona segura do maskable
    save_rgb(maskable, "web/icons/Icon-maskable-192.png", 192)
    save_rgb(maskable, "web/icons/Icon-maskable-512.png", 512)
    save_rgb(blot_on_black(a.seed, 256, 0.92), "web/favicon.png", 32)

    # Arte-mestre, usada também dentro do app (assets/brand).
    os.makedirs("assets/brand", exist_ok=True)
    blot = blot_on_black(a.seed, 1024, 0.96)
    rgba = Image.new("RGBA", blot.size, (255, 255, 255, 0))
    rgba.putalpha(blot)
    rgba.save("assets/brand/blot.png")
    mac.save("assets/brand/icon-mac.png")
    full.convert("RGB").save("assets/brand/icon-ios.png")
    print("ícones gerados, semente", a.seed)


if __name__ == "__main__":
    main()
