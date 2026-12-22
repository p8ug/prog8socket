#!/usr/bin/env python3
"""
streamd - stream screen, color and SID data to a C64 (demo/stream.p8).

Protocol (TCP, default port 6465):

  C64:    "STREAM 3 <rate>\\n"         protocol version 3; rate: the C64's
                                       audio sample rate in Hz (0 = none)
  server: "OK <mode> 3 <layout>[A]\\n" mode TEXT, HIRES or MULTI (--mode); layout
                                       C (contiguous) or S (split): the C64's
                                       receive strategy, the bytes are the same;
                                       A: every frame starts with audio
  (version 2, "STREAM 2" -> "OK <mode> 2 <layout>", has no audio; version 1,
  "STREAM TEXT 1" -> "OK TEXT 1 <layout>", is text only)

  then frames, each fixed size parts with no headers in between, so the C64
  can receive every part straight to where it belongs:

    audio  (with A only) 2 byte count, little endian, then that many
           bytes of 4 bit samples for $d418 (SID volume, 0-15), two per
           byte, high nibble first, at the C64's rate; it plays them from
           an 11 KB ring buffer on a timer NMI (~8 kHz in turbo, ~4 kHz at
           1 MHz)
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

  Flow control (version 3): after each frame (not END) the C64 sends one
  byte, ".".  The server keeps at most --credits frames unanswered, so the
  frames do not wait in the Ultimate's large TCP buffer (seconds of them
  otherwise): the server's clock then tells where the C64 is.

  Frame rate (a video with --realtime, version 3): the server sends at the
  rate the C64 keeps up with, at most --vfps, evenly, so the frames it
  leaves out are spread out (every third at 20 of 30) and not taken in
  bursts while it waits for the C64.  Each second it looks at whether the
  C64 held it back: if so the rate goes just below what the C64 took,
  if not it goes up a little.  A slower or faster C64, or another mode,
  needs no other --vfps; --adapt 0 turns it off, --fps fixes a rate.

  The audio is sent by the clock, not per frame: each frame carries the
  samples due since the last one, kept --audio-lead ms ahead (the C64's
  buffer, so audio and video stay in step).  With audio the END block also
  starts with a count (0).  The SID flag is ignored with audio (it would
  write $d418).

  After END the C64 restores its display and sends
  "STATS <frames> <jiffies> <reads> <empty> [<underruns> <overruns>]\\n"
  (audio samples it had none for, and dropped for a full buffer); the
  server prints a summary and closes.  The C64 can also stop the stream
  (RUN/STOP): it sends the STATS line in place of its next ".", and the
  server prints the summary without sending END.

The Commander X16 (its player in P8TV) adds its machine to the request:
"STREAM 3 <rate> X16".  The server then answers "OK <mode> 3 C[A]" with a
mode of VERA's (--x16-mode, tools/vera.py has the formats): VTEXT (40x30
PETSCII, a foreground and background colour a cell, 2400 bytes), VBM8
(160x120, 120 colours a frame: 240 bytes of palette, 19200 pixels) or
VBM4 (320x240, 15 colours a frame: 32 bytes of palette, 38400 bytes) or
VBM4L (160x120, 15 colours: 32 bytes of palette, 9600 bytes) or VBM4D
(320x240, 15 colours, only the 8x8 blocks that changed: 32 bytes of
palette, a count, then per block an offset and 32 bytes).  The
frames are 4:3 (320x240), the audio 8 bit signed samples, one a byte, at
most 1 s ahead (the X16 buffers 16 KB), and the END block is the control
block alone (after the audio count).  The rest is as for the C64.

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
  python3 tools/streamd.py --mode hires --video movie.mp4 --audio video
  yt-dlp -o - VIDEO_ID | python3 tools/streamd.py --once --video - --audio video

--video - reads the video from stdin, e.g. what yt-dlp -o - writes: one
ffmpeg makes the frames and (with --audio video) the samples.  The clock
starts with the first frame, so the seconds yt-dlp takes to start are not
dropped.  Stdin can be played once: use it with --once.
"""

import argparse
import asyncio
import datetime
import math
import os
import queue
import socket
import subprocess
import sys
import threading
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


class StdinMedia:
    """--video -: one ffmpeg reads the media from stdin (e.g. yt-dlp -o -) and
    writes both the frames and the audio samples, each drained by a thread.

    Stdin can be read only once, so the video and the audio cannot each have
    an ffmpeg of their own as with a file.  The frames wait in a queue of
    `buffered` frames: when it is full ffmpeg waits, which also holds back the
    audio; it must be long enough for the audio to run --audio-lead ahead.
    The samples come over a loopback TCP connection, not a second pipe:
    Windows has no pass_fds, and its ffmpeg cannot write to pipe:<fd>."""

    def __init__(self, vf, frame_bytes, buffered, rate=0, af=None):
        self.frame_bytes = frame_bytes
        self.frames = queue.Queue(maxsize=buffered)
        self.audio = bytearray()
        self.lock = threading.Lock()
        self.audio_ended = not rate
        cmd = ["ffmpeg", "-loglevel", "error", "-i", "pipe:0",
               "-map", "0:v:0", "-vf", vf, "-pix_fmt", "rgb24", "-f", "rawvideo", "pipe:1"]
        if rate:
            listener = socket.create_server(("127.0.0.1", 0))
            port = listener.getsockname()[1]
            cmd += ["-map", "0:a:0", "-ac", "1", "-ar", str(rate), "-af", af, "-f", "u8",
                    f"tcp://127.0.0.1:{port}"]
        self.proc = subprocess.Popen(cmd, stdin=sys.stdin, stdout=subprocess.PIPE)
        threading.Thread(target=self.read_frames, daemon=True).start()
        if rate:
            threading.Thread(target=self.read_audio, args=(listener,), daemon=True).start()

    def read_frames(self):
        while True:
            data = self.proc.stdout.read(self.frame_bytes)
            if len(data) != self.frame_bytes:
                self.frames.put(None)
                return
            self.frames.put(data)

    def read_audio(self, listener):
        # ffmpeg connects once it has opened the input; no connection
        # (ffmpeg failed, or the video has no audio) is the end of the audio
        listener.settimeout(60)
        try:
            conn, _ = listener.accept()
            conn.settimeout(None)               # the queue of frames may hold ffmpeg up
        except OSError:
            conn = None
        listener.close()
        while True:
            try:
                data = conn.recv(16384) if conn else b""
            except OSError:
                data = b""
            with self.lock:
                if not data:
                    self.audio_ended = True
                    return
                self.audio += data

    def frame(self):
        """The next frame, waiting for it; None at the end."""
        data = self.frames.get()
        if data is None:
            self.frames.put(None)
        return data

    def samples(self, n, wait=0.0):
        """Up to n samples, as many as there are now (or within wait seconds,
        for all n); and whether no more will come."""
        until = time.monotonic() + wait
        while time.monotonic() < until:
            with self.lock:
                if len(self.audio) >= n or self.audio_ended:
                    break
            time.sleep(0.01)
        with self.lock:
            data = bytes(self.audio[:n])
            del self.audio[:n]
            return data, self.audio_ended and not self.audio

    def close(self):
        self.proc.kill()
        self.proc.wait()


def frame_size(args):
    """The frame ffmpeg makes: the screen (320x200 on the C64, 320x240 on the
    X16) and the size the converter takes."""
    if getattr(args, "x16", None):
        import vera
        return (320, 240), vera.SIZES[args.x16]
    return (320, 200), (160 if args.mode == "multi" else 320, 200)


def video_filter(args):
    """ffmpeg's filter for the frames, and the bytes of one frame (rgb24)."""
    (sw, sh), (width, height) = frame_size(args)
    vf = (f"fps={args.vfps},scale={sw}:{sh}:force_original_aspect_ratio=decrease:flags=area,"
          f"pad={sw}:{sh}:(ow-iw)/2:(oh-ih)/2,eq=saturation={args.saturation}:contrast={args.contrast}"
          f":gamma={args.gamma}")
    if (width, height) != (sw, sh):
        vf += f",scale={width}:{height}:flags=area"   # multicolor pixels are two wide, VBM8 is 160x120
    return vf, width * height * 3


def audio_filter(args, rate):
    # even out the loudness (4 bits leave no room for quiet passages),
    # cut what a 4 bit DAC at 8 kHz only turns into noise
    return f"highpass=f=80,lowpass=f={min(rate * 0.45, 4000):.0f},{args.audio_filter}"


class VideoSource:
    """Frames from ffmpeg, converted to screen codes and colors."""

    def __init__(self, args, media=None):
        sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
        import numpy
        import petscii
        self.np = numpy
        background = None if args.background == "auto" else int(args.background)
        colors = [int(c) for c in args.colors.split(",")] if args.colors else None
        self.mode = args.mode
        _, (self.width, self.height) = frame_size(args)
        self.with_t = False
        if getattr(args, "x16", None):
            import vera
            self.conv = vera.converter(args.x16, args.chargen, args.space, args.x16_dither,
                                       block=args.x16_block)
            self.with_t = True      # VBM8's palette half goes by the frame's parity
        elif args.mode == "hires":
            self.conv = petscii.HiresConverter(space=args.space, dither=args.dither)
        elif args.mode == "multi":
            self.conv = petscii.MultiConverter(space=args.space, dither=args.dither, background=background)
        else:
            self.conv = petscii.Converter(args.chargen, background, colors=colors,
                                          glyphs=petscii.GLYPH_SETS[args.glyphs],
                                          lowercase=args.charset == "lower", space=args.space)
        vf, self.frame_bytes = video_filter(args)
        self.media = media
        self.proc = None
        if media is None:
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
        self.index = 0          # next video frame to read
        self.start = None
        self.dropped = 0
        self.convert_time = 0.0

    def read_raw(self):
        if self.media:
            return self.media.frame()
        data = self.proc.stdout.read(self.frame_bytes)
        return data if len(data) == self.frame_bytes else None

    def convert(self, raw, t=0):
        t0 = time.perf_counter()
        rgb = self.np.frombuffer(raw, dtype=self.np.uint8).reshape(self.height, self.width, 3)
        out = self.conv.convert(rgb, t) if self.with_t else self.conv.convert(rgb)
        self.convert_time += time.perf_counter() - t0
        return out

    async def next(self, t):
        if self.start is None:
            # the clock starts with the first frame: from a pipe it can take
            # seconds to come
            raw = await asyncio.to_thread(self.read_raw)
            if raw is None:
                return None
            self.start = time.monotonic()
            self.index = 1
            return await asyncio.to_thread(self.convert, raw, t)
        now = time.monotonic()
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
        return await asyncio.to_thread(self.convert, raw, t)

    @property
    def background(self):
        return self.conv.background

    def close(self):
        if self.media:
            self.media.close()
        else:
            self.proc.kill()
            self.proc.wait()

    def summary(self):
        shown = self.index - self.dropped
        return (f", video frames {self.index} ({self.dropped} dropped), "
                f"convert {self.convert_time * 1000 / max(shown, 1):.1f} ms/frame"
                + (self.conv.summary() if hasattr(self.conv, "summary") else ""))


class AudioSource:
    """Audio from ffmpeg as $d418 values (4 bit), at the C64's sample rate."""

    def __init__(self, args, rate, media=None):
        self.rate = rate
        self.x16 = bool(getattr(args, "x16", None))     # 8 bit signed, one a byte
        self.media = media          # --video - with --audio video: from StdinMedia
        self.proc = None
        spec = args.video if args.audio == "video" else args.audio
        if not spec:
            raise SystemExit("--audio video needs --video")
        if spec == "-" and media is None:
            raise SystemExit("--audio - : use --video - --audio video")
        if media is None:
            cmd = ["ffmpeg", "-loglevel", "error", "-nostdin"]
            if spec.startswith("lavfi:"):
                cmd += ["-f", "lavfi", "-i", spec[6:]]
            else:
                if args.loop:
                    cmd += ["-stream_loop", "-1"]
                cmd += ["-i", spec]
            cmd += ["-vn", "-ac", "1", "-ar", str(rate), "-af", audio_filter(args, rate), "-f", "u8", "-"]
            self.proc = subprocess.Popen(cmd, stdout=subprocess.PIPE)
        self.lead = int(rate * (min(args.audio_lead, 1000) if self.x16 else args.audio_lead) / 1000)
        self.sent = 0
        self.start = None
        self.ended = False
        # u8 sample -> volume 0-15
        self.table = bytes(min(15, (v * 16) >> 8) for v in range(256))

    def chunk(self, start):
        """The samples due now: wall clock since start plus the lead."""
        if self.start is None:
            self.start = start
        due = int((time.monotonic() - self.start) * self.rate) + self.lead
        # the first chunk is the whole lead: the C64 takes its size as the level
        # to keep its buffer at (11 KB, two samples a byte)
        n = max(0, min(due - self.sent, 22000)) & ~1
        data = b""
        if n and not self.ended and self.media:
            # what has come so far (from a pipe, never wait for more), but
            # the first chunk, the C64's level, whole: up to 2 s for it
            data, self.ended = self.media.samples(n, wait=0 if self.sent else 2.0)
            data = data[:len(data) & ~1]
        elif n and not self.ended:
            data = self.proc.stdout.read(n)
            if len(data) < n:
                self.ended = True
                data = data[:len(data) & ~1]
        self.sent += len(data)
        if self.x16:
            # the first chunk is the lead here too (the X16's ring buffer is 16 KB)
            v = bytes(b ^ 0x80 for b in data)
            return len(v).to_bytes(2, "little") + v
        v = data.translate(self.table)
        packed = bytes(h << 4 | l for h, l in zip(v[0::2], v[1::2]))
        return len(packed).to_bytes(2, "little") + packed

    def close(self):
        if self.proc:
            self.proc.kill()
            self.proc.wait()


class Pacer:
    """The frame rate the C64 keeps up with: each second, down to just
    below what it took when it held the server back (waits for its
    answers), up a little when it did not."""

    WAITED = 0.010          # a wait for the C64's answers longer than this held us back

    def __init__(self, top):
        self.top = top
        self.rate = top
        self.lowest = top
        self.start = None
        self.frames = 0
        self.held = 0
        self.next = None

    async def pace(self):
        """Wait for the next frame's time at the current rate."""
        now = time.monotonic()
        if self.next is not None and self.next > now:
            await asyncio.sleep(self.next - now)
            now = self.next
        self.next = now + 1 / self.rate

    def sent(self, waited):
        """A frame went out after waiting this long for the C64's answers."""
        now = time.monotonic()
        if self.start is None:
            self.start = now
        self.frames += 1
        if waited > self.WAITED:
            self.held += 1
        span = now - self.start
        if span < 1.0:
            return
        took = self.frames / span
        if self.held >= 2:
            self.rate = max(1.0, min(self.rate, took) * 0.95)
        elif self.held == 0:
            self.rate = min(self.top, self.rate * 1.05 + 0.25)
        self.lowest = min(self.lowest, self.rate)
        self.start, self.frames, self.held = now, 0, 0

    def summary(self):
        return f", frame rate {self.rate:.1f} fps at the end (lowest {self.lowest:.1f}, most {self.top:g})"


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
        self.used_stdin = False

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
        a = argparse.Namespace(**vars(self.args))     # this session's: the client's machine
        self.answers = 0
        hello = await readline(reader, 10)
        self.log(f"<- {hello}")
        words = hello.upper().split()
        version = 0
        if words[:1] == ["STREAM"] and len(words) >= 2 and words[1] in ("2", "3"):
            version = int(words[1])
        elif words[:3] == ["STREAM", "TEXT", "1"]:
            version = 1
        a.x16 = a.x16_mode if version == 3 and "X16" in words[3:] else None
        machine = "X16" if a.x16 else "C64"
        mode = a.mode
        if version == 0 or (version == 1 and mode != "text"):
            writer.write(f"ERR expected STREAM 3 <rate> (or STREAM 2, STREAM TEXT 1)\n".encode())
            return
        rate = int(words[2]) if version == 3 and len(words) >= 3 and words[2].isdigit() else 0
        if a.audio and not rate:
            self.log("the C64 plays no audio (it did not send STREAM 3 <rate>): audio off")
        media = None
        if a.video == "-":
            # one ffmpeg for frames and samples (stdin can be read once only)
            if self.used_stdin:
                writer.write(b"ERR the video from stdin was played already\n")
                return
            self.used_stdin = True
            want_audio = a.audio == "video" and rate
            media = StdinMedia(*video_filter(a), buffered=int(a.vfps * (a.audio_lead / 1000 + 2)),
                               rate=rate if want_audio else 0,
                               af=audio_filter(a, rate) if want_audio else None)
        audio = AudioSource(a, rate, media if a.video == "-" else None) if a.audio and rate else None
        layout = "S" if a.layout == "split" and mode == "text" else "C"
        if a.x16:
            import vera
            mode = a.x16
            writer.write(f"OK {vera.NAMES[mode]} {version} C{'A' if audio else ''}\n".encode())
            first = 0                               # the X16 takes the control block alone
            frame_size = CTRL_SIZE + vera.PAYLOAD[mode]
        else:
            writer.write(f"OK {mode.upper()} {version} {layout}{'A' if audio else ''}\n".encode())
            # parts after the control block, and what the C64 takes in its first receive
            first = {"text": 2 * CELLS if layout == "C" else 0, "hires": CELLS, "multi": 2 * CELLS}[mode]
            frame_size = CTRL_SIZE + {"text": 2 * CELLS, "hires": CELLS + 8000, "multi": 2 * CELLS + 8000}[mode]

        flags = 0
        if a.vsync:
            flags |= FLAG_VSYNC
        if a.sid and audio:
            self.log("--sid writes $d418, which plays the audio: ignored")
        elif a.sid:
            flags |= FLAG_SID
        if a.color_direct:
            flags |= FLAG_COLOR_DIRECT
        if a.charset == "lower":
            flags |= FLAG_LOWERCASE
        if a.color_direct and layout == "C":
            self.log("color_direct needs --layout split: ignored")
            flags &= ~FLAG_COLOR_DIRECT
        self.log(f"streaming {a.frames or 'endless'} frames to the {machine}, mode={mode} layout={layout} vsync={a.vsync} sid={a.sid} "
                 f"color_direct={a.color_direct} fps={a.fps or 'max'} audio={f'{rate} Hz' if audio else 'off'}")

        if (mode != "text" or a.x16) and not (a.video or a.lavfi):
            a.lavfi = "mandelbrot=size=640x400:rate=30"
        video = bool(a.video or a.lavfi)
        if (video and a.realtime) or audio:
            # Keep little unsent data queued, so drain() waits when the C64
            # falls behind and the video source can drop frames; otherwise
            # the socket buffers hold dozens of frames and it plays slowly.
            # Audio needs it too: its samples are timed by the clock when a
            # frame is written, so frames must not wait in buffers.
            sock = writer.get_extra_info("socket")
            lowat = getattr(socket, "TCP_NOTSENT_LOWAT", None)
            if lowat is not None:
                sock.setsockopt(socket.IPPROTO_TCP, lowat, 4096)
            else:
                sock.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 16384)
            writer.transport.set_write_buffer_limits(high=4096)
        source = VideoSource(a, media) if video else PlasmaSource(a)
        silent = bytes(25)
        t0 = time.monotonic()
        t = 0
        last_write = None
        gaps = []
        waits = []              # (waiting for the C64's answers, getting the frame)
        total = a.frames + a.warmup if a.frames else 0
        stopped = None          # the C64's STATS line when it stopped the stream
        video_bytes = 0
        pacer = None
        # not for VBM4D: its frames differ in size (a few blocks, or all),
        # and a rate in frames would fall with the big ones and climb back
        # slowly; flow control alone keeps it at 15 fps where the pacer
        # held it at 9
        if video and a.realtime and a.adapt and not a.fps and version == 3 and a.credits and a.x16 != "bm4d":
            pacer = Pacer(a.vfps)
        try:
            while total == 0 or t < total:
                if pacer:
                    await pacer.pace()
                tn = time.monotonic()
                parts = await source.next(t)
                tn = time.monotonic() - tn
                if parts is None:
                    self.log("end of video")
                    break
                sid = sid_regs(t) if a.sid else silent
                f = flags | (FLAG_WARMUP if t < a.warmup else 0)
                bg = source.background
                border = 0 if mode == "hires" else bg
                tw = time.monotonic()
                if version == 3 and a.credits:
                    # wait until at most credits - 1 frames are unanswered
                    while t - self.answers >= a.credits:
                        got = await asyncio.wait_for(reader.read(256), timeout=30)
                        if not got:
                            raise ConnectionError("closed while streaming")
                        answers, _, rest = got.partition(b"S")
                        self.answers += answers.count(b".")
                        if rest or got.endswith(b"S"):
                            # "STATS ...": the C64 stopped the stream
                            line = b"S" + rest
                            while b"\n" not in line:
                                more = await asyncio.wait_for(reader.read(256), timeout=5)
                                if not more:
                                    break
                                line += more
                            stopped = line.split(b"\n")[0].decode("latin-1").strip()
                            break
                    if stopped is not None:
                        self.log(f"the {machine} stopped the stream")
                        break
                waited = time.monotonic() - tw
                if pacer:
                    pacer.sent(waited)
                if t >= a.warmup:
                    waits.append((waited, tn))
                frame = control(t, f, border, bg, sid) + b"".join(parts)
                if t >= a.warmup:
                    video_bytes += len(frame)       # frames differ in size (VBM4D)
                if audio:
                    frame = audio.chunk(getattr(source, "start", None) or t0) + frame
                writer.write(frame)
                await writer.drain()
                now = time.monotonic()
                if last_write is not None and t >= a.warmup:
                    gaps.append(now - last_write)
                last_write = now
                t += 1
                if a.fps:
                    ahead = t0 + t / a.fps - time.monotonic()
                    if ahead > 0:
                        await asyncio.sleep(ahead)
        finally:
            source.close()
            if audio:
                audio.close()
        if stopped is None:
            # silence the SID with the END block
            end = control(t, FLAG_END | (FLAG_SID if a.sid and not audio else 0), 14, 6, silent)
            end += bytes(first)
            if audio:
                end = bytes(2) + end
            writer.write(end)
            await writer.drain()
        sent = time.monotonic() - t0
        self.log(f"sent {t} frames ({a.warmup} warm-up) in {sent:.2f}s{source.summary()}"
                 + (pacer.summary() if pacer else "")
                 + (f", audio {audio.sent} samples ({audio.sent / rate:.2f}s)" if audio else ""))
        if gaps:
            gaps.sort()
            self.log(f"time between frames: median {gaps[len(gaps) // 2] * 1000:.0f} ms, "
                     f"99% {gaps[int(len(gaps) * 0.99)] * 1000:.0f} ms, max {gaps[-1] * 1000:.0f} ms; "
                     f"longest wait for the C64 {max(w for w, _ in waits) * 1000:.0f} ms, "
                     f"longest frame preparation {max(n for _, n in waits) * 1000:.0f} ms, "
                     f"at frame {a.warmup + max(range(len(waits)), key=lambda i: waits[i][0])}")

        if stopped is not None:
            stats = stopped
        else:
            stats = (await readline(reader, 30)).lstrip(".")  # answers not read yet
        self.log(f"<- {stats}")
        p = stats.split()
        if len(p) >= 5 and p[0].upper() == "STATS":
            frames, jiffies, reads, empty = (int(v) for v in p[1:5])
            secs = max(jiffies, 1) / 60
            # what was sent, when the frames differ in size (counted after the
            # warm-up; the frames the client counted may be a few less)
            nbytes = video_bytes if a.x16 == "bm4d" else frames * frame_size
            print("=" * 60, flush=True)
            print(f"{machine}: {frames} frames in {secs:.2f}s = {frames / secs:.1f} fps, "
                  f"{nbytes / secs / 1000:.1f} KB/s, {reads / max(frames, 1):.1f} reads/frame, "
                  f"{empty} empty reads", flush=True)
            if audio and len(p) >= 7:
                under, over = int(p[5]), int(p[6])
                print(f"{machine} audio: {under} samples underrun ({under / rate * 1000:.0f} ms), "
                      f"{over} dropped for a full buffer", flush=True)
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
    v.add_argument("--video", help="video or image file for ffmpeg; - reads it from stdin")
    v.add_argument("--lavfi", help="ffmpeg test source instead, e.g. mandelbrot")
    v.add_argument("--loop", action="store_true", help="repeat the video file")
    v.add_argument("--vfps", type=float, default=30, help="video frame rate")
    v.add_argument("--realtime", type=int, default=1, help="1: drop frames to keep the video's speed")
    v.add_argument("--adapt", type=int, default=1,
                   help="1: send at the frame rate the C64 keeps up with, at most --vfps (with --realtime)")
    ap.add_argument("--mode", choices=["text", "hires", "multi"], default="text",
                    help="text (PETSCII), hires (320x200 bitmap) or multi (160x200 multicolor bitmap)")
    v.add_argument("--x16-mode", choices=["text", "bm8", "bm4", "bm4lo", "bm4d"], default="bm8",
                   help="for an X16: text (40x30 PETSCII), bm8 (160x120, 120 colours), bm4 "
                        "(320x240, 15 colours), bm4lo (160x120, 15 colours) or bm4d (320x240, "
                        "15 colours, only the 8x8 blocks that changed)")
    v.add_argument("--x16-block", type=int, default=4,
                   help="bm4d: pixels of 64 that may differ before a block is sent")
    v.add_argument("--x16-dither", choices=["auto", "none", "fs"], default="auto",
                   help="X16 bitmaps: Floyd-Steinberg or none (auto: fs for bm4)")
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
    ap.add_argument("--credits", type=int, default=3,
                    help="frames sent ahead of the C64's answers (protocol 3), 0 = no flow control")
    au = ap.add_argument_group("audio (needs ffmpeg; the C64 plays 4 bit samples on $d418)")
    au.add_argument("--audio", help="audio file, 'video' (the --video file's sound) or lavfi:SPEC, "
                                    "e.g. lavfi:sine=f=440")
    au.add_argument("--audio-lead", type=float, default=2000,
                    help="ms of audio sent ahead of the video: covers network stalls (the C64 "
                         "buffers up to 1.25 times the lead, 2.8 s at 8 kHz)")
    au.add_argument("--audio-filter", default="dynaudnorm=f=150:g=15:p=0.95",
                    help="ffmpeg filter for loudness (default dynaudnorm)")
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
