"""Gera todos os ícones do app a partir da tinta viva (shaders/tinta.frag).

A arte sai do mesmo shader que pinta o app: este script pede um quadro parado
da mancha da marca ao teste test/tinta_test.dart (que carrega o shader e salva
PNG) e monta os ícones com ele.

- iOS: quadrado preto cheio (o sistema aplica a máscara arredondada).
- macOS: squircle preto com fio branco fino, margem e sombra no padrão do Big Sur.
- Android, web e favicon: mesmo desenho do iOS.

Uso, dentro de app/:  python3 tool/make_icons.py [--seed 14] [--time 4]
"""

import argparse
import json
import os
import subprocess
import tempfile

from PIL import Image, ImageChops, ImageDraw, ImageFilter

SEED = 14  # Tinta.brandSeed
TIME = 4.0  # o instante congelado no ícone

_cache = {}


def _art(seed, time, zoom):
    """Quadro 1024 da mancha, com fundo transparente. `zoom` é o do TintaLook:
    menor aproxima (1.0 enche o quadro, 1.4 deixa margem)."""
    key = (seed, time, zoom)
    if key not in _cache:
        with tempfile.TemporaryDirectory() as tmp:
            out = os.path.join(tmp, "arte.png")
            jobs = os.path.join(tmp, "jobs.json")
            with open(jobs, "w") as f:
                json.dump(
                    [
                        {
                            "out": out,
                            "w": 1024,
                            "h": 1024,
                            "time": time,
                            "seed": seed,
                            "style": "ambar",
                            "zoom": zoom,
                            "papel": 0,
                            "nanquim": 0.45,
                            "ornament": 0,
                        }
                    ],
                    f,
                )
            subprocess.run(
                ["flutter", "test", "test/tinta_test.dart", "--plain-name", "prévias"],
                env={**os.environ, "TINTA_JOBS": jobs},
                check=True,
                stdout=subprocess.DEVNULL,
            )
            _cache[key] = Image.open(out).convert("RGBA").copy()
    return _cache[key]


def blot_rgba(seed, time, size, zoom):
    return _art(seed, time, zoom).resize((size, size), Image.LANCZOS)


def blot_on_black(seed, time, size, zoom):
    """Mancha centralizada num quadrado preto."""
    bg = Image.new("RGBA", (size, size), (0, 0, 0, 255))
    bg.alpha_composite(blot_rgba(seed, time, size, zoom))
    return bg.convert("RGB")


def squircle_mask(size, box, radius_ratio=0.2237, ss=4):
    n = size * ss
    m = Image.new("L", (n, n), 0)
    x0, y0, x1, y1 = (v * ss for v in box)
    ImageDraw.Draw(m).rounded_rectangle(
        (x0, y0, x1, y1), radius=(x1 - x0) * radius_ratio, fill=255
    )
    return m.resize((size, size), Image.LANCZOS)


def mac_icon(seed, time, size=1024):
    # Grade do macOS: 824 x 824 dentro de 1024, centralizado.
    pad = int(size * 100 / 1024)
    box = (pad, pad, size - pad, size - pad)
    mask = squircle_mask(size, box)
    face = blot_on_black(seed, time, size, 1.38).convert("RGBA")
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
    p.add_argument("--time", type=float, default=TIME)
    a = p.parse_args()

    full = blot_on_black(a.seed, a.time, 1024, 1.0)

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
    mac = mac_icon(a.seed, a.time)
    macdir = "macos/Runner/Assets.xcassets/AppIcon.appiconset"
    for s in (16, 32, 64, 128, 256, 512, 1024):
        mac.resize((s, s), Image.LANCZOS).save(os.path.join(macdir, f"app_icon_{s}.png"))

    # Android
    for d, s in {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}.items():
        save_rgb(full, f"android/app/src/main/res/mipmap-{d}/ic_launcher.png", s)

    # Web
    save_rgb(full, "web/icons/Icon-192.png", 192)
    save_rgb(full, "web/icons/Icon-512.png", 512)
    maskable = blot_on_black(a.seed, a.time, 1024, 1.5)  # zona segura do maskable
    save_rgb(maskable, "web/icons/Icon-maskable-192.png", 192)
    save_rgb(maskable, "web/icons/Icon-maskable-512.png", 512)
    save_rgb(blot_on_black(a.seed, a.time, 256, 0.95), "web/favicon.png", 32)

    # Assets do app.
    os.makedirs("assets/brand", exist_ok=True)
    blot_rgba(a.seed, a.time, 512, 1.0).save("assets/brand/blot.png")
    mac.save("assets/brand/icon-mac.png")
    full.save("assets/brand/icon-ios.png")
    print("ícones gerados, semente", a.seed)


if __name__ == "__main__":
    main()
