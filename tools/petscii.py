#!/usr/bin/env python3
"""
petscii - turn images into C64 text screens (screen codes + colors).

Every 8x8 cell of a 320x200 RGB image becomes the character and foreground
color that look most like it on the given background color: of all 256
glyphs of the character ROM (uppercase / graphics set, reversed ones
included) and all 16 colors, the pair with the smallest squared RGB error.

With fixed background b the error of glyph g in color f over the cell's
pixels p is

    sum ||p - b||^2  +  sum_{p in g} (||f||^2 - ||b||^2 - 2 p.(f - b))

so only  |g| * (||f||^2 - ||b||^2) - 2 (f - b) . S(g)  has to be compared,
where S(g) is the sum of the cell's pixels under the glyph's set bits: one
matrix product for all cells and glyphs, then a tiny one for the colors.

Needs numpy.  As a tool:

    python3 tools/petscii.py image.png out.png     # convert, write a preview
"""

import os
import sys

import numpy as np

# colodore palette (C64 color numbers 0-15)
PALETTE = np.array([
    (0x00, 0x00, 0x00), (0xFF, 0xFF, 0xFF), (0x81, 0x33, 0x38), (0x75, 0xCE, 0xC8),
    (0x8E, 0x3C, 0x97), (0x56, 0xAC, 0x4D), (0x2E, 0x2C, 0x9B), (0xED, 0xF1, 0x71),
    (0x8E, 0x50, 0x29), (0x55, 0x38, 0x00), (0xC4, 0x6C, 0x71), (0x4A, 0x4A, 0x4A),
    (0x7B, 0x7B, 0x7B), (0xA9, 0xFF, 0x9F), (0x70, 0x6D, 0xEB), (0xB2, 0xB2, 0xB2),
], dtype=np.float32)

CHARGEN_PATHS = [
    "/opt/homebrew/share/vice/C64/chargen-901225-01.bin",
    "/usr/local/share/vice/C64/chargen-901225-01.bin",
    "/usr/share/vice/C64/chargen-901225-01.bin",
    "/usr/lib/vice/C64/chargen-901225-01.bin",
]

# color spaces the error is measured in: a linear map applied to pixels and
# palette alike (the error formula stays the same)
SPACES = {
    "rgb": np.eye(3, dtype=np.float32),
    # BT.601 YUV: brightness and color difference
    "yuv": np.array([(0.299, 0.587, 0.114),
                     (-0.147, -0.289, 0.436),
                     (0.615, -0.515, -0.100)], dtype=np.float32),
}
# YUV with the color difference counted double: keeps hues (a dark green
# stays green, mixed with black by dithering) where plain YUV goes grey
SPACES["yuv2"] = SPACES["yuv"] * np.array([[1.0], [2.0], [2.0]], dtype=np.float32)

# glyph sets by screen code (uppercase / graphics character set)
GLYPH_SETS = {
    "all": None,
    # letters, digits and punctuation, as plain aalib uses
    "ascii": list(range(0, 64)),
    # block and line graphics, plain and reversed
    "blocks": [32, 64, 67, 93, 98, 99, 100, 101, 103, 104, 108, 111, 116, 117, 118, 119, 121, 123,
               124, 126, 127] + [c + 128 for c in (32, 98, 99, 100, 101, 103, 104, 108, 111, 116, 117,
                                                  118, 119, 121, 123, 124, 126, 127)],
}

COLS, ROWS = 40, 25
WIDTH, HEIGHT = COLS * 8, ROWS * 8


def find_chargen(path=None):
    for p in ([path] if path else []) + CHARGEN_PATHS:
        if p and os.path.exists(p):
            return p
    raise FileNotFoundError("no C64 character ROM (chargen); give its path with --chargen")


def load_glyphs(path=None, lowercase=False):
    """256 x 64 matrix of 0/1: the glyphs of one character set."""
    data = open(find_chargen(path), "rb").read()
    base = 2048 if lowercase else 0
    rom = np.frombuffer(data[base:base + 2048], dtype=np.uint8).reshape(256, 8)
    bits = np.unpackbits(rom, axis=1)                 # MSB first = leftmost pixel
    return bits.reshape(256, 64).astype(np.float32)


class Converter:
    def __init__(self, chargen=None, background=0, colors=None, glyphs=None, lowercase=False, space="yuv"):
        g = load_glyphs(chargen, lowercase)
        self.glyph_bits = g
        if glyphs is not None:
            self.codes = np.array(sorted(set(glyphs)), dtype=np.int64)
        else:
            # drop glyphs that duplicate an earlier one
            _, first = np.unique(g, axis=0, return_index=True)
            self.codes = np.sort(first)
        self.G = g[self.codes]                          # n x 64
        self.counts = self.G.sum(axis=1)                # n
        self.colors = np.array(colors if colors is not None else range(16), dtype=np.int64)
        self.M = SPACES[space].T                        # row vectors: x @ M
        self.pal = PALETTE @ self.M                     # palette in the error's space
        self.F = self.pal[self.colors]                  # k x 3
        self.FF = (self.F * self.F).sum(axis=1)         # k
        # background: a color number, or None to choose one per frame
        self.auto = background is None
        self.background = 0 if self.auto else background

    def _best(self, S, b):
        """Best glyph/color per cell on background b: (index, error without the
        per cell constant sum ||p - b||^2)."""
        bv = self.pal[b]
        cf = self.FF - (bv * bv).sum()                  # k
        # err[c, g, f] = |g| cf[f] - 2 S[c, g] . (F[f] - b)
        err = self.counts[None, :, None] * cf[None, None, :] - 2.0 * (self.SF - (S @ bv)[:, :, None])
        flat = err.reshape(err.shape[0], -1)
        best = flat.argmin(axis=1)
        return best, flat[np.arange(flat.shape[0]), best]

    def choose_background(self, P, S):
        """Background for this frame: the current one unless another of the
        frame's most common colors gives clearly less error (5%)."""
        means = P.mean(axis=1)                          # cells x 3
        d = ((means[:, None, :] - self.pal[None, :, :]) ** 2).sum(axis=2)
        common = np.bincount(d.argmin(axis=1), minlength=16).argsort()[::-1][:2]
        candidates = [self.background] + [int(c) for c in common if c != self.background]
        total = {}
        results = {}
        for b in candidates:
            best, err = self._best(S, b)
            const = ((P - self.pal[b]) ** 2).sum(axis=(1, 2))
            total[b] = float((err + const).sum())
            results[b] = best
        pick = min(total, key=total.get)
        if total[self.background] <= total[pick] * 1.05:
            pick = self.background
        self.background = pick
        return results[pick]

    def convert(self, rgb):
        """rgb: HEIGHT x WIDTH x 3 uint8 -> (screen codes, colors), 1000 bytes
        each.  With an automatic background, self.background is the one used."""
        img = rgb.astype(np.float32) @ self.M
        # cells x 64 pixels x 3
        P = img.reshape(ROWS, 8, COLS, 8, 3).transpose(0, 2, 1, 3, 4).reshape(ROWS * COLS, 64, 3)
        # S[c, g, :] = sum of pixels of cell c under glyph g
        S = np.einsum("gp,cpk->cgk", self.G, P, optimize=True)
        self.SF = S @ self.F.T                          # cells x glyphs x colors
        if self.auto:
            best = self.choose_background(P, S)
        else:
            best, _ = self._best(S, self.background)
        gi, fi = np.divmod(best, len(self.colors))
        screen = self.codes[gi].astype(np.uint8)
        color = self.colors[fi].astype(np.uint8)
        return screen.tobytes(), color.tobytes()

    def render(self, screen, color):
        """Preview: the screen as an RGB image, the way the C64 shows it."""
        sc = np.frombuffer(screen, dtype=np.uint8)
        co = np.frombuffer(color, dtype=np.uint8)
        bits = self.glyph_bits[sc].reshape(ROWS * COLS, 64, 1)
        fg = PALETTE[co & 15][:, None, :]
        bg = PALETTE[self.background][None, None, :]       # the last frame's
        cells = bits * fg + (1 - bits) * bg
        img = cells.reshape(ROWS, COLS, 8, 8, 3).transpose(0, 2, 1, 3, 4).reshape(HEIGHT, WIDTH, 3)
        return img.astype(np.uint8)


BAYER4 = (np.array([[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]],
                   dtype=np.float32) + 0.5) / 16 - 0.5


def dither(img, strength, wide=False):
    """Ordered (4x4 Bayer) dither: shifts pixels by up to +-strength/2 in a
    fixed pattern, so the nearest-color choices mix where colors blend."""
    if not strength:
        return img
    h, w = img.shape[:2]
    pattern = BAYER4
    tile = np.tile(pattern, (h // 4 + 1, w // 4 + 1))[:h, :w]
    return img + (tile * strength)[:, :, None]


class HiresConverter:
    """320x200 hires bitmap: every 8x8 cell two colors (screen RAM high and
    low nibble), each pixel the nearer one.  Of all 120 color pairs the one
    with the least error is used."""

    def __init__(self, space="yuv", dither=0.0):
        self.M = SPACES[space].T
        self.pal = PALETTE @ self.M
        pairs = [(f, b) for f in range(16) for b in range(f + 1, 16)]
        self.fi = np.array([p[0] for p in pairs])
        self.bi = np.array([p[1] for p in pairs])
        self.dither = dither
        self.background = 0

    def convert(self, rgb):
        """rgb: 200 x 320 x 3 -> (screen 1000 bytes, bitmap 8000 bytes)."""
        img = dither(rgb.astype(np.float32), self.dither) @ self.M
        P = img.reshape(ROWS, 8, COLS, 8, 3).transpose(0, 2, 1, 3, 4).reshape(ROWS * COLS, 64, 3)
        D = ((P[:, :, None, :] - self.pal[None, None, :, :]) ** 2).sum(axis=3)     # cells x 64 x 16
        err = np.minimum(D[:, :, self.fi], D[:, :, self.bi]).sum(axis=1)            # cells x 120
        best = err.argmin(axis=1)
        f = self.fi[best]
        b = self.bi[best]
        cells = np.arange(ROWS * COLS)
        bits = D[cells, :, f] < D[cells, :, b]                                       # cells x 64
        bitmap = np.packbits(bits.reshape(ROWS * COLS, 8, 8), axis=2)                # MSB = left
        screen = ((f << 4) | b).astype(np.uint8)
        return screen.tobytes(), bitmap.tobytes()

    def render(self, screen, bitmap):
        sc = np.frombuffer(screen, dtype=np.uint8)
        bits = np.unpackbits(np.frombuffer(bitmap, dtype=np.uint8)).reshape(ROWS * COLS, 64, 1)
        fg = PALETTE[sc >> 4][:, None, :]
        bg = PALETTE[sc & 15][:, None, :]
        cells = bits * fg + (1 - bits) * bg
        return cells.reshape(ROWS, COLS, 8, 8, 3).transpose(0, 2, 1, 3, 4).reshape(HEIGHT, WIDTH, 3).astype(np.uint8)


class MultiConverter:
    """160x200 multicolor bitmap: every 4x8 cell the background ($d021, one
    for the screen) and three colors of its own (screen RAM high and low
    nibble, color RAM), chosen greedily: each next color is the one that
    lowers the cell's error most.  Each pixel then takes the nearest of the
    four.  background None picks the most common color per frame (it changes
    only when another is clearly more common)."""

    def __init__(self, space="yuv", dither=0.0, background=None):
        self.M = SPACES[space].T
        self.pal = PALETTE @ self.M
        self.dither = dither
        self.auto = background is None
        self.background = 0 if self.auto else background

    def convert(self, rgb):
        """rgb: 200 x 160 x 3 -> (screen 1000, colors 1000, bitmap 8000 bytes)."""
        img = dither(rgb.astype(np.float32), self.dither) @ self.M
        P = img.reshape(ROWS, 8, COLS, 4, 3).transpose(0, 2, 1, 3, 4).reshape(ROWS * COLS, 32, 3)
        D = ((P[:, :, None, :] - self.pal[None, None, :, :]) ** 2).sum(axis=3)     # cells x 32 x 16
        if self.auto:
            counts = np.bincount(D.argmin(axis=2).ravel(), minlength=16)
            top = int(counts.argmax())
            if counts[top] > counts[self.background] * 1.2:
                self.background = top
        n = ROWS * COLS
        cells = np.arange(n)
        current = D[:, :, self.background]                                           # cells x 32
        chosen = []
        for _ in range(3):
            cand = np.minimum(current[:, :, None], D).sum(axis=1)                    # cells x 16
            c = cand.argmin(axis=1)
            chosen.append(c)
            current = np.minimum(current, D[cells, :, c])
        c1, c2, c3 = chosen
        options = np.stack([np.full(n, self.background), c1, c2, c3], axis=1)        # cells x 4
        Dopt = np.take_along_axis(D, options[:, None, :].repeat(32, axis=1), axis=2)  # cells x 32 x 4
        v = Dopt.argmin(axis=2).astype(np.uint8).reshape(n, 8, 4)                    # 2 bit pixels
        bitmap = (v[:, :, 0] << 6) | (v[:, :, 1] << 4) | (v[:, :, 2] << 2) | v[:, :, 3]
        screen = ((c1 << 4) | c2).astype(np.uint8)
        color = c3.astype(np.uint8)
        return screen.tobytes(), color.tobytes(), bitmap.astype(np.uint8).tobytes()

    def render(self, screen, color, bitmap):
        sc = np.frombuffer(screen, dtype=np.uint8)
        co = np.frombuffer(color, dtype=np.uint8) & 15
        b = np.frombuffer(bitmap, dtype=np.uint8).reshape(ROWS * COLS, 8)
        v = np.stack([(b >> 6) & 3, (b >> 4) & 3, (b >> 2) & 3, b & 3], axis=2).reshape(ROWS * COLS, 32)
        options = np.stack([np.full(len(sc), self.background), sc >> 4, sc & 15, co], axis=1)
        idx = np.take_along_axis(options, v.astype(np.int64), axis=1)                # cells x 32
        cells = PALETTE[idx]                                                         # cells x 32 x 3
        img = cells.reshape(ROWS, COLS, 8, 4, 3).transpose(0, 2, 1, 3, 4).reshape(HEIGHT, WIDTH // 2, 3)
        return np.repeat(img, 2, axis=1).astype(np.uint8)


def fit_image(path, saturation=1.0, contrast=1.0):
    """Load an image file scaled and padded to 320x200 (needs Pillow)."""
    from PIL import Image, ImageEnhance
    im = Image.open(path).convert("RGB")
    if saturation != 1.0:
        im = ImageEnhance.Color(im).enhance(saturation)
    if contrast != 1.0:
        im = ImageEnhance.Contrast(im).enhance(contrast)
    im.thumbnail((WIDTH, HEIGHT), Image.LANCZOS)
    canvas = Image.new("RGB", (WIDTH, HEIGHT))
    canvas.paste(im, ((WIDTH - im.width) // 2, (HEIGHT - im.height) // 2))
    return np.asarray(canvas)


def main():
    import argparse
    import time
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("image")
    ap.add_argument("preview", help="output PNG of the converted screen (shown 2x)")
    ap.add_argument("--background", default="0", help="color 0-15, or auto")
    ap.add_argument("--chargen")
    ap.add_argument("--space", choices=sorted(SPACES), default="yuv", help="color space of the error")
    ap.add_argument("--saturation", type=float, default=1.0)
    ap.add_argument("--contrast", type=float, default=1.0)
    args = ap.parse_args()
    from PIL import Image
    bg = None if args.background == "auto" else int(args.background)
    conv = Converter(args.chargen, bg, space=args.space)
    rgb = fit_image(args.image, args.saturation, args.contrast)
    t0 = time.perf_counter()
    screen, color = conv.convert(rgb)
    ms = (time.perf_counter() - t0) * 1000
    out = np.concatenate([rgb, conv.render(screen, color)], axis=1)
    Image.fromarray(out).resize((out.shape[1] * 2, out.shape[0] * 2), Image.NEAREST).save(args.preview)
    print(f"{len(conv.codes)} glyphs, background {conv.background}, convert {ms:.1f} ms, "
          f"preview (source | c64) in {args.preview}")


if __name__ == "__main__":
    sys.exit(main())
