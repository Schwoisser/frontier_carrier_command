#!/usr/bin/env python3
"""Turn raw generated space art into backdrop layers (assets/backgrounds/).

    backdrop_process.py far  IN OUT [--size 1024] [--max-lum 0.42] [--gain 1.0]
    backdrop_process.py mid  IN OUT [--size 1024] [--floor 0.03] [--gain 1.0]
    backdrop_process.py body IN OUT [--size 768] [--key green|black] [--floor 0.03]

far   opaque tile. Made seamless (blend with a half-shifted copy under a
      window that is 0 on the border), then its brightest parts are capped at
      --max-lum so ships and HUD keep their contrast on top.
mid   overlay tile painted on black. Made seamless, then brightness becomes
      alpha (colour is un-premultiplied), so black is fully transparent.
body  one object (planet, star, galaxy). --key green removes a #00FF00
      backdrop (opaque objects: planets); --key black turns brightness into
      alpha (glowing objects: stars, galaxies). Cropped to its content, padded
      square with a clear margin, resized.

See specs/backgrounds.md for the layer list and the prompts.
"""
import argparse
import numpy as np
from PIL import Image, ImageFilter


def load(path):
    return np.asarray(Image.open(path).convert("RGB"), dtype=np.float32) / 255.0


def resize(a, size):
    mode = "RGBA" if a.shape[2] == 4 else "RGB"
    im = Image.fromarray((np.clip(a, 0, 1) * 255.0 + 0.5).astype(np.uint8), mode)
    if im.size != (size, size):
        im = im.resize((size, size), Image.LANCZOS)
    return im


def seamless(a, band=0.22):
    """Blend `a` with itself rolled by half, hiding both seams."""
    h, w = a.shape[:2]
    rolled = np.roll(np.roll(a, h // 2, axis=0), w // 2, axis=1)

    def ramp(n):
        t = np.minimum(np.arange(n), n - 1 - np.arange(n)) / (n * band)
        t = np.clip(t, 0, 1)
        return t * t * (3 - 2 * t)

    win = np.minimum.outer(ramp(h), ramp(w))[..., None]
    return a * win + rolled * (1 - win)


def lum(a):
    return a[..., 0] * 0.299 + a[..., 1] * 0.587 + a[..., 2] * 0.114


def cmd_far(args):
    a = seamless(load(args.inp)) * args.gain
    # Soft cap: scale so the 99.5th percentile sits at max-lum, never brighten.
    p = float(np.percentile(lum(a), 99.5))
    if p > args.max_lum:
        a *= args.max_lum / p
    resize(a, args.size).save(args.out)
    print("far  %s  mean lum %.3f  p99.5 %.3f" % (args.out, lum(a).mean(), min(p, args.max_lum)))


def black_to_alpha(a, floor, gain):
    v = a.max(axis=2)
    alpha = np.clip((v - floor) / (1.0 - floor), 0, 1)
    rgb = np.where(v[..., None] > 1e-4, a / np.maximum(v[..., None], 1e-4), 0.0)
    return np.dstack([rgb, np.clip(alpha * gain, 0, 1)])


def cmd_mid(args):
    a = seamless(load(args.inp))
    out = black_to_alpha(a, args.floor, args.gain)
    resize(out, args.size).save(args.out)
    print("mid  %s  mean alpha %.3f" % (args.out, out[..., 3].mean()))


def cmd_body(args):
    a = load(args.inp)
    if args.key == "green":
        r, g, b = a[..., 0], a[..., 1], a[..., 2]
        spill = g - np.maximum(r, b)
        alpha = 1.0 - np.clip((spill - 0.10) / 0.30, 0, 1)
        # Pull the matte in a pixel and despill the rim.
        am = Image.fromarray((alpha * 255).astype(np.uint8)).filter(ImageFilter.MinFilter(3))
        am = am.filter(ImageFilter.GaussianBlur(0.8))
        alpha = np.asarray(am, dtype=np.float32) / 255.0
        g2 = np.minimum(g, np.maximum(r, b))
        out = np.dstack([r, g2, b, alpha])
    else:
        out = black_to_alpha(a, args.floor, 1.0)
        # Fade to nothing toward the image border so no square edge shows.
        h, w = out.shape[:2]
        yy, xx = np.mgrid[0:h, 0:w]
        d = np.hypot((xx - w / 2) / (w / 2), (yy - h / 2) / (h / 2))
        out[..., 3] *= np.clip((1.0 - d) / 0.25, 0, 1)
    ys, xs = np.where(out[..., 3] > 0.02)
    y0, y1, x0, x1 = ys.min(), ys.max() + 1, xs.min(), xs.max() + 1
    side = int(max(y1 - y0, x1 - x0) * 1.04) + 4
    canvas = np.zeros((side, side, 4), dtype=np.float32)
    oy, ox = (side - (y1 - y0)) // 2, (side - (x1 - x0)) // 2
    canvas[oy:oy + y1 - y0, ox:ox + x1 - x0] = out[y0:y1, x0:x1]
    resize(canvas, args.size).save(args.out)
    print("body %s  content %dx%d" % (args.out, x1 - x0, y1 - y0))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name, fn in (("far", cmd_far), ("mid", cmd_mid), ("body", cmd_body)):
        p = sub.add_parser(name)
        p.add_argument("inp")
        p.add_argument("out")
        p.add_argument("--size", type=int, default=768 if name == "body" else 1024)
        p.add_argument("--gain", type=float, default=1.0)
        p.add_argument("--floor", type=float, default=0.03)
        p.add_argument("--max-lum", type=float, default=0.42)
        p.add_argument("--key", choices=("green", "black"), default="black")
        p.set_defaults(fn=fn)
    args = ap.parse_args()
    args.fn(args)


if __name__ == "__main__":
    main()
