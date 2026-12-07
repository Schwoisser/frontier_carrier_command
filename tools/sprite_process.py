#!/usr/bin/env python3
"""Turn a raw generated sprite into a game-ready PNG (specs/sprite-assets.md §2).

    python3 tools/sprite_process.py RAW.png OUT.png SIZE [--fill 0.88] [--glow] [--key magenta|green]

- Keys out a flat background, magenta #FF00FF (default) or green #00FF00
  (--key green; use it for violet, purple or pink subjects), or keeps the
  alpha channel the raw image already has.
- Removes key-colour spill from edge pixels.
- Crops to the opaque content, centres it on a square canvas so its longest
  side spans --fill of the canvas (default 0.88), and resizes to SIZE x SIZE
  (SIZE may also be WxH for non-square effects, e.g. 64x256).
- --glow: soft-edged effects (glows, plasma, explosions). Alpha is derived from
  how far a pixel is from magenta, so soft halos survive instead of being cut.

Prints the content bounding box in output pixels, for nozzle/hardpoint notes.
"""
import sys
import argparse
from PIL import Image


KEYS = {"magenta": (255, 0, 255), "green": (0, 255, 0)}


def _keyness(c, key: str) -> int:
    """How strongly a pixel shows the key colour (0 = none, ~255 = pure key)."""
    r, g, b = c[0], c[1], c[2]
    if key == "magenta":
        return min(r, b) - g
    return g - max(r, b)


def _despill(c, key: str):
    r, g, b = c[0], c[1], c[2]
    if key == "magenta":
        cap = g + 60
        return (min(r, cap), g, min(b, cap))
    return (r, min(g, max(r, b) + 10), b)


def key_out(img: Image.Image, key: str, glow: bool) -> Image.Image:
    img = img.convert("RGBA")
    px = img.load()
    w, h = img.size
    # Already transparent? Keep it.
    corners = [px[0, 0], px[w - 1, 0], px[0, h - 1], px[w - 1, h - 1]]
    if all(c[3] < 16 for c in corners):
        return img
    kc = KEYS[key]
    for y in range(h):
        for x in range(w):
            c = px[x, y]
            if glow:
                # Distance from the key colour -> alpha, then unmix the background.
                d = max(abs(kc[0] - c[0]), abs(kc[1] - c[1]), abs(kc[2] - c[2]))
                alpha = min(255, int(d * 1.6))
                if alpha <= 8:
                    px[x, y] = (0, 0, 0, 0)
                    continue
                k = alpha / 255.0
                fg = tuple(int(max(0, min(255, (c[i] - (1 - k) * kc[i]) / k))) for i in range(3))
                px[x, y] = (*fg, alpha)
                continue
            m = _keyness(c, key)
            if m > 150:
                px[x, y] = (0, 0, 0, 0)
            elif m > 40:
                # Edge pixel with key spill: fade it and remove the tint.
                px[x, y] = (*_despill(c, key), int(c[3] * (1.0 - (m - 40) / 110.0)))
    return img


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("raw")
    ap.add_argument("out")
    ap.add_argument("size")
    ap.add_argument("--fill", type=float, default=0.88)
    ap.add_argument("--glow", action="store_true")
    ap.add_argument("--key", choices=list(KEYS), default="magenta")
    a = ap.parse_args()
    if "x" in a.size:
        tw, th = (int(v) for v in a.size.split("x"))
    else:
        tw = th = int(a.size)

    img = key_out(Image.open(a.raw), a.key, a.glow)
    bbox = img.getchannel("A").point(lambda v: 255 if v > 12 else 0).getbbox()
    if bbox is None:
        sys.exit("no opaque content after keying")
    img = img.crop(bbox)
    cw, ch = img.size
    # Fit the content into fill * target, keeping aspect.
    scale = min(tw * a.fill / cw, th * a.fill / ch)
    nw, nh = max(1, round(cw * scale)), max(1, round(ch * scale))
    img = img.resize((nw, nh), Image.LANCZOS)
    canvas = Image.new("RGBA", (tw, th), (0, 0, 0, 0))
    ox, oy = (tw - nw) // 2, (th - nh) // 2
    canvas.alpha_composite(img, (ox, oy))
    canvas.save(a.out)
    print(f"{a.out}: {tw}x{th}, content box x={ox}..{ox + nw} y={oy}..{oy + nh}")


if __name__ == "__main__":
    main()
