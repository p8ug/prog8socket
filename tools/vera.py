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
  bm8   160x120 RGB -> 120 colours of its own (libimagequant through
        Pillow, else median cut with k-means) and 8 bit
        pixels: 240 bytes of palette, then 19200 pixels, indexes 16-135
        for even frames and 136-255 for odd ones (the player writes a
        frame's palette while the other is shown).
  bm4   320x240 RGB -> 15 colours of its own and 4 bit pixels (the left
        one in the high nibble): 32 bytes of palette, then 38400 bytes.
        Pixel value 0 is transparent in VERA's layers, whatever the palette
        offset: it shows the black behind.  So the colours are 1-15, and
        entry 0 (black) goes unused.
        The palette goes to entries 32-47 or 48-63 (palette offset 2 or 3,
        by the frame's parity), which the player chooses.
  bm4lo 160x120 RGB -> as bm4, 15 colours, 32 bytes of palette, then
        9600 bytes (80 a line; the player shows it 4x wide and high).
  bm4d  320x240 as bm4, but only the 8x8 blocks that changed: 32 bytes of
        palette, a count (2), then per block its offset in the bitmap (2:
        row * 1280 + column * 4) and its 32 bytes, a column of 8 bytes at
        a time (the player writes them with VERA's 160 byte step).  A
        block is sent when more than --x16-block pixels differ from what
        the player's buffer for the frame (two frames back) holds.  The
        picture holds still where the video does: a 4x4 ordered dither and
        a palette kept while it fits (a new one sends the whole frame).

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
SIZES = {"text": (320, 240), "bm8": (160, 120), "bm4": (320, 240), "bm4lo": (160, 120), "bm4d": (320, 240)}
# the bytes of each mode's frame after the control block
# (bm4d: the most, all blocks)
PAYLOAD = {"text": 2400, "bm8": 240 + 19200, "bm4": 32 + 38400, "bm4lo": 32 + 9600, "bm4d": 34 + 1200 * 34}
# the mode's name in streamd's OK line
NAMES = {"text": "VTEXT", "bm8": "VBM8", "bm4": "VBM4", "bm4lo": "VBM4L", "bm4d": "VBM4D"}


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


def quantizer(Image):
    """(name, quantize): quantize(img, colors, dither) gives img in colours of
    its own as a "P" image.  libimagequant keeps skin and blue where median
    cut turns them grey, and octree puts black blotches in faces; it is also
    the fastest.  Pillow's own if it has it (Homebrew's, most Linux ones),
    else the imagequant package's (pip install imagequant: PyPI's Pillow has
    none, and Windows has no other), else median cut."""
    try:
        Image.new("RGB", (4, 4)).quantize(2, method=Image.Quantize.LIBIMAGEQUANT)
        return "libimagequant", lambda img, n, dither: img.quantize(
            colors=n, dither=dither, method=Image.Quantize.LIBIMAGEQUANT)
    except (ValueError, OSError):
        pass
    try:
        import imagequant
        return "imagequant", lambda img, n, dither: imagequant.quantize_pil_image(
            img, dithering_level=0.0 if dither == Image.Dither.NONE else 1.0, max_colors=n)
    except ImportError:
        pass
    return "median cut", lambda img, n, dither: img.quantize(
        colors=n, dither=dither, method=Image.Quantize.MEDIANCUT, kmeans=4)


class BitmapConverter:
    """Colours of its own each frame and the pixels' indexes."""

    def __init__(self, depth, dither="auto", hold=0.1):
        from PIL import Image
        self.Image = Image
        self.depth = depth
        self.colors = 120 if depth == 8 else 15     # 4 bits: value 0 is transparent
        if dither == "auto":
            dither = "fs" if depth == 4 else "none"
        self.dither = Image.Dither.FLOYDSTEINBERG if dither == "fs" else Image.Dither.NONE
        self.background = 0
        self.quantizer, self.quantize = quantizer(Image)
        # Hysteresis: the last frame's colours are kept while they show this
        # frame within `hold` (0.1: 10%) of the error of its own new ones,
        # so an area near the line between two picks does not change colour
        # from frame to frame.  Without dithering only: Pillow's own dither
        # of a kept palette changes every frame (more flicker, not less).
        self.hold = hold if self.dither == Image.Dither.NONE else 0
        self.prev = None            # the last palette, as VERA shows it (n x 3)
        self.kept = 0               # frames that kept it
        self.frames = 0

    @staticmethod
    def _error(x, pal):
        """Mean squared error of pixels x (n x 3) in their nearest colours."""
        p = pal.astype(np.float32)
        d = (x * x).sum(1)[:, None] - 2.0 * x @ p.T + (p * p).sum(1)[None, :]
        return float(d.min(axis=1).mean())

    def _remap(self, img, pal):
        """The image in the given colours (Pillow's nearest, with the dither)."""
        n = len(pal)
        tiled = np.resize(pal, (256, 3))          # copies: an index past n is index % n
        pimg = self.Image.new("P", (1, 1))
        pimg.putpalette(tiled.astype(np.uint8).flatten().tolist())
        q = img.quantize(palette=pimg, dither=self.dither)
        return np.asarray(q, dtype=np.uint8) % n

    def convert(self, rgb, t=0):
        img = self.Image.fromarray(np.ascontiguousarray(rgb))
        q = self.quantize(img, self.colors, self.dither)
        pal = np.array(q.getpalette()[:3 * self.colors], dtype=np.uint8)
        pal = np.pad(pal, (0, 3 * self.colors - len(pal))).reshape(self.colors, 3)
        pal = (to12(pal) * 17).astype(np.uint8)    # as VERA shows it
        idx = np.asarray(q, dtype=np.uint8)
        self.frames += 1
        if self.prev is not None and self.hold > 0:
            x = rgb.reshape(-1, 3)[::3].astype(np.float32)
            if self._error(x, self.prev) <= self._error(x, pal) * (1 + self.hold):
                pal = self.prev
                idx = self._remap(img, pal)
                self.kept += 1
        self.prev = pal
        if self.depth == 8:
            pixels = idx + (16 if t % 2 == 0 else 136)
            return palette_bytes(pal), pixels.astype(np.uint8).tobytes()
        idx = idx + 1                                # 1-15: 0 is transparent
        pixels = (idx[:, 0::2] << 4) | idx[:, 1::2]
        return palette_bytes(np.vstack([np.zeros((1, 3), np.uint8), pal])), pixels.astype(np.uint8).tobytes()

    def render(self, palette, pixels):
        """An RGB preview of a frame (its palette rounded to 12 bits)."""
        p = np.frombuffer(palette, dtype=np.uint8)
        rgb = np.stack([p[1::2] & 15, p[0::2] >> 4, p[0::2] & 15], axis=1).astype(np.uint8) * 17
        d = np.frombuffer(pixels, dtype=np.uint8)
        if self.depth == 8:
            idx = (d.astype(np.int32) - 16) % 120
            return rgb[idx.reshape(120, 160)]
        idx = np.stack([d >> 4, d & 15], axis=1).reshape(-1, 320 if len(d) == 38400 else 160)
        rgb[0] = 0                                   # transparent: the black behind
        return rgb[idx]


BAYER4 = (np.array([[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]],
                   dtype=np.float32) + 0.5) / 16 - 0.5


class DeltaConverter:
    """320x240 in 15 colours, only the blocks that changed (bm4d)."""

    def __init__(self, hold=0.15, block=4, strength=40.0):
        from PIL import Image
        self.Image = Image
        self.hold = hold
        self.block = block                  # pixels that may differ before a block is sent
        self.strength = strength            # the ordered dither's spread (0-255)
        self.background = 0
        self.quantizer, self.quantize = quantizer(Image)
        self.dither = np.tile(BAYER4, (60, 80))[:, :, None] * strength
        self.prev = None                    # the palette (15 x 3, as VERA shows it)
        self.shown = [None, None]           # per buffer: its palette and pixels (240 x 320)
        self.frames = self.kept = self.blocks = 0

    def _nearest(self, x, pal):
        p = pal.astype(np.float32)
        d = (x * x).sum(-1)[..., None] - 2.0 * x @ p.T + (p * p).sum(1)
        return d.argmin(-1), d.min(-1)

    def convert(self, rgb, t=0):
        img = self.Image.fromarray(np.ascontiguousarray(rgb))
        q = self.quantize(img, 15, self.Image.Dither.NONE)
        pal = np.array(q.getpalette()[:45], dtype=np.uint8)
        pal = np.pad(pal, (0, 45 - len(pal))).reshape(15, 3)
        pal = (to12(pal) * 17).astype(np.uint8)
        x = rgb.astype(np.float32)
        self.frames += 1
        if self.prev is not None:
            sample = x.reshape(-1, 3)[::3]
            if self._nearest(sample, self.prev)[1].mean() <= self._nearest(sample, pal)[1].mean() * (1 + self.hold):
                pal = self.prev
                self.kept += 1
        self.prev = pal
        idx, _ = self._nearest(x + self.dither, pal)
        idx = (idx + 1).astype(np.uint8)            # 1-15: 0 is transparent
        which = t % 2
        old = self.shown[which]
        if old is None or not np.array_equal(old[0], pal):
            changed = np.ones((30, 40), dtype=bool)
        else:
            diff = (idx != old[1]).reshape(30, 8, 40, 8).sum(axis=(1, 3))
            changed = diff > self.block
        self.shown[which] = (pal, idx)
        if old is not None and not changed.all():
            # what the buffer keeps where no block is sent
            keep = np.repeat(np.repeat(~changed, 8, 0), 8, 1)
            self.shown[which] = (pal, np.where(keep, old[1], idx))
        packed = (idx[:, 0::2] << 4) | idx[:, 1::2]                     # 240 x 160 bytes
        # blocks: 8 rows x 4 bytes, sent a column of 8 at a time
        blocks = packed.reshape(30, 8, 40, 4).transpose(0, 2, 3, 1)     # row, col, byte column, line
        rows, cols = np.nonzero(changed)
        n = len(rows)
        self.blocks += n
        rec = np.empty((n, 34), dtype=np.uint8)
        off = rows * 1280 + cols * 4
        rec[:, 0] = off & 255
        rec[:, 1] = off >> 8
        rec[:, 2:] = blocks[rows, cols].reshape(n, 32)
        head = palette_bytes(np.vstack([np.zeros((1, 3), np.uint8), pal])) + n.to_bytes(2, "little")
        return head, rec.tobytes()

    def render(self, head, records):
        """The picture after this frame, on its buffer (as the player has it)."""
        p = np.frombuffer(head[:32], dtype=np.uint8)
        rgb = np.stack([p[1::2] & 15, p[0::2] >> 4, p[0::2] & 15], axis=1).astype(np.uint8) * 17
        rgb[0] = 0
        if not hasattr(self, "canvas"):
            self.canvas = [np.zeros((240, 160), np.uint8), np.zeros((240, 160), np.uint8)]
        c = self.canvas[0]
        r = np.frombuffer(records, dtype=np.uint8).reshape(-1, 34)
        for rec in r:
            off = int(rec[0]) | int(rec[1]) << 8
            row, col = divmod(off, 1280)
            c[row * 8:row * 8 + 8, col:col + 4] = rec[2:].reshape(4, 8).T
        idx = np.stack([c >> 4, c & 15], axis=2).reshape(240, 320)
        return rgb[idx]

    def summary(self):
        return (f", palette kept {self.kept}/{self.frames}, "
                f"blocks {self.blocks / max(self.frames, 1):.0f} a frame of 1200")


def converter(mode, chargen=None, space="yuv", dither="auto", hold=0.1, block=4):
    if mode == "text":
        return TextConverter(chargen, space)
    if mode == "bm4d":
        return DeltaConverter(block=block)
    return BitmapConverter(8 if mode == "bm8" else 4, dither, hold)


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
