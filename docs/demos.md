# Demos and tools

## Example programs (`demo/`)

| Program | Targets | What it does |
|---------|---------|--------------|
| `main.p8` | C64, X16 | Minimal example: connect to the echo service, send a line, print the echo |
| `ntp.p8` | C64, X16 | Set the clock from an internet time server (SNTP over UDP) |
| `nettest.p8` | C64, X16 | The library's test suite, against `tools/nettestd.py` |
| `netbench.p8` | C64, X16 | TCP receive throughput |
| `soak.p8` | C64, X16 | Opens, uses and closes connections for a long time, to find leaks |
| `stream.p8` | C64 | Shows a text or bitmap video stream with sound from `tools/streamd.py` |
| `ovltest.p8` | C64 (p8p8) | What works in p8p8's overlays (REU) and what they cost, see [overlays](overlays.md) |
| `nettestovl.p8`, `nettestovl2.p8` | C64 (p8p8) | The test suite with the socket library in overlays |
| `nk.p8` | C64, X16 | Sends a project's source files (listed in `file.nk`) to a network compile server and asks it to compile them |

`demo/c64`, `demo/c128` and `demo/cx16` hold the demos' own platform
files (`clock_platform.p8` for ntp, `nk_platform.p8`).  The programs that
talk to the test server get its address from `nettest_config.p8`: `make`
writes `build/gen/nettest_config.p8` with this machine's address
(`SERVER=a.b.c.d` and `PORT=n` change it).

## Building

| Command | What it does |
|---------|--------------|
| `make` | Build every program for the C64 and the X16, and a disk image |
| `make check` | Check every program with both compilers (`p8c` and `prog8c`) |
| `make clean` | Empty `build/` |

## Host side tools (`tools/`)

| Tool | What it does |
|------|--------------|
| `nettestd.py` | Test server for `nettest`, `main`, `netbench` and `soak` (TCP and UDP, port 6464): echo, data source / sink, closes, resets, stalls and more (see its header) |
| `streamd.py` | Video, PETSCII and SID audio stream server for `stream.p8` (port 6465; needs ffmpeg, numpy, Pillow) |
| `petscii.py` | Image to C64 text screen / bitmap converter used by `streamd.py` |
| `c64u_nettest.sh` | Starts `nettestd.py`, uploads and runs a program on a C64 Ultimate, prints the results |
| `c64u_stream.sh` | The same for `streamd.py` and `stream.p8` |
| `c64screen.py` | Print a C64 Ultimate's text screen (REST API) |
| `c64snap.py` | Save a C64 Ultimate's screen as a PNG |

## Running on a C64 Ultimate

The scripts upload through the Ultimate's REST API when `C64U_HOST` is
set (otherwise with the `c64u` tool):

```
C64U_HOST=192.168.1.64 make run-nettest           # the test suite
C64U_HOST=192.168.1.64 make run-soak SOAK_MINUTES=30
C64U_HOST=192.168.1.64 make run-ovltest            # p8p8 overlays (REU)
C64U_HOST=192.168.1.64 make run-nettestovl         # the suite, library in an overlay
C64U_HOST=192.168.1.64 make run-stream STREAM_ARGS="--frames 1000"
```

`run-nettest` prints each test's result and exits with 0 when all passed.
The host's firewall must let the C64 reach ports 6464 (and 6465 for the
stream).
