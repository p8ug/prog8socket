# Review: `src/libnet_uci.p8` vs. the UCI specs

Reviewed `src/libnet_uci.p8`, plus `src/socket.p8` and `src/main.p8` where
they use it, against:

- `uci_docs/command interface.docx` (Command Interface Register API v1.1)
- `uci_docs/uci_network_target.docx` (UCI Network Target v1.0)
- `uci_docs/ultimateii-dos-lib/src/lib/ultimate_lib.c`

Status: compiles for C64 (`prog8c -check -srcdirs src -target c64`; there
is no `check` target in the Makefile). Not tested on hardware.

## Likely bugs

### 1. `sendcommand` stops waiting before the reply is ready (`libnet_uci.p8:251`)

After the push, `while isbusy() {}` waits on CMD_BUSY (bit 0). The spec only
says that bit means "there is a pending command in the command memory." The
state that matters is the STATE field: the reply is ready when it leaves
`01` (Command Busy) for `10` (Data Last) or `11` (Data More). The C library
waits on exactly that: `while (state1==0 && state0==1)`.

If CMD_BUSY clears as soon as the Ultimate takes the command, but before it
has built the reply, then:

- `readdata()` and `readstatus()` find nothing and return 0.
- `accept()` writes DATA_ACC, which the spec says is ignored outside a data
  state.
- The reply arrives later. The state machine then sits in Data Last until
  the next `sendcommand`, which goes into its "not idle → abort" loop.

This would also explain why `main.p8` polls `socket.success()` for 180
jiffies after connecting. That poll does nothing useful: `success()` only
looks at the `uii_status` buffer and never reads the hardware again.

**Fix:** wait while `(status_reg & $30) == $10`.

### 2. `connect()` always returns 0 instead of the socket handle (`:288`)

The spec says OPEN_TCP and OPEN_UDP return the socket handle in the first
data byte. The C library does `return uii_data[0]`. `socket.create()` also
hardcodes 0. If the firmware hands out any other handle, which is likely
after a reconnect, every read, write and close goes to the wrong socket.

### 3. `readdata()` cap cuts off full reads (`:169`)

The loop stops at `MAX_SOCKET_READ` (892). But `socketread` allows a request
of 892 bytes, and that reply is 2 header bytes plus 892 data bytes, 894 in
total. The last 2 data bytes are left in the queue and thrown away by
`accept()`, while the header still says 892. The buffer holds
`DATA_QUEUE_SZ*2` bytes, so the cap should be `DATA_QUEUE_SZ` (or the buffer
size minus 1 for the terminator).

### 4. A retry after an error sends the wrong bytes (`:239-249`)

`i` is only zeroed when the sub is entered. Prog8 does re-zero locals on each
call, so the first attempt is fine. But if ERROR is set and the `while` loop
goes round again, it sends `buffer[count..2*count-1]`. Reset `i = 0` inside
the loop.

### 5. `socketread` can return a stale length (`:342`)

If the reply has fewer than 2 data bytes (an error status, or bug #1),
`uii_data[1]` still holds the previous call's value. Check `readdata()`'s
return value is at least 2 first.

Note that the `$FFFF` "no data yet" value is not in the v1.0 network spec.
It only shows up as a convention in the C library (`uii_tcp_nextchar` loops
on `-1`).

### 6. `socketwrite` overflows for lengths over 252 (`:356-362`)

- `for i in 0 to length` copies `length+1` bytes. That's harmless at 252 or
  less.
- For `length` 253–255, `i+3` wraps as a ubyte and overwrites
  `uii_cmdbuf[0..2]`, the target, command and socket bytes.
- `$03 + length` also wraps the count.

Only a comment enforces the 252 limit. It also always returns `length`, but
the spec returns the actual bytes sent as a 2-byte little-endian value in
`uii_data[0..1]`. As a result, `send_chunks`' `if sent == 0 break` can never
fire.

## Deviations from the spec / robustness

### 7. Recovery when the state isn't idle (`:218-226`)

The code spins writing ABORT and printing on every pass. If the state is
Data Last or Data More because an earlier reply was never accepted, the
right recovery is DATA_ACC. ABORT is for a command still being processed.
Something like: in a data state, drain and ACK; in Command Busy, ABORT and
wait for ABORT_P (bit 2) to clear.

### 8. `abort()` wait is far too short (`:97`)

`repeat 20` lasts tens of microseconds. The spec says the Ultimate software
polls the abort flag, so it may take milliseconds. It also tests
`status_reg == $00`, when it should test for ABORT_P clear and STATE idle.
Use a jiffy-based timeout.

### 9. A hard halt on the error bit (`:235`)

`repeat {}` locks the machine if ERROR is set while waiting for busy to
clear. It would be better to clear the error and return a failure.

### 10. `accept()` could hang

If DATA_ACC is written outside a data state, it isn't clear from the spec
that status bit 1 ever clears. Combined with bug #1, this could spin forever
while printing "wait for ack." There should be a timeout and no printing in
that loop.

### 11. Detection ignores the IRQ case (`:116`)

v1.1 says the ID register reads `$49` instead of `$C9` while an IRQ is
active. That's fine for now because the IRQ bit is never set, but
`(id_reg & $7F) == $49` is more future-proof.

### 12. Unchecked sizes

- Hostname length isn't checked: `4 + len + 1` must fit in the 256-byte
  `uii_cmdbuf`.
- `readstatus` uses a `ubyte i`, so a full 256-byte status queue would wrap
  it and overwrite `uii_status[0]` with the terminator. This is unlikely in
  practice.

### 13. Multi-block replies aren't handled

Neither library deals with the Data More state (`11`): after the ACK the
state returns to Command Busy and another block follows. This is fine as
long as each reply stays at 896 bytes or less, which holds for the current
commands.

## Where this code is more correct than the C library

Don't copy these from `ultimate_lib.c`:

- **It checks the wrong bit for ERROR.** It tests `(*statusreg & 4)`, which
  is ABORT_P. ERROR is bit 3 (`$08`). `STAT_ERROR = 8` here is correct.
- **It does read-modify-write on the control register.**
  `*controlreg |= 0x01` reads `$DF1C`, which returns the *status* register,
  and writes it back with the bit ORed in. For example, if DATA_AV (bit 7)
  is set, this writes the DMA bit (bit 7 of the control register). The plain
  stores here (`control_reg = CMD_PUSH_CMD`) are correct.

## v1.0 vs v1.1 notes

- **Queue sizes:** v1.1 says the command queue is 896 bytes, not 256 as in
  `uci_docs/network.txt`. With a `uword` count and a larger `uii_cmdbuf`,
  writes could go up to 893 bytes per command instead of 252, which would
  also simplify `send_chunks`.
- **Interface index:** `NET_CMD_GET_IPADDR` ($05) takes an interface index
  byte, and the C library's `uii_getipaddress` loops over every interface.
  This matters if it gets added.
- **Debug output:** the debug `txt.print` calls in `accept`, `sendcommand`
  and `isbusydebug` will skew timing and the read benchmark in `main.p8`.
  Put them behind a debug flag.

## Suggested order

Fix #1 first. It probably explains the odd behaviour, and #7 and #10 are
partly side effects of it.

## Resolved

All findings above were addressed over several review passes. Status:
compiles for C64 (`prog8c -check`, no errors or warnings). Not yet tested on
hardware.

| # | Finding | Resolution |
|---|---------|------------|
| 1 | Post-push wait used CMD_BUSY | `isbusy()` now checks STATE == `01` (Command Busy) |
| 2 | `connect()` returned 0 | Returns `uii_data[0]`, or `NET_ERROR` on empty reply / non-`00` status |
| 3 | `readdata()` capped at 892 | Capped at `DATA_QUEUE_SZ` |
| 4 | Retry resent wrong bytes | `i = 0` reset inside the retry loop |
| 5 | Stale `socketread` length | Returns `NET_ERROR` if fewer than 2 data bytes; ACK and target restore always run |
| 6 | `socketwrite` overflow / wrong return | Zero-length guard, 252-byte cap, returns `mkword(uii_data[1], uii_data[0])` or 0 on failure |
| 7 | Not-idle recovery | Drains + ACKs data states, aborts otherwise, max 10 tries |
| 8 | `abort()` too short | Waits up to ~20 jiffies for ABORT_P clear and idle (`isclear()`) |
| 9 | Hard halt on error | Removed; `sendcommand` returns `bool` and callers return `NET_ERROR` |
| 10 | `accept()` could hang | 5000-iteration spin timeout, no printing |
| 11 | ID ignored IRQ case | `(id_reg & $7f) == $49` |
| 12 | Unchecked sizes | Hostname > 250 returns `NET_ERROR`; `readstatus` stops at 255 |
| 13 | Data More not handled | Unchanged; fine while replies fit in 896 bytes |

### Added in later passes

- **Return codes:** `NET_ERROR` (`$fffe`), `NET_NODATA` (`$ffff`, the
  firmware's "nothing available yet") and `NET_CLOSED` (`$fffd`).
  `socketread` checks for status `01` (connection closed) before the length
  check.
- **`socketclose`:** returns `NET_ERROR` unless the status is `00`.
- **`sendcommand`:** the push retry is capped at 3. The redundant drain
  block, the dead `while isbusy()` loop and the debug prints are removed.
- **`socket.p8`:** `send_chunks` returns as soon as a write fails and never
  adds `NET_ERROR` to its count. `send_byte` and `send_string` return
  `uword`.
- **`main.p8`:** uses the returned handle to decide "connected" and only
  closes the socket it opened. Both read sites handle `NET_NODATA`,
  `NET_ERROR` and `NET_CLOSED`. The connect polling loop and the
  `print_status_reg` calls are removed.

### Open items

- **Optional:** skip the read benchmark if the first read returns
  `NET_CLOSED`, but still call `socket.close()`.
- **No push timeout:** `while isbusy() {}` after the push has no timeout.
  This was left as is on purpose, since connecting to a slow host can take a
  long time.

### Check on hardware

- What the firmware returns from a read when no data is waiting (the C
  library expects `$FFFF`).
- Whether the post-push wait ever hangs on a slow or unreachable host.
- Whether the `accept()` timeout ever triggers.

---

# Restructure and hardware testing (2026-12-07)

The sections above describe the old `libnet_uci.p8` / `socket.p8` code.
That code has since been reorganized, and it has now been tested on a C64 Ultimate
(firmware 1.2.1, FPGA 126, core 1.50).

## Layout

| File | Block | Role |
|------|-------|------|
| `src/socket_base.p8` | `socket` (merged) | Portable part: socket table, `errno`/`strerror`, `send_all`, `recv_wait`, `recv_all`, `recv_line`, `inet_ntoa`, PETSCII/ASCII helpers. The API contract is in its header. |
| `src/socket_uci.p8` | `socket` | UCI driver for the API |
| `src/netdrv_uci.p8` | `uci` | UCI hardware: one `command()` transaction per call, with timeouts and recovery |
| `src/socket_calypso.p8` | `socket` | Calypso driver for the same API (untested, compiles for cx16) |
| `src/netdrv_calypso.p8` | `calypso` | net.bin interface (was block `net`) |
| `src/<target>/net_platform.p8` | | Picks the driver per target: programs `%import net_platform` |
| `src/nettest.p8` | | Test client, 22 tests (`make run-nettest`) |
| `src/main.p8` | | Minimal example |
| `tools/nettestd.py` | | Test server (TCP/UDP, port 6464) |
| `tools/c64u_nettest.sh` | | Start server, upload, wait for result |
| `tools/c64screen.py` | | Print the C64U screen as text |

API changes for programs: `socket.init()` replaces `net.load()`,
`create(SOCK_STREAM|SOCK_DGRAM)` and `connect(fd, host, port)` replace
`sockaddr0`, and `send_all` replaces `send_chunks`. `recv(fd, buf, size)`
now fills the caller's buffer. It returns `n`, `0` when the peer closed, or
`SOCKET_ERROR` with `errno` (`EWOULDBLOCK` = no data yet). The old
`NET_ERROR`/`NET_NODATA`/`NET_CLOSED` codes are gone.

## Firmware behaviour found (C64U 1.2.1)

- **Empty READ takes about 40 ms.** 10 empty reads took 24 jiffies. Wait
  loops must use the jiffy clock, never a read count; `nk.p8` now does this.
- **`02,NO DATA: <errno>` reports every failed receive**, not only "nothing
  yet". After an RST it is `02,NO DATA: 104`. Only errno 11 means
  `EWOULDBLOCK`; 104 maps to `ECONNRESET`.
- **Refused connect:** `11,ERROR ON CONNECT: 104` within 1 jiffy. **Unknown host:**
  `84` at once.
- **No listener:** `$12` answers `21,UNKNOWN COMMAND`, so `listen()` reports
  `EOPNOTSUPP` and the test is skipped.
- **Handles:** the firmware reuses handles (20 open/close cycles all got handle
  7). On a peer close the firmware closes the handle itself (status 01).
  `close()` therefore only sends CLOSE for an EOF socket when no other socket
  of ours holds the same handle.
- **Writes of up to 893 bytes** (command queue 896 - 3) and reads of 892 work.
  UDP datagrams of 892 bytes round-trip.

## Results (1 MHz, turbo off)

All 21 tests pass; `listen` is skipped. Throughput in bytes per second:

| | first run | asm loops | + zero-copy read |
|--|--|--|--|
| download 32k | 5765 | 20915 | 32230 |
| upload 32k | 17712 | 40124 | 40124 |
| bidirectional 16k each way | 7680 | 11565 | 12850 |

At 20 MHz (turbo on): about 85 KB/s down, 178 KB/s up, 47 KB/s bidirectional.

## Still open

- Done (2026-12-09): the Calypso driver runs on an X16; see docs/calypso.md.
- Done (2026-12-09): nk, ported to this API, works on the C64U against `prog8nkd`
  on a Linux server and, with the new protocol in `../prog8nk`, on a Mac.
- Optional upstream command: `OPEN_UDP_LOCAL` ($0A, UDP from a chosen local
  port).
- Done (2026-12-09): reads of up to 1472 bytes with Data More, see "Big
  reads" below.
- Bidirectional speed is limited by the 40 ms empty reads. A UDP or receive
  side benchmark with fewer empty polls would show the remaining headroom.

## UDP tests, bind() and NTP (2026-12-07)

New: `socket.bind(fd, port)` (UDP local port, via OPEN_UDP_LOCAL `$0a`;
EOPNOTSUPP on Calypso and on firmware without the command) and
`socket.sock_port[]`; `src/ntp.p8` (SNTP client) with `clock_platform.p8`
for c64/c128 (TI$ + CIA 1 TOD) and cx16 (RTC); nettestd UDP commands
`U:SEND`, `U:WHO`, `U:OTHER`, `U:TO`.

UDP behaviour of C64U firmware 1.2.1 (all tests pass at 1 and 20 MHz):

| Test | Result |
|------|--------|
| boundaries | 3 queued datagrams come out as 3 reads |
| truncation | 1400 byte datagram: 892 bytes with status `04,DATAGRAM TRUNCATED` (EMSGSIZE), the rest is dropped, socket keeps working |
| wrong port | a datagram from another source port is filtered out |
| closed port | no error reported: recv just times out, the next send works |
| multi 3 | three UDP sockets, each gets its own echo |
| local port | `21,UNKNOWN COMMAND`: OPEN_UDP_LOCAL not in 1.2.1 (skip) |
| burst 64 x 512, 10 ms apart | 20 MHz: 64/64; 1 MHz: 22/64 (the test's per byte pattern check is the bottleneck) |
| flood 64 x 512, no gap | 20 MHz: 26/64; 1 MHz: 10/64, never corrupt |

The `c64u` CLI panics (ebiten GUI init) when the Mac has no GUI session,
e.g. over ssh.  `C64U_HOST=<address>` makes `run-nettest`, `run-ntp` and
`tools/c64screen.py` use the Ultimate's REST API with curl instead.

## Receive throughput vs CPU speed (2026-12-07)

`src/netbench.p8`: 1 MiB TCP SOURCE per mode, after an unmeasured 128 KB
warm-up transfer.  C64U firmware 1.2.1, wired ethernet, host a Mac on the
same LAN; the host's timestamps agree with the jiffy times at every speed.

- discard: recv() of up to 892 bytes into one buffer, data thrown away
- screen direct: recv() straight into $0400, each read asking for what is
  left of the 1000 byte screen (two reads per screen: 892 + 108)
- screen copy: full 892 byte reads into a buffer, sys.memcopy to the
  screen, wrapping at 1000

Bytes per second (a "frame" is 1000 bytes, so frames/s is this / 1000):

| CPU MHz | discard | screen direct | screen copy |
|--------:|--------:|--------------:|------------:|
| 1  | 32,446  | 30,261  | 20,763  |
| 2  | 63,421  | 58,743  | 41,066  |
| 4  | 101,639 | 93,762  | 70,611  |
| 8  | 156,503 | 140,748 | 116,941 |
| 12 | 187,804 | 172,842 | 149,440 |
| 20 | 235,635 | 212,549 | 197,844 |
| 48 | 285,975 | 275,941 | 261,056 |
| 64 | 293,993 | 277,156 | 274,736 |

Findings:
- The first connection after a pause is much slower than the next ones
  (at 20 MHz 163 KB/s first, 237 KB/s after), probably the host's TCP
  starting carefully; without the warm-up, whichever mode ran first looked
  slowest.  An earlier single pass run here read that as a 4.6 ms
  per-command firmware floor near 190 KB/s: that was wrong.
- Reads never came back empty: data was always waiting, so the C64 side
  (CPU, then the interface) is the limit, not the network.
- Up to about 12 MHz the CPU dominates: about 25 cycles per byte to read
  from the interface.  Reading straight into the destination costs only
  2.5 ms per extra read at 1 MHz; a copy afterwards costs about 17 cycles
  per byte (sys.memcopy) and is the slowest way at every speed.
- Above 20 MHz it levels off near 290 KB/s; at 64 MHz a read of 892 bytes
  takes about 2.9 ms and a read of ~500 bytes about 1.8 ms, so the limit
  there scales with bytes, i.e. it is on the firmware side of the interface
  (or its TCP window), not the 6502.
- A full text screen per frame needs about 2 MHz (59 screens/s direct,
  enough for PAL 50 Hz, just short of NTSC 60 Hz); at 1 MHz
  straight into screen memory gives 30 screens per second.

## Screen streaming (2026-12-07)

`tools/streamd.py` + `src/stream.p8` (C64 only): a text mode stream of
2033 byte frames (33 bytes control with flags, border/background and 25
SID registers, 1000 screen codes, 1000 colors).  The VIC uses bank 2 with
double buffered screens at $8000 and $8800; each screen has its control
block in front of it and its colors behind it, so a frame is one receive
of 2033 bytes (3 recv() calls).  Colors are copied to $d800 at the flip.
The synthetic test pattern is a plasma with cycling colors, a frame
counter and a sweeping bar (which shows tearing without VSYNC).
`make run-stream STREAM_ARGS="..."` runs it.

C64U is NTSC (59.8 Hz), so VSYNC caps at 59.8 fps.  120 warm-up frames
first, not counted (a new connection starts slow, as in netbench):

| CPU MHz | max fps (no vsync) | KB/s | with vsync |
|--------:|-------------------:|-----:|-----------:|
| 1  | 12.0  | 24.4  | 11.9 |
| 2  | 23.5  | 47.7  | 19.9 |
| 4  | 39.2  | 79.6  | 29.8 |
| 8  | 60.8  | 123.6 | 59.4 |
| 12 | 75.7  | 153.8 | 56.6 |
| 20 | 93.2  | 189.4 | 58.1 |
| 48 | 128.1 | 260.5 | 59.0 |
| 64 | 127.4 | 259.1 | 59.8 |

- From 8 MHz a full screen plus colors at the refresh rate works; 12-48
  MHz runs occasionally missed a frame (a few empty reads: the network,
  not the C64), 64 MHz held 59.8.
- With VSYNC below the refresh rate a frame waits for the next vblank, so
  the rate falls to the next step (60/2, 60/3...) part of the time.
- The split layout (control, screen, colors as three receives, 5 recv()
  calls) was about 6% slower at 20 MHz than the contiguous one.
- Above 48 MHz the stream runs at about 260 KB/s, close to the ~290 KB/s
  receive ceiling.
- Without warm-up frames, short runs looked slow (41 fps with VSYNC over
  250 frames at 20 MHz, against 59.8 steady).

## Video to PETSCII (2026-12-07)

`tools/petscii.py` (numpy) turns a 320x200 RGB image into screen codes and
colors: per 8x8 cell the glyph (all 246 distinct glyphs of the uppercase
ROM set, or the `ascii` / `blocks` subsets) and foreground color with the
least squared error on the background, measured in YUV.  The error reduces
to one matrix product per frame, about 15 ms with automatic background
(the frame's best of the current and its two most common colors, kept
unless another is 5% better), 8 ms with a fixed one, 3 ms ascii/greys.

`streamd.py --video FILE` or `--lavfi SPEC` (ffmpeg test sources such as
mandelbrot or life) streams it with the same frames as the plasma.  With
`--realtime` (default) TCP_NOTSENT_LOWAT keeps at most 4 KB unsent, so a
slow C64 makes the server drop frames and the video keeps its speed; before
that the socket buffers held ~60 frames and a 1 MHz C64 played it in slow
motion.  `tools/c64snap.py` renders the live C64 text screen to a PNG over
REST (at full frame rate it can catch a buffer mid-receive).

On hardware: 30 fps video plays without drops at 20 MHz; at 1 MHz the C64
shows 12 fps of real-time video (the rest dropped).

## Bitmap streaming (2026-12-07)

Protocol v2 (`STREAM 2`, reply `OK <TEXT|HIRES|MULTI> 2 <C|S>`) adds
`streamd.py --mode hires|multi`.  A frame is the 33-byte control block,
the screen (1000), for multicolor the colors (1000), then the 8000-byte
bitmap.  The two buffers sit in VIC banks 1 and 3 (screen $4400/$c400,
bitmap $6000/$e000, control just below the screen), so a page flip is one
write to $dd00 in vblank.  The program must end below $43df (make checks).

Verified on the C64U: a still image streamed in hires matched the local
conversion pixel for pixel (multicolor: 188 of 64000 pixels differ, from
a frame flipping mid-snapshot).  c64snap.py reads bitmap modes too, but the
REST API reads $e000+ as the KERNAL ROM, so it waits for the bank 1 buffer.

Big Buck Bunny trailer (480x270, 25 fps) looped, `--realtime 0` (every
frame sent, so the C64 sets the pace), vsync on:

| CPU    | hires fps | KB/s | multi fps | KB/s |
|--------|-----------|------|-----------|------|
| 1 MHz  | 3.5       | 32   | 3.0       | 30   |
| 8 MHz  | 14.9      | 134  | 12.4      | 124  |
| 20 MHz | 19.9      | 180  | 19.3      | 194  |
| 48 MHz | 27.8      | 251  | 23.0      | 231  |
| 64 MHz | 27.4      | 247  | 23.6      | 237  |

Above 48 MHz it is network-bound (~250 KB/s, close to the 294 KB/s raw
discard limit), so hires reaches the trailer's 25 fps and multicolor
does not quite.  Conversion on the Mac takes ~30 ms (hires) and ~14 ms
(multi) per frame.  Realtime playback at 64 MHz: the trailer at 21.6 fps
multicolor, the earth video (example_video_480.mp4, 30 fps) at 17 fps with
`--gamma 1.8 --saturation 1.5`.

Dark video needs `--gamma` (new, default 1.0): the C64 palette has few
dark colors, so dim scenes otherwise come out mostly black.  `--dither`
(ordered 4x4 Bayer) defaults to 16.

Daylight clip (sample_bison.mp4, 4K 29.97 fps, decoded ~14x realtime on
the Mac), realtime at 64 MHz: multicolor 23.9 fps, hires 27.8 fps.  Straw
grass matches light grey in plain YUV; `--space yuv2 --saturation 1.8`
(chroma counted double, new) keeps it yellow/brown and the bison brown.

## SID audio (2026-12-07)

Protocol 3: the C64 sends `STREAM 3 <rate>`; with `streamd.py --audio
video|FILE|lavfi:SPEC` the reply ends in `A` and every frame starts with a
count and that many bytes of 4 bit samples (two per byte) for $d418.  A
CIA 2 timer NMI plays them from an 11 KB ring at $9400-$bfff (BASIC ROM
switched out while streaming): 7990 Hz in turbo, 3995 Hz at 1 MHz (NTSC;
8010/4005 on PAL), about 60 cycles a tick.  The C64 sends "." after each
frame and the server keeps at most 3 frames unanswered (`--credits`).

Things found on the way:
- Without flow control the Ultimate's TCP receive buffer (~130 KB) held
  seconds of frames: the server wrote them in bursts, so audio timed by
  its clock came in bursts too (and realtime video lagged by a second).
- Waiting for ring space instead of dropping paced the whole stream by the
  audio player (75 tiny reads a frame, 24 fps instead of 59).
- After run_prg the C64U runs the program at 1 MHz for ~2.4 s before turbo
  takes effect: the speed check waits up to 3 s.  (This is probably part
  of the "first connection is slow" effect in the earlier measurements.)
- The IRQ path through the KERNAL (~100 cycles a tick) left 1 MHz streams
  at 0.4 fps; the NMI costs ~60.
- Over WiFi the stream stalls for 1.2-1.9 s about once or twice a minute
  (waiting on the network; no UCI timeouts or retries).  The default 2 s
  audio lead covers that; the C64 keeps its buffer at most 1.25 times the
  first chunk (the lead) and drops the rest, so audio stays in step.

Trailer and bison clip with sound, realtime: no underruns, nothing dropped.

| CPU    | mode  | fps  | audio   |
|--------|-------|------|---------|
| 1 MHz  | text  | 6.0  | 3995 Hz |
| 64 MHz | hires | 22.3 | 7990 Hz |
| 64 MHz | multi | 16-20| 7990 Hz |

The C64U's own audio stream needs wired Ethernet (it is on WiFi), so the
sound was checked by reading the ring back (a test tone's samples match
the server's bytes), not by ear.

## Video from stdin (2026-12-08)

`streamd.py --video -` reads the media from stdin (`yt-dlp -o - ID |`):
one ffmpeg writes the frames to its stdout and the samples to a second
pipe (`pipe:N`, pass_fds), each drained by a thread; the frames wait in a
queue of (audio lead + 2 s) of frames, so ffmpeg can run far enough ahead
for the audio lead.  The video clock now starts at the first frame (a
pipe takes seconds to deliver it), for files too.  `c64u_stream.sh` passes
its stdin on (`<&0`; a background job gets /dev/null otherwise).

A YouTube video (format 18: 640x360 H.264 29.97 fps, AAC; yt-dlp
downloads it at ~3.4 times its bitrate), 64 MHz, hires, realtime, with
sound: 3000 frames in 153 s = 19.6 fps (1649 of 4769 video frames dropped
to keep its speed), 177 KB/s, audio 0 underruns and 81 samples dropped,
one WiFi stall of 1.5 s covered by the audio lead.

## Connection soak (2026-12-07)

`make run-soak SOAK_MINUTES=30` (src/soak.p8, 64 MHz, WiFi): 45739 cycles
of echo / source / abandon connections in 30 minutes, one failure.

- No leak: the firmware gave every connection handle 7, the library always
  fd 1; no UCI timeouts, retries or recoveries; the log connection stayed
  up (idle between reports) the whole time.
- No slowdown: 39.8, 40.6, 39.8 and 35.2 ms a cycle per quarter of the
  run (windows of 100 cycles up to 116 ms: WiFi).
- The one failure (cycle 6155): the connection opened, but the C64's
  "SOURCE 600" line reached the server 8.6 s later, after the C64 had
  given up (5 s timeout).  A lost first data segment and the Ultimate's
  TCP retransmit backoff (it looks like a 3 s initial timeout, then 6 s);
  the next cycle was fine.  Rare (1 in 45000), but a program that sends a
  request and waits 5 s for the answer can see it.
- 142 of the ~15000 "abandon" cycles ended with a reset on the server
  (closing with the echo unread makes the firmware send RST, as BSD
  stacks do); the others closed normally.  No other odd endings.
- The driver's command counter is 16 bits and wraps on runs this long.

## Robustness tests and leftover sockets (2026-12-07)

New nettest cases (with server commands STALL, RESETAFTER, SINKRESET,
LONGLINE, HALFCLOSE/HALFRESULT in tools/nettestd.py), all on the C64U:

- stall mid-transfer: 1500 bytes, then silence.  recv_all returns the 1500
  with ETIMEDOUT after the 2 s timeout; the socket still closes.
- reset mid-download: 4000 bytes intact, then ECONNRESET; send fails after.
- reset mid-upload: sends fail with ECONNRESET ~0.2 s after the reset.
- long lines: recv_line cuts 1000 bytes to 255, keeps exactly 99 whole, and
  the next line is intact.
- half-close: send() is now allowed after the peer's FIN (STATE_EOF) for TCP
  in both drivers ("peer close" no longer expects ENOTCONN).  On UCI firmware
  1.2.1 the firmware closes its socket when a read reports the close, so the
  send fails with EBADF and the test SKIPs; Calypso is untested.

Leftover sockets: the Ultimate keeps a TCP socket until it is closed or the
C64 is reset, also after the program ended.  A reset (REST run_prg) closes
them; RUN again does not.  A program that left 3 sockets open, run 4 times,
used up the firmware's sockets: the Ultimate's own web server, REST API and
telnet then reset every connection (ping still worked) until a reset.

Fix: netfeatures.TRACK_SOCKETS (src/net_features.p8, on by default; a program
can put its own net_features.p8 earlier in -srcdirs).  The UCI driver keeps
"LNET", the firmware handle per fd and a check byte in the cassette buffer
(netplatform.TRACK_ADDR: $033c on the C64, $0b00 on the C128), which a reset
clears.  init() closes the handles recorded there (socket.leftovers) and
starts a new record.  Tested: each RUN of the leaking program closed the
previous run's 3 sockets, handles were reused, the REST API stayed up.
Cost about 280 bytes; nothing when off.  socket_base.p8 now documents that
programs should call close_all() on every way out.

`defer socket.close_all()` right after init() is now the pattern in every
program and in the socket_base.p8 notes.  Measured: about 130 bytes for the
first defer of a program (p8p8's defer stack), 45 when it has one already;
close_all() itself is 25.  On the C64U it closed open sockets on a normal
return and on sys.exit(), which p8p8 also unwinds (also from a helper sub).

## p8p8 overlays (2026-12-08)

demo/ovltest.p8 (overlay behavior and speed) and demo/nettestovl*.p8 (the
suite with the library in overlays), on the C64U at 1 and 64 MHz; details
in docs/overlays.md.  All behavior tests pass; the suite passes with the
library in overlays.  Found: defer in an overlay subroutine does not build
(missing p8ovt_..._prog8_invoke_defers); the program asks for <module>.non
while -o writes <output>.non; 80 nested cross-overlay calls overran the
stack.  Earlier guesses (turbo, the network, zero page) were wrong: the
failed loads were the file name, and slow loads (320 B/s from the emulated
1541) looked like hangs.  Both compiler bugs (defer, the file name) were
fixed in p8p8 the same day; ovltest got its real defer test back and
passes 16/0/0.  docs/reu-requirements.md collects what the library would
want from a shared REU library (p8p8's xmem is the first pass at it).

## Big reads (2026-12-09)

demo/bigread.p8 (`make run-bigread`, C64 only) calls the UCI layer past
MAX_RECV.  Firmware 1.2.1 answers a READ_SOCKET of up to 1472 bytes, TCP
and UDP, in two reply blocks (Data More, then Data Last); the driver's Data
More loop and its straight-to-the-caller path (read_socket_into) put them
together correctly, and the rest of a TCP stream follows on.  A request of
1473 or more is refused with status 82 (out of range) and the connection
keeps working.  The 892 byte truncation seen before came only from our
892 byte requests.  New counter: socket_uci_hw.count_more.

256 KB downloads, read_socket_into, no data check, two runs each:

| CPU | 892 byte reads | 1472 byte reads |
|-----|----------------|-----------------|
| 64 MHz | 291 KB/s, 311 reads | 308-315 KB/s, 180 reads |
| 1 MHz | 32.6 KB/s, 294 reads | 33.4 KB/s, 179 reads |

New switch socket_features.BIG_READS (on by default): MAX_RECV is 1472
instead of 892, and the reply buffer is MAX_READ + 4 bytes (1476, or 896
with it off; it was 1536).  netbench, soak and xmemtest size their receive
buffers with MAX_RECV now (they had 1024 bytes); netbench's screen-copy
mode reads at most a screen.  nettest: "udp truncation" reads a 1400 byte
datagram with recv(..., 500) (a datagram over 1472 bytes would need IP
fragments), and the new "udp 1472 whole" expects the whole datagram, or
MAX_RECV bytes and EMSGSIZE with the switch off.  On the C64U at 64 MHz:
nettest 33 pass, 0 fail, 3 skip with the switch on and off; netbench
discard 305 KB/s with 719 reads per MB.

## Calypso on the X16 (2026-12-09)

First runs on an X16 with a Calypso board.  main.p8's echo worked at once.
nettest found firmware bugs (all in docs/calypso.md, with suggested
fixes): a failed name lookup crashes the board (NULL ip in the DNS
callback), sends are dropped when lwIP's send buffer is full but reported
as sent, a closed connection's callbacks stay on its slot, connections
that are not connected are never freed, no send after the peer's FIN, the
lookup's result byte is not in the reply, and net.bin reads 255 bytes per
page.

Driver: connect() sees the error bits (refused in 5 jiffies, not the 10 s
timeout), send() fails with ENOTCONN on a socket that is no longer
connected instead of losing the data, recv() reports a reset, slots are
taken round robin, driver_stats() shows the four slots, the zero page
arguments are set with nothing in between.  New: MAX_CONNECTIONS (4 on
the Calypso, 8 on the UCI).

nettest: a file log on the X16 (demo/filelog.p8, socket.txt: every
line, each test's name before it runs, connects and closes, the slots
after each test) that survives a hang; multi and max sockets use the
connections the hardware has left; the UDP tests and local ip skip
without them; bad host skips on the X16.  Result: 21 pass, 1 fail (bench
up 32k: the dropped sends), 14 skip.

## Calypso with the fixed firmware (2026-12-09)

The firmware fixes for all seven bugs (docs/calypso.md), plus UDP send,
are on the board.  The driver tells the fixed firmware by its net.bin
(the recv loop's `ldx #0` at $a376) and then: fails a lookup that did
not resolve at once (EHOSTUNREACH, result at $15), checks net_open's and
net_send's result codes, sends after the peer's FIN (half-close), reads
up to MAX_RECV 1472 bytes (recv_sz is a word), and has UDP (bind, a
local port of its own for 0, the 19 byte address header added on send
and checked on receive, EMSGSIZE when cut off).  The old firmware keeps
the workarounds.

Makefile: every program depends on all of src/*.p8 and demo/*.p8 and on
its target's platform directories (a change to
demo/cx16/nettest_platform.p8 did not rebuild nettest).  "bad host" runs
on the X16 again.

nettest on the X16: 34 pass, 0 fail, 2 skip (local ip, listen).

bidir got slower with the bigger reads (bidir 8k 98 -> 39 KB/s): t_bidir
kept at most 1 KB in flight, and one 1472 byte recv() took the whole
window, so the X16 and the network took turns.  The window is a round
trip each, so it measured latency.  Window 1 KB: 39 / 56 KB/s (bidir 8k /
bench bidir 16k), 2 KB: 76 / 98, 4 KB: 98 / 94, 8 KB: 89 / 98.  The
window is now 4 KB.

## Calypso soak (2026-12-09)

Short and 30 minute soaks (demo/soak.p8) on the X16 with the fixed
firmware found two driver races, both fixed:

- recv(): when net_recv gave nothing, the poll after it could already
  show the peer's FIN (data and FIN arrived in between): EOF with data
  still queued ("source size", and "connection reset").  Now a status
  with HAS_DATA means "try again".
- A poll right after another net.bin call can read wrong bytes: right
  after net_open it showed "connected" for a socket still in SYN_SENT
  (the firmware's diagnostic log and a packet capture proved it: the
  driver sent at once, net_send refused, the close freed the
  connecting pcb and lwIP answered the SYN-ACK with an RST).  About 1 in
  1200-3600 connects.  The cause: net_poll reads the status registers
  without the handshake the commands use, and the board resets its SPI
  slave while it re-arms after a command.  Polling twice back to back
  made the board lose data (A/B tested).  The fix,
  socket_calypso_hw.net_poll_safe() (socket.SAFE_POLL): wait for the
  handshake byte to read 1 twice, read the status, check the byte
  again.  The fallback without it: connect() waits a jiffy before its
  first poll, recv() polls again a jiffy later before it ends a
  connection.

Instrumentation in driver_stats() (the soak's HW line): the status at
the last connection end, the longest run of empty reads (slot, status,
net_recv res), how often the status said data was waiting while
net_recv gave none, and the last failure with the connect() before it.

A/B on freshly powered boards, 10 minute soaks with the second
diagnostic image (heap, empty reads and status register counters):
jiffy waits 8795 cycles, bracketed poll 7160 cycles, no failure in
either, no leak, status register always equal to the firmware's
status.  The driver's "data waiting but none read" count (one cycle in
four) is the order of net_recv then poll: the board held data during
an empty read 46 / 68 times in about 400000, never twice in a row.  The
earlier note here that the status says "data waiting" for hundreds of
empty reads was wrong: the run length counts the X16 waiting, the
status is that of its last read.

The slow runs (cycles 98 -> 300+ ms, "source recv: timed out", and a
new image that ran 5-17 times slower than the one before it) were the
WiFi: the firmware joined the first access point it saw with the SSID,
and with several access points that was a weak one now and then (about
3 boots in 16), depending on the boot timing; a reassociation could
pick a weak one mid-run.  The firmware now scans, and joins the
strongest; 13 boots in a row were all fast.  The one stall (the board
dropped off the network until power cycled) has not been seen since.

Firmware with all fixes and enhancements, joining the strongest access
point (2026-12-10): nettest 34 pass, 2 skip (492 KB/s down, 393 KB/s
up); soak 7303 cycles in 10 minutes, no failures, 88 ms/cycle.

## Calypso: the bug fixes alone, and old firmware names (2026-12-10)

The firmware fixes go upstream in two pull requests: the bug fixes
(with joining the strongest access point, as a weak one cost speed and
lost data), and the enhancements (half-close, UDP send, open and send
result codes).  Both have the same net.bin, so
init() tells them apart with a probe: a TCP net_open to address 0 fails
at once only with the enhancements.  With the bug fixes only, the driver
keeps the old firmware's send() and has no UDP and no half-close.

The old firmware crashes on any failed name lookup, so the driver looks
up no names there: a dotted ip address is filled in by the driver (on
every firmware, no lookup), a name fails with EOPNOTSUPP unless the
program sets socket.allow_names_old_fw.  net.bin cannot disagree with
the flashed firmware: the firmware serves //:net.bin from its own image.

| Firmware | nettest | 10 min soak |
|---|---|---|
| bug fixes only, weak access point | 23 pass, 13 skip (one stall-test failure, then clean) | 5450 cycles, 4 failures in the last 20 s (data not arriving) |
| bug fixes + access point scan | 23 pass, 13 skip, 492 KB/s down | 7457 cycles, no failures, 80 ms/cycle |
| driver forced to the old firmware paths | 22 pass, 14 skip (bad host refused at once) | - |
| upstream (unmodified) | 18 pass, 4 fail (uploads, bug 3), 14 skip; no lock-up, bad host refused | - |
| full (bug fixes + enhancements + scan), final | 34 pass, 2 skip, 393 KB/s down and up | 7413 cycles, no failures, 82 ms/cycle |

