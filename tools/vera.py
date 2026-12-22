#!/usr/bin/env python3
"""
vera - turn images into the Commander X16's VERA formats, for streamd.py
(--x16-mode) and the X16's player.

  text  320x240 RGB -> 40x30 cells of PETSCII (the X16's upper case and
        graphics set, the C64's shapes), each with its own foreground and
        background of the X16's first 16 colours: 2400 bytes, a screen
        code and a colour byte (background in the high nibble) a cell.
        For every cell and glyph the best two colours are found exactly:
        the error splits into the glyph's set pixels (foreground) and its
        clear ones (background), each a small product with the palette.
  bm8   160x120 RGB -> 120 colours of its own (PIL's median cut) and 8 bit
        pixels: 240 bytes of palette, then 19200 pixels, indexes 16-135
        for even frames and 136-255 for odd ones (the player writes a
        frame's palette while the other is shown).
  bm4   320x240 RGB -> 16 colours of its own and 4 bit pixels (the left
        one in the high nibble): 32 bytes of palette, then 38400 bytes.
        The palette goes to entries 32-47 or 48-63 (palette offset 2 or 3,
        by the frame's parity), which the player chooses.

VERA's palette entries are 12 bit, two bytes: green << 4 | blue, then red.

Needs numpy and Pillow.  As a tool:

    python3 tools/vera.py image.png out.png --mode bm8     # convert, write a preview
"""

import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import petscii  # noqa: E402

# the X16's default palette, entries 0-15 (12 bit, $RGB)
X16_COLORS = [0x000, 0xfff, 0x800, 0xafe, 0xc4c, 0x0c5, 0x00a, 0xee7,
              0xd85, 0x640, 0xf77, 0x333, 0x777, 0xaf6, 0x08f, 0xbbb]
X16_PALETTE = np.array([((c >> 8) * 17, ((c >> 4) & 15) * 17, (c & 15) * 17) for c in X16_COLORS],
                       dtype=np.float32)

# the frame each mode wants from ffmpeg (width, height)
SIZES = {"text": (320, 240), "bm8": (160, 120), "bm4": (320, 240)}
# the bytes of each mode's frame after the control block
PAYLOAD = {"text": 2400, "bm8": 240 + 19200, "bm4": 32 + 38400}
# the mode's name in streamd's OK line
NAMES = {"text": "VTEXT", "bm8": "VBM8", "bm4": "VBM4"}


def to12(rgb):
    """8 bit RGB (n x 3) to 4 bits a channel."""
    return (rgb.astype(np.int32) * 15 + 127) // 255


def palette_bytes(rgb):
    """VERA's palette bytes for n x 3 8 bit RGB."""
    c = to12(rgb)
    out = np.empty(len(c) * 2, dtype=np.uint8)
    out[0::2] = (c[:, 1] << 4) | c[:, 2]
    out[1::2] = c[:, 0]
    return out.tobytes()


class TextConverter:
    """PETSCII with a foreground and a background colour a cell."""

    def __init__(self, chargen=None, space="yuv"):
        g = petscii.load_glyphs(chargen)[:128]          # the reversed half is a colour swap
        _, first = np.unique(g, axis=0, return_index=True)
        self.codes = np.sort(first)
        self.G = g[self.codes]                          # n x 64
        self.on = self.G.sum(axis=1)                    # n
        self.M = petscii.SPACES[space].T
        self.pal = X16_PALETTE @ self.M                 # 16 x 3
        self.PP = (self.pal * self.pal).sum(axis=1)     # 16
        self.background = 0

    def convert(self, rgb, t=0):
        P = rgb.astype(np.float32).reshape(30, 8, 40, 8, 3).transpose(0, 2, 1, 3, 4).reshape(1200, 64, 3)
        P = P @ self.M
        # cells x glyphs x 3, as one matrix product (BLAS)
        S_on = (self.G @ P.transpose(1, 0, 2).reshape(64, -1)).reshape(-1, 1200, 3).transpose(1, 0, 2)
        S_off = P.sum(axis=1)[:, None, :] - S_on
        # error of colour f on a part: n |f|^2 - 2 S . f (plus a constant)
        cost_on = self.on[None, :, None] * self.PP[None, None, :] - 2.0 * (S_on @ self.pal.T)
        cost_off = (64 - self.on)[None, :, None] * self.PP[None, None, :] - 2.0 * (S_off @ self.pal.T)
        fg = cost_on.argmin(axis=2)
        bg = cost_off.argmin(axis=2)
        total = np.take_along_axis(cost_on, fg[:, :, None], 2)[:, :, 0] + \
            np.take_along_axis(cost_off, bg[:, :, None], 2)[:, :, 0]
        best = total.argmin(axis=1)
        cells = np.arange(1200)
        out = np.empty(2400, dtype=np.uint8)
        out[0::2] = self.codes[best]
        out[1::2] = (bg[cells, best] << 4) | fg[cells, best]
        return (out.tobytes(),)

    def render(self, data):
        """A 320x240 RGB preview of a frame's 2400 bytes."""
        d = np.frombuffer(data, dtype=np.uint8)
        glyphs = petscii.load_glyphs()[:128]
        img = np.zeros((240, 320, 3), dtype=np.uint8)
        for i in range(1200):
            code, attr = d[2 * i] & 127, d[2 * i + 1]
            m = glyphs[code].reshape(8, 8)[:, :, None] > 0
            cell = np.where(m, X16_PALETTE[attr & 15], X16_PALETTE[attr >> 4])
            r, c = divmod(i, 40)
            img[r * 8:r * 8 + 8, c * 8:c * 8 + 8] = cell
        return img


class BitmapConverter:
    """Colours of its own each frame and the pixels' indexes."""

    def __init__(self, depth, dither="auto"):
        from PIL import Image
        self.Image = Image
        self.depth = depth
        self.colors = 120 if depth == 8 else 16
        if dither == "auto":
            dither = "fs" if depth == 4 else "none"
        self.dither = Image.Dither.FLOYDSTEINBERG if dither == "fs" else Image.Dither.NONE
        self.background = 0

    def convert(self, rgb, t=0):
        img = self.Image.fromarray(np.ascontiguousarray(rgb))
        q = img.quantize(colors=self.colors, method=self.Image.Quantize.MEDIANCUT, dither=self.dither)
        pal = np.array(q.getpalette()[:3 * self.colors], dtype=np.uint8)
        pal = np.pad(pal, (0, 3 * self.colors - len(pal))).reshape(self.colors, 3)
        idx = np.asarray(q, dtype=np.uint8)
        if self.depth == 8:
            pixels = idx + (16 if t % 2 == 0 else 136)
        else:
            pixels = (idx[:, 0::2] << 4) | idx[:, 1::2]
        return palette_bytes(pal), pixels.astype(np.uint8).tobytes()

    def render(self, palette, pixels):
        """An RGB preview of a frame (its palette rounded to 12 bits)."""
        p = np.frombuffer(palette, dtype=np.uint8)
        rgb = np.stack([p[1::2] & 15, p[0::2] >> 4, p[0::2] & 15], axis=1).astype(np.uint8) * 17
        d = np.frombuffer(pixels, dtype=np.uint8)
        if self.depth == 8:
            idx = (d.astype(np.int32) - 16) % 120
            return rgb[idx.reshape(120, 160)]
        idx = np.stack([d >> 4, d & 15], axis=1).reshape(240, 320)
        return rgb[idx]


def converter(mode, chargen=None, space="yuv", dither="auto"):
    if mode == "text":
        return TextConverter(chargen, space)
    return BitmapConverter(8 if mode == "bm8" else 4, dither)


def main():
    import argparse
    import time
    from PIL import Image
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("image")
    ap.add_argument("preview", nargs="?", help="PNG of what the X16 shows")
    ap.add_argument("--mode", choices=list(SIZES), default="bm8")
    ap.add_argument("--dither", choices=["auto", "none", "fs"], default="auto")
    args = ap.parse_args()
    w, h = SIZES[args.mode]
    img = Image.open(args.image).convert("RGB")
    img.thumbnail((w, h), Image.Resampling.LANCZOS)
    canvas = Image.new("RGB", (w, h))
    canvas.paste(img, ((w - img.width) // 2, (h - img.height) // 2))
    rgb = np.asarray(canvas)
    conv = converter(args.mode, dither=args.dither)
    t0 = time.perf_counter()
    parts = conv.convert(rgb)
    print(f"{args.mode}: {sum(len(p) for p in parts)} bytes in {(time.perf_counter() - t0) * 1000:.1f} ms")
    if args.preview:
        out = conv.render(*parts)
        Image.fromarray(out).resize((640, 480), Image.Resampling.NEAREST).save(args.preview)


if __name__ == "__main__":
    main()
