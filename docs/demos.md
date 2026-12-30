# Demos and tools

## Example programs (`demo/`)

| Program | Targets | What it does |
|---------|---------|--------------|
| `main.p8` | C64, X16, MEGA65, RP6502, F256 | Minimal example: connect to the echo service, send a line, print the echo |
| `ntp.p8` | C64, X16 | Set the clock from an internet time server (SNTP over UDP) |
| `nettest.p8` | C64, X16, MEGA65, RP6502, F256 | The library's test suite, against `tools/nettestd.py` |
| `netbench.p8` | C64, X16, MEGA65, RP6502, F256 | TCP receive throughput |
| `soak.p8` | C64, X16, MEGA65, RP6502, F256 | Opens, uses and closes connections for a long time, to find leaks; stops on the stop key (`stopkey_platform.p8`: RUN/STOP, Escape on the RP6502).  On the X16 and RP6502 it also writes `soak.txt` (each result and failure); on the X16 it leaves a trail in golden RAM |
| `trailread.p8` | X16 | After a soak stopped (also after a reset): the soak's trail, and the ZiModem's open connections and free heap, to `trail.txt` |
| `stream.p8` | C64, MEGA65 (the VIC and CIA) | Shows a text or bitmap video stream with sound from `tools/streamd.py` |
| `ovltest.p8` | C64 (p8p8) | What works in p8p8's overlays (REU) and what they cost, see [overlays](overlays.md) |
| `nettestovl.p8`, `nettestovl2.p8` | C64 (p8p8) | The test suite with the socket library in overlays |
| `xmemtest.p8`, `xmemtestovl.p8` | C64 (p8p8) | A 256 KB download into an `xstream` in the REU (p8p8's `xmem`), read back and checked; the second with its code in an overlay. See [REU requirements](reu-requirements.md) |
| `bigread.p8` | C64 | Reads of more than one UCI reply block (up to 1472 bytes): what the firmware does, and 892 against 1472 byte reads timed |
| `nk.p8` | C64, X16 | Sends a project's source files (listed in `file.nk`) to a network compile server and asks it to compile them |

`demo/c64`, `demo/c128`, `demo/cx16`, `demo/mega65` and `demo/rp6502`
hold the demos' own platform files (`clock_platform.p8` for ntp,
`nk_platform.p8`, `filelog_platform.p8` for nettest's file log,
`stopkey_platform.p8` for soak).  The demos time with `socket.jiffies()`,
which every target has.  The programs that
talk to the test server get its address from `nettest_config.p8`: `make`
writes `build/gen/nettest_config.p8` with this machine's address
(`SERVER=a.b.c.d` and `PORT=n` change it).  `SERVER_NAME=host.domain`,
the server's DNS name, is for nettest's "by name" test, which connects by
name; without it that test skips.

## Building

| Command | What it does |
|---------|--------------|
| `make` | Build every program for the C64, the X16 and the MEGA65, and a disk image |
| `make build/ETHML.BIN` | Build mega-ip's `ETHML.BIN` (bank 1, ML only, three sockets) for the MEGA65 from `MEGAIP_DIR` (default `../mega-ip`, its `prog8` branch) |
| `make bins` | Copy new builds of `ETHML.BIN` and `NETZI.BIN` into `bin/`, the files a program hands out ([bin/README.md](../bin/README.md)) |
| `make check` | Check every program with both compilers (`p8c` and `prog8c`), and that `bin/`'s files are what the sources build (`ETHML.BIN` only with `MEGAIP_DIR`) |
| `make clean` | Empty `build/` |

## Host side tools (`tools/`)

| Tool | What it does |
|------|--------------|
| `nettestd.py` | Test server for `nettest`, `main`, `netbench` and `soak` (TCP and UDP, port 6464): echo, data source / sink, closes, resets, stalls and more (see its header) |
| `streamd.py` | Video, PETSCII and SID audio stream server for `stream.p8` (port 6465; needs ffmpeg, numpy, Pillow); also VERA's formats for an X16 player (P8TV's) |
| `petscii.py` | Image to C64 text screen / bitmap converter used by `streamd.py` |
| `vera.py` | Image to the X16's VERA formats (PETSCII with two colours a cell, 160x120 in 120 colours, 320x240 in 16) used by `streamd.py` |
| `c64u_nettest.sh` | Starts `nettestd.py`, uploads and runs a program on a C64 Ultimate, prints the results |
| `vice_nettest.sh` | Starts `nettestd.py` and VICE with an emulated WiC64, runs a program, prints the results |
| `xemu_nettest.sh` | Starts `nettestd.py` and Xemu with the MEGA65's Ethernet on a TAP device (Linux), runs a program, prints the results; also on another host over ssh |
| `m65_nettest.sh` | Starts `nettestd.py`, sends a program to a MEGA65 with `etherload` and runs it, prints the results |
| `m65_features.sh` | Writes `socket_features.p8` with the MEGA65's static address (for the `Makefile`) |
| `c64u_stream.sh` | The same for `streamd.py` and `stream.p8` |
| `c64screen.py` | Print a C64 Ultimate's text screen (REST API) |
| `c64snap.py` | Save a C64 Ultimate's screen as a PNG |

## Running in VICE

`build/nettestc64wic.prg` is nettest with the WiC64 driver.  VICE's
`x64sc` emulates the WiC64 (`-userportdevice 23`), so it runs without
hardware:

```
make run-vice-nettest
make run-vice-soak SOAK_MINUTES=5
VICE_X64SC=/path/to/x64sc make run-vice-nettest     # another VICE
WIC64_TRACE=3 VICE_ARGS=-warp tools/vice_nettest.sh build/nettestc64wic.prg
```

`build/vice.log` gets VICE's output with the WiC64's trace (one line per
command; `WIC64_TRACE=3` also every byte).  VICE 3.10 needs two fixes to
its WiC64 code for every test to pass ([drivers](drivers.md#wic64-c64-user-port)).
On macOS the firewall asks once whether a newly built `x64sc` may use the
network.

With one connection, nettest and soak send each line for the server on
a connection of its own, between the tests (cycles).

## Running on a MEGA65

The MEGA65 takes programs over Ethernet with `etherload` (mega65-tools,
also in M65Connect), once it listens: press SHIFT + £ and the power
light blinks yellow and green (if it does not: DIP switch 2 on the
mainboard, on from the factory since 2024).  `mega65_ftp -e` copies
files to the SD card the same way; it needs `ETHLOAD.M65` in the card's
root, one of the MEGA65's system files.  Allow both tools through the
Mac's firewall (they get the MEGA65's answers on UDP port 4510).

`ETHML.BIN` (`make build/ETHML.BIN`) must be on the SD card in capitals,
next to the `*.M65` files (with a card reader, or `mega65_ftp -e -c 'lcd
build' -c 'put ETHML.BIN' -c exit`).  Then, with the MEGA65 listening:

```
make run-m65-nettest M65_ADDRESS=192.168.1.65 M65_GATEWAY=192.168.1.1 \
    M65_DNS=192.168.1.1                                      # no DHCP on the LAN
ETHERLOAD=/path/to/etherload make run-m65-soak SOAK_MINUTES=5
```

`M65_IP` gives `etherload` the MEGA65's IPv6 address (`etherload -D`
shows it) in place of looking for it.  Each run ends at `READY.`; the
MEGA65 keeps listening for the next one (until its reset button).

## Running on a Picocomputer 6502

`make run-rp6502-nettest` builds `build/nettestrp.rp6502` (p8c only),
starts `tools/nettestd.py`, and sends the ROM over the machine's telnet
console with the SDK's `tools/rp6502.py` (upload, then `LOAD`), through
`tools/rp6502_nettest.sh`:

```
RP6502_HOST=<address> RP6502_KEY=<passkey> RP6502_PY=<sdk>/tools/rp6502.py make run-rp6502-nettest
```

The machine needs Wi-Fi (`SET SSID`, `SET PASS`) and the telnet console
(`SET PORT 23`, `SET KEY <passkey>`), both set in its monitor.  After
`LOAD`, `rp6502.py` says "console did not respond" (it waits for the
monitor's prompt, which does not come while the ROM runs); the script
goes by "Loading ROM" instead.  The results also go to `socket.txt` on
the USB drive.  `make run-rp6502-soak SOAK_MINUTES=5` runs the soak the
same way.

## Running on an F256K2

`make run-f256-nettest` builds `build/nettestf256.pgz` (p8c only, the
W6100 driver: wired Ethernet), starts `tools/nettestd.py`, and runs the program over
the machine's USB debug port with FoenixMgr (`foenixmgr run-pgz`),
through `tools/f256_nettest.sh`:

```
FOENIXMGR=<directory of foenixmgr.ini> make run-f256-nettest
FOENIXMGR=<directory of foenixmgr.ini> make run-f256flat-nettest   # 65816 native, flat memory
FOENIXMGR=<directory of foenixmgr.ini> make run-f256wifi-nettest   # its WizFi360
```

The `foenixmgr.ini` there names the debug port (`port=/dev/cu.usbserial-…`)
and must have `cpu=65c02`: with `cpu=65816` the upload works and nothing
starts (p8p8's `f256_hardware.md`).  Every access over the debug port
resets the machine, not the network chips: the W6100 keeps the address
DHCP gave it, the WizFi360 its connection to the Wi-Fi.  The W6100 needs
the cable plugged in and a DHCP server; the WizFi360 a network saved
(`AT+CWJAP_DEF`: [drivers](drivers.md#wizfi360-foenixwildbits-f256k2)).
The `*f256wifi.pgz` builds are the programs for the WizFi360, the `*f256k.pgz` builds (`make build/nettestf256k.pgz`) are the same
programs for the F256K's MicroKernel.

## Running in Xemu

`build/nettestm65.prg` is nettest for the MEGA65.  Xemu's `xmega65`
emulates its Ethernet on a TAP device, on Linux only
([drivers](drivers.md#mega-ip-mega65-ethernet)).  The script puts the
program and `ETHML.BIN` in a directory Xemu gives the MEGA65 as its SD card
(`-hdosvirt -hdosdir`) and runs Xemu without a window.  With
`XEMU_HOST` it copies them to that host and runs it all there over ssh;
the program then needs that host's address as `SERVER`:

```
make run-xemu-nettest M65_ADDRESS=192.168.1.65              # Xemu here (Linux)
make run-xemu-nettest SERVER=192.168.1.2 XEMU_HOST=192.168.1.2 \
    XMEGA65=/path/to/xmega65 M65_ADDRESS=192.168.1.65 MEGAIP_DIR=../mega-ip
make run-xemu-soak SOAK_MINUTES=5 ...
```

`M65_ADDRESS` (and `M65_GATEWAY`, `M65_DNS` for the DNS server) is for a
network without DHCP; leave it out for DHCP.  `XEMU_TAP` names the TAP device (`tap0`).  `build/xemu.log`
gets Xemu's output.

## Meatloaf on the C64 Ultimate

`build/nettestc64ml.prg` and `build/soakc64ml.prg` are nettest and soak
with the Meatloaf driver (device 16 on the IEC bus).  They run on a C64
Ultimate with Meatloaf on its IEC port, uploaded through the REST API:

```
C64U_HOST=192.168.1.64 make run-ml-nettest
C64U_HOST=192.168.1.64 make run-ml-soak SOAK_MINUTES=10
```

Their file log (`demo/c64ml/filelog_platform.p8`) is a second
connection to the server through the Ultimate's UCI: every test's name,
its steps and the driver's stats arrive as `[c64]` lines in the server's
log, also when the Meatloaf connection under test is what fails.
Meatloaf's own console (its USB serial port, 2000000 baud) shows each
`OPEN`, command and read from the device's side.

`make run-ml-drive-soak` is the same soak with Meatloaf's drive 9 used in
the middle of each echo and source connection, while the reply is still
unread (`build/soakc64mld.prg`, `demo/c64mld/soak_hook.p8`): in turn it
reads a 300 byte file from the drive and compares it, and reads the
drive's status.  It goes to the drive's root directory (`CD//`, which
the drive saves), scratches the file `SOAKREF` and writes it there at
the start.  The
result lines get ` drv <operations> drvfail <failed>`.

`make run-ml-drive11-soak` does that with the Ultimate's own IEC drive,
11, in place of drive 9 (`build/soakc64mld11.prg`,
`demo/c64mld11/soak_drive.p8`): a device on the bus that is not
Meatloaf.  `SOAKREF` goes to that drive's partition 2.

## Running on a C64 Ultimate

The scripts upload through the Ultimate's REST API when `C64U_HOST` is
set (otherwise with the `c64u` tool):

```
C64U_HOST=192.168.1.64 make run-nettest           # the test suite
C64U_HOST=192.168.1.64 make run-soak SOAK_MINUTES=30
C64U_HOST=192.168.1.64 make run-ovltest            # p8p8 overlays (REU)
C64U_HOST=192.168.1.64 make run-nettestovl         # the suite, library in an overlay
C64U_HOST=192.168.1.64 make run-xmemtest           # a download into the REU (xmem)
C64U_HOST=192.168.1.64 make run-bigread            # reads over one UCI block
C64U_HOST=192.168.1.64 make run-stream STREAM_ARGS="--frames 1000"
# a video from stdin, here as yt-dlp downloads it, with its sound
yt-dlp -o - VIDEO_ID 2>build/ytdlp.log | C64U_HOST=192.168.1.64 make run-stream \
    STREAM_ARGS="--video - --audio video --mode hires --vfps 30"
```

With `--video -` one ffmpeg reads the stream from stdin and makes both the
frames and the sound; the clock starts with the first frame, so the
seconds yt-dlp takes to start are not lost.  yt-dlp needs a format that
plays from a pipe (an MP4 with its index at the start, like YouTube's
format 18, which `-o -` picks).  When streamd stops before the video ends
(`--frames`), yt-dlp ends with "Broken pipe".

streamd sends a video at the frame rate the C64 keeps up with, at most
`--vfps`, and leaves the other frames out evenly (every third of 30 at
20 fps).  It looks each second at whether the C64 held it back, and
goes down to just under what it took or up a little.  So one `--vfps`
does for every C64 and mode: a C64 Ultimate at 64 MHz settles near
20 fps in multicolor and keeps 30 in text.  `--adapt 0` sends every frame
it can as before (in bursts when the C64 falls behind); `--fps` fixes the
rate.  The `sent` line reports the rate at the end and the lowest one.

A Commander X16 asks with `STREAM 3 <rate> X16` and gets VERA's formats
(`tools/vera.py`; streamd's header has the bytes): `--x16-mode text`
(40x30 PETSCII, a foreground and background a cell), `bm8` (the default:
160x120, 120 colours of its own each frame) or `bm4` (320x240, 15
colours), at 4:3, with 8 bit signed sound.  The library has no X16 player
of its own: P8TV's (its `src/cx16/p8tvplay.p8`) is one.
On an X16 with a Calypso it played text at 30 fps, `bm8` at 8.6 fps and
`bm4` at 5 fps (170-190 KB/s: each read goes to RAM, then to VERA's data
port), with 12 kHz sound.  Two more: `bm4lo` (160x120, 15 colours, about
15 fps) and `bm4d` (320x240, 15 colours, only the 8x8 blocks that
changed: 15 fps on a talking head, but uneven with motion; an
experiment).  In the 4 bit modes pixel value 0 is VERA's transparent one,
so they use 15 colours.

By hand, through the Ultimate's REST API (`C64U_HOST` is its address):

- Run a program:
  `curl -X POST --data-binary @build/nettestc64.prg http://$C64U_HOST/v1/runners:run_prg`
- Mount a disk image (for example one with a program's overlays, made
  with `c1541`) on drive A (device 8), then wait about 3 s before running:
  `curl -X POST --data-binary @disk.d64 "http://$C64U_HOST/v1/drives/a:mount?type=d64&mode=readonly"`
- Turbo: `PUT /v1/configs/U64%20Specific%20Settings/Turbo%20Control?value=Off`
  (or `Manual`) and `.../CPU%20Speed?value=64`.  Values under 10 are
  padded with a space: `value=%208`.
- After `run_prg` the program runs at 1 MHz for about 2.4 s before the
  turbo takes effect: leave that out of timings.
- The first run of a Python server (`nettestd.py`, `streamd.py`) makes
  macOS ask whether it may accept connections; until that is answered
  the C64's connections stall.

On the X16 (Calypso), with `nettestd.py` running on the host:

```
python3 tools/nettestd.py --exit-on-done &
caly run --hard build/nettestcx16.prg
caly download socket.txt        # the file log, also after a hang
```

`run-nettest` prints each test's result and exits with 0 when all passed.
The host's firewall must let the C64 reach ports 6464 (and 6465 for the
stream).
