#!/usr/bin/env python3
"""
streamd - stream screen, color and SID data to a C64 (src/stream.p8).

Protocol (TCP, default port 6465):

  C64:    "STREAM 2\\n"                protocol version 2 (text, hires, multi)
  server: "OK <mode> 2 <layout>\\n"    mode TEXT, HIRES or MULTI (--mode); layout
                                       C (contiguous) or S (split): the C64's
                                       receive strategy, the bytes are the same
  (version 1, "STREAM TEXT 1" -> "OK TEXT 1 <layout>", is text only)

  then frames, each fixed size parts with no headers in between, so the C64
  can receive every part straight to where it belongs:

    TEXT   control 33, screen codes 1000, colors 1000           (2033 bytes)
    HIRES  control 33, screen 1000 (two colors per 8x8 cell:
           high nibble for set bits, low for clear), bitmap 8000 (9033 bytes)
    MULTI  control 33, screen 1000 (colors 01 / 10 per 4x8 cell),
           color RAM 1000 (color 11), bitmap 8000; background
           (color 00) in control byte 6                        (10033 bytes)

  The parts:

    A  control, 33 bytes
         0-1   "CS" (magic, checked by the C64)
         2-3   frame number, little endian
         4     flags: 1 END       last block, nothing follows
                      2 VSYNC     flip screens / copy colors in the vertical blank
                      4 SID       write bytes 8-32 to the SID ($d400-$d418)
                      8 COLOR_DIRECT  color part goes straight to $d800 (no copy)
                     16 LOWERCASE character set
                     32 WARMUP    not counted: the C64 starts its statistics
                                  at the first frame without it
         5     border color
         6     background color
         7     reserved (0)
         8-32  SID registers $d400-$d418
    screen, color: 1000 bytes each; bitmap: 8000 bytes in the C64's order
    (8 bytes per 8x8 cell, cells left to right, rows top to bottom)

  The C64 receives control, screen and colors in one go (layout C; the
  bitmap separately), so the END block is padded to that size: 2033 bytes
  for TEXT and MULTI, 1033 for HIRES; with layout S (TEXT only) it is just
  the 33 bytes.  COLOR_DIRECT only works with S.

  After END the C64 restores its display and sends
  "STATS <frames> <jiffies> <reads> <empty>\\n"; the server prints a summary
  and closes.

Sources:
  plasma   (default, standard library only) moving plasma of shade characters
           with cycling colors, a frame counter on the top line and a vertical
           bar sweeping across, which shows tearing when VSYNC is off
  video    --video FILE or --lavfi SPEC (an ffmpeg test source, e.g.
           "mandelbrot", "life=s=320x200:mold=10:r=30", "testsrc2"): ffmpeg
           decodes and scales to 320x200, tools/petscii.py picks for every
           8x8 cell the character and color that look most like it (needs
           ffmpeg and numpy).  --vfps sets the video frame rate; with
           --realtime (default) frames are dropped when the C64 falls behind,
           so the video keeps its speed.  HIRES and MULTI need a video
           source (default: --lavfi mandelbrot).

Examples:
  python3 tools/streamd.py --lavfi mandelbrot --vfps 30
  python3 tools/streamd.py --video movie.mp4 --loop --vfps 30
  python3 tools/streamd.py --mode multi --video movie.mp4 --vfps 15
"""

import argparse
import asyncio
import datetime
import math
import os
import socket
import subprocess
import sys
import time

FLAG_END = 1
FLAG_VSYNC = 2
FLAG_SID = 4
FLAG_COLOR_DIRECT = 8
FLAG_LOWERCASE = 16
FLAG_WARMUP = 32

CTRL_SIZE = 33
COLS, ROWS = 40, 25
CELLS = COLS * ROWS

# shade ramp, dark to bright, as screen codes: " .:-=+*#%@"
RAMP = bytes([0x20, 0x2E, 0x3A, 0x2D, 0x3D, 0x2B, 0x2A, 0x23, 0x25, 0x00])
# a pleasant 16 step color cycle (C64 palette numbers)
PALETTE = [0, 6, 11, 4, 14, 5, 3, 13, 1, 13, 3, 5, 14, 4, 11, 6]

SIN = [int(63.5 + 63.5 * math.sin(i * 2 * math.pi / 256)) for i in range(256)]


def ts() -> str:
    return datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3]


def screencodes(text: str) -> bytes:
    """ASCII text to screen codes (uppercase / graphics set)."""
    out = bytearray()
    for ch in text.upper():
        c = ord(ch)
        if 65 <= c <= 90:
            out.append(c - 64)
        elif 32 <= c <= 63:
            out.append(c)
        else:
            out.append(0x20)
    return bytes(out)


class Plasma:
    def __init__(self):
        # value range 0..381 -> shade index and color step
        self.char_lut = bytes(RAMP[min(v * len(RAMP) // 382, len(RAMP) - 1)] for v in range(382))
        self.step_lut = [v * 16 // 382 for v in range(382)]

    def frame(self, t: int, caption: str):
        xs = [SIN[(x * 7 + t * 2) & 255] for x in range(COLS)]
        ys = [SIN[(y * 11 - t * 3) & 255] for y in range(ROWS)]
        ds = [SIN[(k * 5 + t * 4) & 255] for k in range(COLS + ROWS)]
        values = []
        for y in range(ROWS):
            yv = ys[y]
            values.extend(xs[x] + yv + ds[x + y] for x in range(COLS))
        screen = bytearray(self.char_lut[v] for v in values)
        shift = t // 2
        color = bytearray(PALETTE[(self.step_lut[v] + shift) & 15] for v in values)
        # sweeping bar (reverse space, white): torn when frames flip mid screen
        bx = t % COLS
        for y in range(1, ROWS):
            screen[y * COLS + bx] = 0xA0
            color[y * COLS + bx] = 1
        # caption on the top line
        cap = screencodes(caption.ljust(COLS)[:COLS])
        screen[0:COLS] = cap
        color[0:COLS] = bytes([1]) * COLS
        return bytes(screen), bytes(color)


class PlasmaSource:
    background = 0

    def __init__(self, args):
        self.plasma = Plasma()

    async def next(self, t):
        return self.plasma.frame(t, f" C64 STREAM  FRAME {t:6d}")

    def close(self):
        pass

    def summary(self):
        return ""


class VideoSource:
    """Frames from ffmpeg, converted to screen codes and colors."""

    def __init__(self, args):
        sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
        import numpy
        import petscii
        self.np = numpy
        background = None if args.background == "auto" else int(args.background)
        colors = [int(c) for c in args.colors.split(",")] if args.colors else None
        self.mode = args.mode
        self.width = 320
        if args.mode == "hires":
            self.conv = petscii.HiresConverter(space=args.space, dither=args.dither)
        elif args.mode == "multi":
            self.conv = petscii.MultiConverter(space=args.space, dither=args.dither, background=background)
            self.width = 160
        else:
            self.conv = petscii.Converter(args.chargen, background, colors=colors,
                                          glyphs=petscii.GLYPH_SETS[args.glyphs],
                                          lowercase=args.charset == "lower", space=args.space)
        vf = (f"fps={args.vfps},scale=320:200:force_original_aspect_ratio=decrease:flags=area,"
              f"pad=320:200:(ow-iw)/2:(oh-ih)/2,eq=saturation={args.saturation}:contrast={args.contrast}"
              f":gamma={args.gamma}")
        if self.width != 320:
            vf += f",scale={self.width}:200:flags=area"     # multicolor pixels are two wide
        cmd = ["ffmpeg", "-loglevel", "error", "-nostdin"]
        if args.lavfi:
            cmd += ["-f", "lavfi", "-i", args.lavfi]
        else:
            if args.loop:
                cmd += ["-stream_loop", "-1"]
            cmd += ["-i", args.video]
        cmd += ["-vf", vf, "-an", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"]
        self.proc = subprocess.Popen(cmd, stdout=subprocess.PIPE)
        self.fps = args.vfps
        self.realtime = args.realtime
        self.frame_bytes = self.width * 200 * 3
        self.index = 0          # next video frame to read
        self.start = None
        self.dropped = 0
        self.convert_time = 0.0

    def read_raw(self):
        data = self.proc.stdout.read(self.frame_bytes)
        return data if len(data) == self.frame_bytes else None

    def convert(self, raw):
        t0 = time.perf_counter()
        rgb = self.np.frombuffer(raw, dtype=self.np.uint8).reshape(200, self.width, 3)
        out = self.conv.convert(rgb)
        self.convert_time += time.perf_counter() - t0
        return out

    async def next(self, t):
        now = time.monotonic()
        if self.start is None:
            self.start = now
        if self.realtime:
            # behind: skip the frames whose time has passed
            due = int((now - self.start) * self.fps)
            while self.index < due:
                if await asyncio.to_thread(self.read_raw) is None:
                    return None
                self.index += 1
                self.dropped += 1
            # ahead: wait for this frame's time
            wait = self.start + self.index / self.fps - time.monotonic()
            if wait > 0:
                await asyncio.sleep(wait)
        raw = await asyncio.to_thread(self.read_raw)
        if raw is None:
            return None
        self.index += 1
        return await asyncio.to_thread(self.convert, raw)

    @property
    def background(self):
        return self.conv.background

    def close(self):
        self.proc.kill()
        self.proc.wait()

    def summary(self):
        shown = self.index - self.dropped
        return (f", video frames {self.index} ({self.dropped} dropped), "
                f"convert {self.convert_time * 1000 / max(shown, 1):.1f} ms/frame")


def sid_regs(t: int) -> bytes:
    """A slow triangle wave sweep on voice 1."""
    freq = int(3000 + 2000 * math.sin(t / 25))
    regs = bytearray(25)
    regs[0] = freq & 255
    regs[1] = freq >> 8
    regs[4] = 0x11          # triangle, gate on
    regs[5] = 0x09          # attack 0, decay 9
    regs[6] = 0xF0          # sustain 15, release 0
    regs[24] = 0x0F         # volume 15
    return bytes(regs)


def control(t: int, flags: int, border=0, background=0, sid=bytes(25)) -> bytes:
    return bytes([0x43, 0x53, t & 255, (t >> 8) & 255, flags, border, background, 0]) + sid


async def readline(reader, timeout):
    line = await asyncio.wait_for(reader.readline(), timeout=timeout)
    return line.decode("latin-1").strip()


class Streamer:
    def __init__(self, args):
        self.args = args
        self.done = asyncio.Event()
        self.ok = False

    def log(self, msg):
        print(f"{ts()} {msg}", flush=True)

    async def handle(self, reader, writer):
        peer = writer.get_extra_info("peername")
        self.log(f"connect from {peer[0]}:{peer[1]}")
        try:
            await self.session(reader, writer)
        except (ConnectionError, asyncio.IncompleteReadError, asyncio.TimeoutError) as e:
            self.log(f"connection ended: {e!r}")
        finally:
            writer.close()
            self.done.set()

    async def session(self, reader, writer):
        a = self.args
        hello = await readline(reader, 10)
        self.log(f"<- {hello}")
        words = hello.upper().split()
        version = 2 if words[:2] == ["STREAM", "2"] else 1 if words[:3] == ["STREAM", "TEXT", "1"] else 0
        mode = a.mode
        if version == 0 or (version == 1 and mode != "text"):
            writer.write(f"ERR expected STREAM 2 (or STREAM TEXT 1 for --mode text)\n".encode())
            return
        layout = "S" if a.layout == "split" and mode == "text" else "C"
        writer.write(f"OK {mode.upper()} {version} {layout}\n".encode())
        # parts after the control block, and what the C64 takes in its first receive
        first = {"text": 2 * CELLS if layout == "C" else 0, "hires": CELLS, "multi": 2 * CELLS}[mode]
        frame_size = CTRL_SIZE + {"text": 2 * CELLS, "hires": CELLS + 8000, "multi": 2 * CELLS + 8000}[mode]

        flags = 0
        if a.vsync:
            flags |= FLAG_VSYNC
        if a.sid:
            flags |= FLAG_SID
        if a.color_direct:
            flags |= FLAG_COLOR_DIRECT
        if a.charset == "lower":
            flags |= FLAG_LOWERCASE
        if a.color_direct and layout == "C":
            self.log("color_direct needs --layout split: ignored")
            flags &= ~FLAG_COLOR_DIRECT
        self.log(f"streaming {a.frames or 'endless'} frames, mode={mode} layout={layout} vsync={a.vsync} sid={a.sid} "
                 f"color_direct={a.color_direct} fps={a.fps or 'max'}")

        if mode != "text" and not (a.video or a.lavfi):
            a.lavfi = "mandelbrot=size=640x400:rate=30"
        video = bool(a.video or a.lavfi)
        if video and a.realtime:
            # Keep little unsent data queued, so drain() waits when the C64
            # falls behind and the video source can drop frames; otherwise
            # the socket buffers hold dozens of frames and it plays slowly.
            sock = writer.get_extra_info("socket")
            lowat = getattr(socket, "TCP_NOTSENT_LOWAT", None)
            if lowat is not None:
                sock.setsockopt(socket.IPPROTO_TCP, lowat, 4096)
            else:
                sock.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 16384)
            writer.transport.set_write_buffer_limits(high=4096)
        source = VideoSource(a) if video else PlasmaSource(a)
        silent = bytes(25)
        t0 = time.monotonic()
        t = 0
        total = a.frames + a.warmup if a.frames else 0
        try:
            while total == 0 or t < total:
                parts = await source.next(t)
                if parts is None:
                    self.log("end of video")
                    break
                sid = sid_regs(t) if a.sid else silent
                f = flags | (FLAG_WARMUP if t < a.warmup else 0)
                bg = source.background
                border = 0 if mode == "hires" else bg
                frame = control(t, f, border, bg, sid) + b"".join(parts)
                writer.write(frame)
                await writer.drain()
                t += 1
                if a.fps:
                    ahead = t0 + t / a.fps - time.monotonic()
                    if ahead > 0:
                        await asyncio.sleep(ahead)
        finally:
            source.close()
        # silence the SID with the END block
        end = control(t, FLAG_END | (FLAG_SID if a.sid else 0), 14, 6, silent)
        end += bytes(first)
        writer.write(end)
        await writer.drain()
        sent = time.monotonic() - t0
        self.log(f"sent {t} frames ({a.warmup} warm-up) in {sent:.2f}s{source.summary()}")

        stats = await readline(reader, 30)
        self.log(f"<- {stats}")
        p = stats.split()
        if len(p) >= 5 and p[0].upper() == "STATS":
            frames, jiffies, reads, empty = (int(v) for v in p[1:5])
            secs = max(jiffies, 1) / 60
            nbytes = frames * frame_size
            print("=" * 60, flush=True)
            print(f"C64: {frames} frames in {secs:.2f}s = {frames / secs:.1f} fps, "
                  f"{nbytes / secs / 1000:.1f} KB/s, {reads / max(frames, 1):.1f} reads/frame, "
                  f"{empty} empty reads", flush=True)
            print("=" * 60, flush=True)
            self.ok = frames == max(t - a.warmup, 0)


async def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--host", default="0.0.0.0")
    ap.add_argument("--port", type=int, default=6465)
    ap.add_argument("--frames", type=int, default=0, help="frames per session, 0 = endless")
    ap.add_argument("--warmup", type=int, default=120,
                    help="extra frames first that the C64 does not count (a new connection starts slow)")
    ap.add_argument("--fps", type=float, default=0, help="pace frames, 0 = as fast as the C64 takes them")
    ap.add_argument("--vsync", type=int, default=1, help="1: flip and copy colors in the vertical blank")
    ap.add_argument("--sid", type=int, default=0, help="1: send a SID tone")
    ap.add_argument("--color-direct", type=int, default=0, help="1: colors straight to $d800 (split layout)")
    ap.add_argument("--layout", choices=["contiguous", "split"], default="contiguous",
                    help="C64 receive strategy: one 2033 byte receive per frame, or three parts")
    v = ap.add_argument_group("video source (needs ffmpeg and numpy)")
    v.add_argument("--video", help="video or image file for ffmpeg")
    v.add_argument("--lavfi", help="ffmpeg test source instead, e.g. mandelbrot")
    v.add_argument("--loop", action="store_true", help="repeat the video file")
    v.add_argument("--vfps", type=float, default=30, help="video frame rate")
    v.add_argument("--realtime", type=int, default=1, help="1: drop frames to keep the video's speed")
    ap.add_argument("--mode", choices=["text", "hires", "multi"], default="text",
                    help="text (PETSCII), hires (320x200 bitmap) or multi (160x200 multicolor bitmap)")
    v.add_argument("--dither", type=float, default=16, help="hires/multi: ordered dither strength (0 = off)")
    v.add_argument("--saturation", type=float, default=1.3)
    v.add_argument("--contrast", type=float, default=1.1)
    v.add_argument("--gamma", type=float, default=1.0, help="above 1 brightens dark scenes, e.g. 1.8")
    v.add_argument("--space", choices=["yuv", "yuv2", "rgb"], default="yuv",
                   help="color space for matching (yuv2: color counted double, keeps warm hues)")
    v.add_argument("--background", default="auto", help="background color 0-15, or auto (per frame)")
    v.add_argument("--colors", help="foreground colors to use, e.g. 1,11,12,15 (default all 16)")
    v.add_argument("--glyphs", choices=["all", "ascii", "blocks"], default="all",
                   help="characters to use: all, ascii (classic aalib), blocks")
    v.add_argument("--charset", choices=["upper", "lower"], default="upper")
    v.add_argument("--chargen", help="C64 character ROM file (default: VICE's)")
    ap.add_argument("--once", action="store_true", help="exit after one session (exit code 0 if complete)")
    ap.add_argument("--timeout", type=float, default=0, help="with --once: give up after this many seconds")
    args = ap.parse_args()

    st = Streamer(args)
    server = await asyncio.start_server(st.handle, args.host, args.port, reuse_address=True)
    print(f"{ts()} streamd listening on {args.host}:{args.port}", flush=True)
    async with server:
        if not args.once:
            await server.serve_forever()
        try:
            await asyncio.wait_for(st.done.wait(), timeout=args.timeout or None)
        except asyncio.TimeoutError:
            print(f"{ts()} timed out", flush=True)
            sys.exit(2)
        sys.exit(0 if st.ok else 1)


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        pass
