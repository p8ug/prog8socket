#!/usr/bin/env python3
"""
streamd - stream screen, color and SID data to a C64 (src/stream.p8).

Protocol (TCP, default port 6465):

  C64:    "STREAM TEXT 1\\n"       mode and protocol version
  server: "OK TEXT 1 <layout>\\n"  C (contiguous) or S (split): the C64's receive
                                  strategy; the bytes sent are the same
  then frames, each three fixed size parts with no headers in between, so
  the C64 can receive every part straight to where it belongs:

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
    B  screen, 1000 bytes of screen codes
    C  color, 1000 bytes (low nibble used)

  With layout C the C64 receives a whole frame at once, so the END block is
  padded to a full frame (2033 bytes); with S it is just the 33 bytes.
  COLOR_DIRECT only works with S.

  After END the C64 restores its display and sends
  "STATS <frames> <jiffies> <reads> <empty>\\n"; the server prints a summary
  and closes.

Patterns are generated on the fly (standard library only):
  plasma   moving plasma of shade characters with cycling colors, a frame
           counter on the top line and a vertical bar sweeping across, which
           shows tearing when VSYNC is off
"""

import argparse
import asyncio
import datetime
import math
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
        parts = hello.upper().split()
        if len(parts) < 3 or parts[0] != "STREAM" or parts[1] != "TEXT":
            writer.write(b"ERR expected STREAM TEXT 1\n")
            return
        layout = "S" if a.layout == "split" else "C"
        writer.write(f"OK TEXT 1 {layout}\n".encode())

        flags = 0
        if a.vsync:
            flags |= FLAG_VSYNC
        if a.sid:
            flags |= FLAG_SID
        if a.color_direct:
            flags |= FLAG_COLOR_DIRECT
        if a.color_direct and layout == "C":
            self.log("color_direct needs --layout split: ignored")
            flags &= ~FLAG_COLOR_DIRECT
        self.log(f"streaming {a.frames or 'endless'} frames, layout={a.layout} vsync={a.vsync} sid={a.sid} "
                 f"color_direct={a.color_direct} fps={a.fps or 'max'}")

        plasma = Plasma()
        silent = bytes(25)
        t0 = time.monotonic()
        t = 0
        gen_time = 0.0
        total = a.frames + a.warmup if a.frames else 0
        while total == 0 or t < total:
            g0 = time.monotonic()
            caption = f" C64 STREAM  FRAME {t:6d}"
            screen, color = plasma.frame(t, caption)
            sid = sid_regs(t) if a.sid else silent
            f = flags | (FLAG_WARMUP if t < a.warmup else 0)
            frame = control(t, f, 0, 0, sid) + screen + color
            gen_time += time.monotonic() - g0
            writer.write(frame)
            await writer.drain()
            t += 1
            if a.fps:
                ahead = t0 + t / a.fps - time.monotonic()
                if ahead > 0:
                    await asyncio.sleep(ahead)
        # silence the SID with the END block
        end = control(t, FLAG_END | (FLAG_SID if a.sid else 0), 14, 6, silent)
        if layout == "C":
            end += bytes(2 * CELLS)
        writer.write(end)
        await writer.drain()
        sent = time.monotonic() - t0
        self.log(f"sent {t} frames ({a.warmup} warm-up) in {sent:.2f}s (generating took {gen_time:.2f}s)")

        stats = await readline(reader, 30)
        self.log(f"<- {stats}")
        p = stats.split()
        if len(p) >= 5 and p[0].upper() == "STATS":
            frames, jiffies, reads, empty = (int(v) for v in p[1:5])
            secs = max(jiffies, 1) / 60
            nbytes = frames * (CTRL_SIZE + 2 * CELLS)
            print("=" * 60, flush=True)
            print(f"C64: {frames} frames in {secs:.2f}s = {frames / secs:.1f} fps, "
                  f"{nbytes / secs / 1000:.1f} KB/s, {reads / max(frames, 1):.1f} reads/frame, "
                  f"{empty} empty reads", flush=True)
            print("=" * 60, flush=True)
            self.ok = frames == a.frames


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
