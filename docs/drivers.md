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

- Tested on an X16 (2026-12-09).  The upstream firmware has bugs; with
  the fixed firmware nettest passes everything the board supports (34
  pass, 2 skip).  See [Calypso firmware](calypso.md).
- `init()` tells the fixed firmware by its `net.bin` and uses what it
  has; `driver_info()` says "(old firmware)" otherwise.  The firmware
  with the bug fixes only (no enhancements) has the same `net.bin`:
  `init()` tells it by a probe, and `driver_info()` says "(bug fixes
  only)": no UDP and no half-close there.
- Status polls wait for the board's SPI handshake around the read
  (`socket.SAFE_POLL`, on by default): `net_poll` alone can read wrong
  bytes right after another `net.bin` call.  Off, `connect()` and
  `recv()` pause a jiffy instead.  See [Calypso firmware](calypso.md).
- 4 hardware sockets (`MAX_CONNECTIONS`), TCP and UDP.
- `MAX_SEND` 1024 bytes, `MAX_RECV` 1472 bytes.
- UDP: `bind(fd, 0)` and no `bind()` take a local port (49152-65535),
  as the firmware does not say which one it picked; `recv()` keeps only
  datagrams from the address and port given to `connect()` (`0.0.0.0` and
  port 0: any).  A datagram costs a copy through the driver's 1491 byte
  buffer, which adds the firmware's address header.
- A send after the peer closed its side works (half-close).
- A dotted ip address (`"192.168.1.10"`) is not looked up, on any
  firmware.
- With the old firmware a host name that does not resolve **crashes the
  board**, so `connect()` takes only dotted ip addresses there and fails
  with `EOPNOTSUPP` for a name, unless the program sets
  `socket.allow_names_old_fw = true` (its names must resolve).  Also
  with the old firmware: long uploads can lose data, TCP only (`SOCK_DGRAM` fails with
  `EOPNOTSUPP`), `recv()` moves at most 255 bytes, and a send after the
  peer closed its side fails with `ENOTCONN`.
- No `listen()` / `accept()`, no `local_ip()`.
- `connect()` waits up to `socket.connect_timeout` (10 s).

## Feature switches

`src/socket_features.p8` holds the defaults as constants, so the code for
a switch that is off is left out of the program:

| Switch | Default | Effect |
|--------|---------|--------|
| `TRACK_SOCKETS` | `true` | [Socket tracking](#socket-tracking) (UCI only) |
| `BIG_READS` | `true` | `recv()` moves up to 1472 bytes instead of 892 (UCI only).  Off: datagrams over 892 bytes are cut off (`EMSGSIZE`), and the driver's reply buffer is 580 bytes smaller |

To change one, copy `socket_features.p8` (keeping the block name and every
constant) into a directory of the program that comes before the library's
`src` in `-srcdirs`; the compiler uses the first one it finds.
