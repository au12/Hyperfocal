#!/usr/bin/env python3
"""The installer's backgrounds: Hyperfocal's icon in the bottom-left of the step list, with a
soft shadow behind it, transparent elsewhere so the pages stay readable. 2x resolution
(620 x 418 pt, Installer's content area), scaled proportionally by Installer.

    python3 mac-import/pkg/make_installer_art.py      (from the repo root; needs Pillow)
"""
from pathlib import Path

from PIL import Image, ImageFilter

ROOT = Path(__file__).resolve().parents[2]
OUT = Path(__file__).resolve().parent / "resources"
W, H = 1240, 836
SIZE, X, Y = 236, 52, 836 - 236 - 44   # where Tearoff's installer puts its icon

icon = Image.open(ROOT / "assets/icon-512.png").convert("RGBA").resize((SIZE, SIZE), Image.LANCZOS)

for name, shadow_alpha in (("background.png", 0.28), ("background-dark.png", 0.55)):
    img = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    # The shadow is the icon's own outline, blurred and dropped a little; the icon itself is untouched.
    a = icon.split()[3].point(lambda v: int(v * shadow_alpha))
    shadow = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 255))
    shadow.putalpha(a)
    pad = 40
    layer = Image.new("RGBA", (SIZE + 2 * pad, SIZE + 2 * pad), (0, 0, 0, 0))
    layer.alpha_composite(shadow, (pad, pad))
    layer = layer.filter(ImageFilter.GaussianBlur(12))
    img.alpha_composite(layer, (X - pad, Y - pad + 8))
    img.alpha_composite(icon, (X, Y))
    img.save(OUT / name)
    print("wrote", OUT / name)
