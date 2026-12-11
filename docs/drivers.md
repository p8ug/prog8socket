# Drivers

The library's files, all in `src/`:

| File | Block | What it is |
|------|-------|------------|
| `socket_base.p8` | `socket` (merged) | The portable part: socket table, errno, helpers |
| `socket_uci.p8` | `socket` | The Ultimate driver |
| `socket_uci_hw.p8` | `socket_uci_hw` | Ultimate Command Interface access |
| `socket_calypso.p8` | `socket` | The Commander X16 Calypso driver |
| `socket_calypso_hw.p8` | `socket_calypso_hw` | The `net.bin` interface |
| `socket_loader.p8` | `socket_loader` | Loads `net.bin` (X16) |
| `socket_features.p8` | `socket_features` | Feature switches (below) |
| `<target>/socket_platform.p8` | `socket_platform` | Imports the target's driver; platform constants |

## Ultimate (UCI): C64, C128

For the Commodore 64 Ultimate, the Ultimate 64 and the Ultimate-II+
cartridge, through the Ultimate Command Interface at `$DF1C`.

- `MAX_SEND` 893 bytes.  `MAX_RECV` 1472 bytes, the most the firmware sends
  for one read (in two reply blocks); 892 (one block) with
  `socket_features.BIG_READS` off.  A UDP datagram of up to 1472 bytes,
  the largest that needs no IP fragments, arrives whole.
- The firmware resolves host names itself during `connect()`.
- UDP `bind()` needs firmware with `OPEN_UDP_LOCAL`; elsewhere `connect()`
  fails with `EOPNOTSUPP`.  `connect(fd, "0.0.0.0", port)` on a bound socket
  takes datagrams from any host that sends from that port.
- `listen()` / `accept()` need firmware with the listener commands;
  elsewhere `listen()` fails with `EOPNOTSUPP` (firmware 1.2.1 has neither).
- When a read reports that the peer closed, the firmware closes its own
  socket.  `close()` takes that into account.  It also means a send after
  the peer's close (half-close) fails with `EBADF` on firmware 1.2.1.
- The firmware keeps a socket until it is closed or the machine is reset,
  also after the program has ended.  It has about ten; when they are gone,
  the Ultimate's own web server, REST API and telnet stop working too,
  until a reset.  Close sockets on every way out (`defer
  socket.close_all()`); socket tracking cleans up after programs that do
  not.

### Socket tracking

With `socket_features.TRACK_SOCKETS` on (the default), the UCI driver
writes a record of the firmware handles it has open into the cassette
buffer (`socket_platform.TRACK_ADDR`: `$033C` on the C64, `$0B00` on the
C128): the signature `LNET`, one handle per fd and a check byte.  That
memory survives a program's exit and `RUN`, and a reset clears it.

`init()` closes the handles a previous program left in a valid record,
puts their number in `socket.leftovers`, and starts a new record.  It costs
about 280 bytes.  Do not use tape I/O with it on.

## Calypso: Commander X16

For the Calypso board, through its `net.bin` driver, which `init()` loads
into RAM bank memory at `$A000` (`//:net.bin`: the firmware serves the
copy built into it, not a file on the SD card, so `net.bin` always
matches the flashed firmware).  Source of
`net.bin`: <https://codeberg.org/smrobtzz/x16-esp-fw>.

- `net.bin` lives in RAM bank `socket_calypso_hw.netbank`, and every call
  into it goes through `JSRFAR` with that bank selected, so the program
  may have any bank selected (an overlay's, xmem's) when it calls the
  library; `init()` selects the program's bank again after loading.
  Left at 0, `init()` takes the top bank, `cx16.numbanks() - 1`, which
  stays clear of overlays (overlay n is RAM bank n) however many there
  are.  To choose, set it before `init()`:
  - Without xmem nothing else manages the banks above the overlays: any
    of them will do (with overlays 1 to k, k+1 is the first free one).
  - With xmem (p8p8: directly, or through xpages, xstream or uilib's
    saved screens) xmem owns every bank above the overlays, so ask it
    for one.  It hands out byte addresses and `net.bin` is assembled for
    `$A000`, so keep two banks and take the whole bank inside them:

    ```prog8
    long region = xmem.keep("calypso", 2 * 8192)
    void xmem.map(xpages.aligned(region, 8192))  ; selects that bank, at $A000
    socket_calypso_hw.netbank = cx16.getrambank()
    ```

    (not yet run).

- Tested on an X16 (2026-12-09, 2026-12-10) with three firmwares; the
  upstream one has bugs.  `init()` tells them apart (see [Calypso
  firmware](calypso.md#firmware-versions)):

  | Firmware | `driver_info()` | UDP | half-close | names | `recv()` | nettest |
  |---|---|---|---|---|---|---|
  | upstream | "calypso net.bin (old firmware)" | no | no | dotted ip only | 255 bytes | 18 pass, 4 fail (uploads), 14 skip |
  | bug fixes | "calypso net.bin (bug fixes only)" | no | no | yes | 1472 bytes | 23 pass, 13 skip |
  | full | "calypso net.bin" | yes | yes | yes | 1472 bytes | 34 pass, 2 skip |

- Status polls wait for the board's SPI handshake around the read
  (`socket.SAFE_POLL`, on by default): `net_poll` alone can read wrong
  bytes right after another `net.bin` call.  Off, `connect()` and
  `recv()` pause a jiffy instead.  See [Calypso firmware](calypso.md).
- 4 hardware sockets (`MAX_CONNECTIONS`), TCP, and UDP with the full
  firmware (`SOCK_DGRAM` fails with `EOPNOTSUPP` otherwise).
- `MAX_SEND` 1024 bytes, `MAX_RECV` 1472 bytes (`recv()` moves at most
  255 with the upstream firmware).
- UDP: `bind(fd, 0)` and no `bind()` take a local port (49152-65535),
  as the firmware does not say which one it picked; `recv()` keeps only
  datagrams from the address and port given to `connect()` (`0.0.0.0` and
  port 0: any).  A datagram costs a copy through the driver's 1491 byte
  buffer, which adds the firmware's address header.
- A send after the peer closed its side works with the full firmware
  (half-close); otherwise it fails with `ENOTCONN`.
- A dotted ip address (`"192.168.1.10"`) is not looked up, on any
  firmware.
- With the old firmware a host name that does not resolve **crashes the
  board**, so `connect()` takes only dotted ip addresses there and fails
  with `EOPNOTSUPP` for a name, unless the program sets
  `socket.allow_names_old_fw = true` (its names must resolve).  Long
  uploads can lose data there too.
- The upstream firmware may join a weak WiFi access point (5-17 times
  slower, some data lost); the bug fixes make it join the strongest.
- No `listen()` / `accept()`, no `local_ip()`.
- `connect()` waits up to `socket.connect_timeout` (10 s).

## Feature switches

`src/socket_features.p8` holds the defaults as constants, so the code for
a switch that is off is left out of the program:

| Switch | Default | Effect |
|--------|---------|--------|
| `TRACK_SOCKETS` | `true` | [Socket tracking](#socket-tracking) (UCI only) |
| `BIG_READS` | `true` | `recv()` moves up to 1472 bytes instead of 892 (UCI only).  Off: datagrams over 892 bytes are cut off (`EMSGSIZE`), and the driver's reply buffer is 580 bytes smaller |
| `UDP` | `true` | `SOCK_DGRAM` sockets.  Off: `connect()` and `bind()` of one fail with `EOPNOTSUPP` and the UDP code is left out; with the Calypso driver so is its 1491 byte datagram buffer (for programs that use only TCP) |

To change one, copy `socket_features.p8` (keeping the block name and every
constant) into a directory of the program that comes before the library's
`src` in `-srcdirs`; the compiler uses the first one it finds.
