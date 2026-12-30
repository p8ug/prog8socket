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
| `socket_zimodem.p8` | `socket` | The ZiModem driver (X16 serial / WiFi card) |
| `socket_wic64.p8` | `socket` | The WiC64 driver (C64 user port, also VICE) |
| `socket_meatloaf.p8` | `socket` | The Meatloaf driver (C64 IEC bus, FujiNet's "N:" device) |
| `socket_megaip.p8` | `socket` | The MEGA65 driver (its Ethernet, with mega-ip; also Xemu) |
| `socket_w6100.p8` | `socket` | The W6100 driver (the F256K2's wired Ethernet, with DHCP and DNS of its own; p8c only) |
| `socket_wizfi.p8` | `socket` | The WizFi360 driver (the F256K2's Wi-Fi module, AT commands; p8c only) |
| `socket_f256.p8` | `socket` | The F256K / Jr. driver (the MicroKernel's TCP and UDP); not run on a machine yet |
| `socket_rp6502.p8` | `socket` | The Picocomputer 6502 driver (the RIA W's modems; p8c only) |
| `cx16/socket_uart_platform.p8` | `socket_uart` | The X16 serial card's UART, used by the ZiModem driver |
| `f256/socket_w6100_port_platform.p8` | `socket_w6100_port` | The F256K2's bridge to its W6100 (`$D8C0`), used by the W6100 driver |
| `f256/socket_wizfi_port_platform.p8` | `socket_wizfi_port` | The F256K2's WizFi360 port (`$DD80`), used by the WizFi360 driver |
| `socket_features.p8` | `socket_features` | Feature switches (below) |
| `<target>/socket_platform.p8` | `socket_platform` | Imports the target's driver; platform constants |
| `<target>/socket_clock_platform.p8` | `socket_clock` | The clock of the timeouts (`jiffies()`, sixtieths of a second): the KERNAL's, or the MEGA65's or RIA's frame counter (the MEGA65's driver reads it at every poll, so its 8-bit count cannot wrap unseen) |

## Choosing a driver

**A program has exactly one driver, chosen when it is compiled.**  Every
driver is a `socket` block with the same subroutines, so two of them in
one program do not compile (`name conflict 'socket'`).  There is no way
yet to build in several drivers and pick one at run time, e.g. to use
the Calypso when there is one and the serial card otherwise.

| Target | Hardware | Import |
|--------|----------|--------|
| C64, C128 | Ultimate (UCI) | `socket_uci` |
| X16 | Calypso board | `socket_calypso` |
| X16 | Serial / WiFi card with ZiModem | `socket_zimodem` |
| C64 | WiC64 (user port), also emulated by VICE | `socket_wic64` |
| C64 | Meatloaf on the IEC bus (device 16) | `socket_meatloaf` |
| MEGA65 | Its Ethernet, with mega-ip (`ETHML.BIN`), also emulated by Xemu | `socket_megaip` |
| F256K2 | Its W6100, wired Ethernet | `socket_w6100` |
| F256K2 | Its WizFi360 Wi-Fi module | `socket_wizfi` |
| F256K, F256 Jr. | The MicroKernel's network (ESP8266 Wi-Fi module or SLIP) | `socket_f256` |
| RP6502 | Wi-Fi of a Pi Pico 2 W as the RIA (p8c only) | `socket_rp6502` |

`socket_platform` imports each target's default: `socket_uci` on the C64
and C128, `socket_calypso` on the X16, `socket_megaip` on the MEGA65,
`socket_w6100` on the F256 (the F256K2's wired Ethernet), `socket_rp6502` on
the RP6502.  So a program that does `%import
socket_platform` gets the default driver of the target it is compiled
for.  To use another one:

- **A program only for the X16** imports the driver itself, in place of
  `socket_platform`:

  ```prog8
  %import socket_zimodem
  ```

  This works with p8lib as it is and with `-srcdirs` by hand.

- **A portable program** (one source for every target, importing
  `socket_platform`) gets its own `socket_platform.p8` for that build, in
  a directory that comes before the library's `src/cx16` in `-srcdirs`:

  ```prog8
  ; my-program/cx16zi/socket_platform.p8
  %import socket_zimodem
  ```

  ```
  p8c -target cx16 -srcdirs src:cx16zi:../libnet_uci/src:../libnet_uci/src/cx16 main.p8
  ```

  The `*cx16zi.prg` builds of this repository do this
  (`demo/cx16zi/socket_platform.p8`, `PCCARGSCX16ZI` in the `Makefile`),
  the `*c64wic.prg` builds for the WiC64 (`demo/c64wic/`,
  `PCCARGSC64WIC`), the `*c64ml.prg` builds for Meatloaf
  (`demo/c64ml/`, `PCCARGSC64ML`), the `*f256wifi.pgz` builds for the
  F256K2's WizFi360 (`demo/f256wifi/`) and the `*f256k.pgz` builds for the
  F256K's MicroKernel (`demo/f256k/`).
  With p8lib, `socket_platform` is `replaceable` (like `socket_features`),
  so the project may have its own; put its directory under the target in
  the project's `p8lib.toml`, and `p8lib srcdirs -target cx16 -own` puts
  it before the library:

  ```toml
  [targets]
  cx16 = ["cx16zi"]
  ```

  A `socket_platform.p8` of your own for the C64 or C128 must keep the
  `socket_platform` block and its `TRACK_ADDR` (copy the library's
  `src/c64/socket_platform.p8` or `src/c128/socket_platform.p8`): the UCI
  driver uses it, and the program does not compile without it, also with
  `socket_features.TRACK_SOCKETS` off.  The X16's needs only the import,
  and so does one for the WiC64 or Meatloaf (they have no `TRACK_ADDR`).

The C128 has only the UCI driver.  A SwiftLink style serial port under
the ZiModem driver is planned ([serial design](serial-design.md)).

## Ultimate (UCI): C64, C128

For the Commodore 64 Ultimate, the Ultimate 64 and the Ultimate-II+
cartridge, through the Ultimate Command Interface at `$DF1C`.

- `MAX_SEND` 893 bytes.  `MAX_RECV` 1472 bytes, the most the firmware sends
  for one read (in two reply blocks); 892 (one block) with
  `socket_features.BIG_READS` off.  A UDP datagram of up to 1472 bytes,
  the largest that needs no IP fragments, arrives whole.
- `recv()` reads straight into the caller's buffer, so the driver's own
  reply buffer only holds the firmware's short replies: 256 bytes
  (`socket_features.UCI_SMALL_REPLIES`; the longest reply in nettest
  was 34 bytes).  Turned off, it is 1476 bytes (896 without
  `BIG_READS`), for programs that read into it through
  `socket_uci_hw.read_socket()`.
- Firmware that takes no more than one block per read (the Ultimate 64
  Elite's 3.14e refuses a larger one as an invalid argument): the first
  read over 892 bytes that is refused makes the driver ask for 892 from
  then on (`socket.max_read`), and it reads again, so a program sees
  nothing but the smaller reads.  A datagram over 892 bytes is then cut
  off, and 3.14e does not say so (no `EMSGSIZE`; it does not report a
  cut datagram at any size).  Tested on an Ultimate 64 Elite, firmware
  3.14e, at 1 MHz (2026-12-12): nettest 32 pass, 0 fail, 4 skip ("udp
  1472 whole" skips when reads are limited); a 5 minute soak without a
  failure.  Firmware 3.15a takes 1472 byte reads and reports a cut
  datagram: nettest 33 pass, 0 fail, 3 skip, and a 5 minute soak without
  a failure (the same Elite, 2026-12-12), as does the C64 Ultimate's
  1.2.1.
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
- The firmware reuses handle numbers: a new socket may get the handle of
  one just closed.  The driver takes care of it; it matters when reading
  logs.
- An empty read takes about 40 ms (firmware 1.2.1).  A loop that waits
  for data must count time with the jiffy clock (`cbm.RDTIM16()`), never
  reads.
- A new connection is slow for its first second or two.
- On WiFi, TCP stalls for 1.2-1.9 s about once or twice a minute (a C64
  Ultimate, 2026-12): timeouts must be several seconds, not one.
- Throughput (nettest, 32 KB, the library in main memory): about 32 KB/s
  down and 40 KB/s up at 1 MHz; about 245-270 KB/s down and 390 KB/s up
  at 64 MHz.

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

- Which file holds `net.bin`, the first that applies:
  1. `socket_calypso_hw.netfile`, set by the program before `init()`
     (e.g. `socket_calypso_hw.netfile_zimodem`, for a menu choice);
  2. `NET.CFG` in the SD card's root directory: plain ASCII, its first
     word names the file (`NETZI.BIN`), upper or lower case.  The machine
     owner's choice for every program.  The rest of the line holds the
     implementation's settings: so far a word starting with `$`, the
     address of the ZiModem card's UART in hex (`NETZI.BIN $9F80`, see
     [NETZI.BIN](netzi.md#using-it)); later perhaps a static address.
     Made from BASIC with
     `OPEN1,8,2,"//:NET.CFG,S,W":PRINT#1,"NETZI.BIN $9F80":CLOSE1`;
  3. `//:net.bin`, then `//:netzi.bin`.  From this default search
     `init()` tries the next file when one does not load or says it
     found no device (`net_init`); a file named by the program or
     `NET.CFG` gets no fallback.

  `netzi.bin` is another implementation of the same API, for the serial /
  WiFi card with ZiModem: [NETZI.BIN](netzi.md).  It gets its own name
  because a Calypso always serves its own `net.bin`, never the SD
  card's.  So with a Calypso the first name loads; without one, the
  second, unless a `NET.BIN` sits in the SD card's root directory (a
  copy of Calypso's on an X16 without one: Release 9.3 and later give
  up after about 2.5 s per call, older ones wait for ever; a `NET.CFG`
  naming `NETZI.BIN` avoids it).  `socket_calypso_hw.loaded_file` says
  which file was loaded.
- A `net.bin` can describe itself just below the capability bits.  This
  is our proposal, not (yet) part of the upstream API; every `net.bin`
  so far has zeros there, which means "not described":

  | Address | Size | Field |
  |---|---|---|
  | `$A0F4` | 1 | layout version, 0: none of these fields (`layout()`) |
  | `$A0F5` | 1 | number of sockets (`sockets()`) |
  | `$A0F6`-`$A0F9` | 4 | implementation, ASCII: `CALY`, `ZIMO`, ... (`impl()`) |
  | `$A0FA`-`$A0FD` | 4 | socket feature bits, low byte first (`features()`, `FEAT_*`) |

  (all in `socket_calypso_hw`).  The data grows down from `$A0FD`, the
  jump table up from `$A015`.  Unlike the capability bits, which stand
  for a release's set of features each (and include the firmware's file
  features), each socket feature has its own bit.  With a layout,
  `init()` goes by the feature bits instead of the capability bits: half-close
  and UDP need `FEAT_SET2` (open status, reopen, half-close, UDP send and
  receive, send status).  With `FEAT_SEND_STATUS` (bit 19, proposed:
  `net_send` gives res 1 when the socket is not connected) the driver
  trusts that instead of asking for the socket's status before each
  send, as it must with the old firmware.  With `FEAT_UART_ADDR` (bit
  20, proposed) the file takes the address of its UART at `$A0F0`-`$A0F1`
  before its first call: `init()` puts `socket_calypso_hw.uart_addr`
  there (set by the program, or from `NET.CFG`).  The driver uses 4 sockets whatever the count says (the API
  promises at least 4).  `driver_info()` shows the description:
  "ZIMO net.bin 4 sockets features $0000c00f caps $0001".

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

- Tested on two X16s (2026-12-09 to 2026-12-11) with five firmwares; the
  old upstream one has bugs, Release 9.3 (the new maintainer's) has our
  bug fixes.  `init()` tells them apart by the capability bits of
  `net.bin` (Release 9.4 and later), or by its code and a probe (see
  [Calypso firmware](calypso.md#firmware-versions)):

  | Firmware | `driver_info()` | UDP | half-close | names | `recv()` | nettest |
  |---|---|---|---|---|---|---|
  | upstream | "calypso net.bin (old firmware)" | no | no | dotted ip only | 255 bytes | 18 pass, 4 fail (uploads), 14 skip |
  | bug fixes | "calypso net.bin (bug fixes only)" | no | no | yes | 1472 bytes | 23 pass, 13 skip |
  | full | "calypso net.bin" | yes | yes | yes | 1472 bytes | 34 pass, 2 skip |
  | upstream Release 9.3 | "calypso net.bin (bug fixes only)" | no | no | yes | 1472 bytes | 23 pass, 13 skip |
  | upstream with the enhancements | "calypso net.bin caps $0005" | yes | yes | yes | 1472 bytes | 34 pass, 2 skip |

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

## ZiModem: Commander X16 serial / WiFi card

For the X16 serial card with an ESP32 running ZiModem (tested with
"Zimodem ESP32 Firmware v4.0.2", the X16 build).  The driver talks to
ZiModem's AT command line through the card's UART
(`socket_uart`, a TL16C2550).  How it works, and what was learned
about ZiModem on the way: [serial design](serial-design.md).

- **Finding the card:** set `socket_uart.base` to the UART's address
  before `init()`, or `socket_features.ZIMODEM_BASE` (see [feature
  switches](#feature-switches)), to use that one.  Left at 0, `init()` tries each UART
  from `$9F60` to `$9FF8` (`$9FB0`-`$9FBF` left out) and takes the first
  that answers `AT` with `OK`, at any speed.  A card's address is set by
  a DIP switch, one of ten I/O ranges: `$9FE0` (IO7 low) by default.
  The X16 memory map asks expansion cards to leave IO7 to cartridges
  (the last range a card should take), so move the card to another
  range, e.g. IO4 (`$9F80`), as on our test machine.  Port 1
  is the ESP32, port 2 (8 bytes on) the 9 pin RS-232 port.  An X16 may
  have several cards: set `base` to choose.  A UART with no modem behind it (e.g. a MIDI card's)
  costs about 4.6 seconds of `init()` (every speed is tried); `base`
  skips the search.  On our test machine, with another card's two
  UARTs at `$9F60` and `$9F68`, `init()` took 11.1 s with the search
  and 0.6 to 1.8 s without it (see **Speed**).
- **Interrupts:** the driver polls, so the card's IRQ/NMI jumper does
  not matter: it leaves the UART's interrupts off, and MCR bit 3 off,
  which keeps the card's interrupt output in its high-impedance state.
  Cards sold before October 2024 have an IRQ/NMI fault, and Texelec
  replaces them free of charge; the polled driver does not use that
  line.
- **Speed:** `init()` finds the modem at any speed from 300 to 921600
  baud, sets it up at 115200, then switches to the speed of
  `socket_features.ZIMODEM_SPEED` (default 230400, see [feature
  switches](#feature-switches)).  The speed is not written to the modem
  (`AT&W`), so it starts at its own speed after it is switched off, and
  the next program finds it wherever this one left it.  `driver_info()`
  gives the firmware and the speed in use, e.g. "Zimodem ESP32 Firmware
  v4.0.2 230400".  Each switch takes about half a second, so with the
  card's address known `init()` took 0.6 s at 115200 (the modem already
  there) and 1.8 s at 230400 (left there by the last run: looked for at
  115200 first, down to 115200, then back up).
- `init()` resets the modem (`ATZ`), which closes the connections an
  earlier program left open.
- 4 connections (`MAX_CONNECTIONS`), TCP only: `SOCK_DGRAM` fails with
  `EOPNOTSUPP`.  No half-close: a send after the peer closed fails with
  `ENOTCONN`.  No `listen()` / `accept()` yet (`EOPNOTSUPP`).
  `local_ip()` works.
- `MAX_SEND` 256 bytes (one `ATTn`: nothing holds the X16 back, so no
  more than the ESP32 buffers), `MAX_RECV` 511 bytes.
- The modem looks host names up.  It answers `NO ANSWER` both for a name
  that does not resolve and for a refused connection: `connect()` gives
  `EHOSTUNREACH` for a name, `ECONNREFUSED` for a dotted ip address.
- **Pull model:** the modem sends nothing until the driver asks for one
  packet (up to 127 bytes), which it does in `recv()` only when every
  open connection's 512 byte receive ring has room for a whole packet.
  So data cannot overrun the X16, but **a socket left unread holds up the
  others**: read every socket that may receive, or close it.
- **Interrupts are off while a packet is read** (the X16's interrupt can
  take longer than the UART's 16 byte FIFO lasts): from asking for it,
  up to about 20 ms waiting for the first byte, to its last byte (6 ms
  for 127 bytes at 230400).  Programs that need every frame's interrupt
  (music, raster effects) may notice.
- A 512 byte receive ring per connection (2 KB for the default 4, in a
  `memory()` slab) and a 256 byte packet buffer, all in main RAM: no RAM
  bank is used, so overlays and xmem are no concern.
  `socket_features.ZIMODEM_SOCKETS` sets the number of connections (1 to
  4): each one less saves 512 bytes.  With 2, nettest passes but for
  "multi 4", which needs 2 sockets beside its log connection and is
  skipped (2026-12-12, with a 5 minute soak).
- `driver_stats()`: `pk` packets, `xon` packet requests, `ovr` UART
  overruns, `drop` bytes for no open connection, `rsync` times the
  command line was brought back in step, `stall` bytes the UART could not
  send, `coll` connects redone (ZiModem's id clash, see [serial
  design](serial-design.md)), `none` requests without an answer.  `ovr`,
  `drop`, `rsync` and `stall` should stay 0.
- **A send that goes wrong** (no `OK` after the bytes, or a byte the
  UART had no room for within a second) fails with `ECONNRESET`: the
  driver gets back in step with the command line (256 NULs first, for
  an `ATTn` still waiting for bytes, see [serial
  design](serial-design.md)) and hangs the connection up.  `init()`
  sends the NULs too, at 115200 and up, for an earlier program that
  stopped in the middle of a send.
- **Trail:** the driver writes its step (+9), a count of steps (+10,
  word) and the start of its last command (+16, 8 bytes) to
  `socket_uart.TRAIL` (`$0780`, golden RAM, which a reset leaves alone),
  beside the soak's own fields (layout in `demo/soak.p8`).  After a hang,
  `demo/trailread.p8` writes it to `trail.txt`.  `TRAIL = 0` turns it
  off.
- The packets' checksum (crc8) is not checked yet.
- Tested on an X16 (2026-12-11 and 12): nettest 24 pass, 0 fail, 12 skip
  (UDP, half-close, listen) at every speed.  At 230400 about 10.8 KB/s
  down, 14.4 KB/s up; a 30 minute soak (20404 cycles) without a failure.
  460800 and 921600
  pass nettest (13 KB/s down, 20-26 KB/s up) but lose a command reply
  about once in 4000 soak cycles.

## WiC64: C64 user port

For the WiC64, the ESP32 WiFi adapter on the C64's user port, with
firmware 2.x (the "R" command protocol), and for VICE's emulation of it
(`x64sc -userportdevice 23`).  Tested in VICE 3.10 only so far.

- **One connection.**  The firmware has one TCP client (`TCP_OPEN`
  "host:port", the WiC64 looks the name up; another open closes the
  first), so `MAX_CONNECTIONS` is 1 and a second `connect()` fails with
  `EMFILE`.  TCP only: no UDP (`EOPNOTSUPP`), no `listen()`, no
  half-close (a send after the peer closed fails with `ENOTCONN`).
- **The user port:** each command is a request and a reply, a byte at
  a time with a handshake (PC2 one way, FLAG2 in `$DD0D` the other).
  The transfer code follows the
  [wic64-library](https://github.com/WiC64-Team/wic64-library).  Reading
  `$DD0D` acknowledges CIA 2's interrupts, and clears FLAG2 with them: do
  not use the KERNAL's RS-232 routines (NMIs) with this driver.
  Interrupts stay on during a transfer (the wic64-library turns them
  off).  A program's own interrupt routine that reads `$DD0D` (a CIA 2
  timer: `demo/stream.p8`'s audio NMI) must OR what it read into
  `socket.cia2_icr`, where the driver looks for FLAG2 too:

      lda  $dd0d                      ; acknowledge the timer
      and  #$10                       ; FLAG2: the WiC64's handshake
      ora  p8b_socket.p8v_cia2_icr
      sta  p8b_socket.p8v_cia2_icr

  Without it a handshake that comes just before the interrupt is lost,
  and the transfer times out (`recv()` fails with `ETIMEDOUT`): the
  stream demo with sound stopped after 5-15 seconds in VICE, also on
  the SuperCPU (`xscpu64`), and would on a C64.  With it 100 frames with
  sound came through on both (1.6 fps and 4 kHz at 1 MHz, 5.6 fps and
  8 kHz on the SuperCPU; 7.9 fps there without sound).
- **Reads:** `TCP_READ` returns what has arrived and cannot be asked for
  less: up to 8192 bytes on the firmware, 240 in VICE.  When it fits,
  `recv()` takes it straight into the caller's buffer; otherwise into
  the driver's 1 KB buffer, which later `recv()` calls empty first.
  More than 1 KB from one read is lost and counted (`driver_stats()`,
  `lost`): not seen in VICE, possible on the real WiC64 when a program
  falls far behind.  Every `recv()` with nothing buffered costs a
  `TCP_READ` (about 10 ms in VICE).
- **The peer closed:** a read fails with "TCP connection closed" once
  the data is read; `recv()` then returns 0.
- **Connect:** the firmware gives up after 5 seconds (`ECONNREFUSED`,
  or `EHOSTUNREACH` for a name: the WiC64 answers the same for both).
  VICE stops the emulation until a connect is done.
- `local_ip()` asks the WiC64 (`GET_IP`); in VICE that is
  `-wic64ipaddress`, or the host's address.  `driver_info()` is the
  firmware version, e.g. "2.1.0 (vice; 3.10)", and `driver_status()` the
  WiC64's message about the last command.

**VICE 3.10** has two bugs in its WiC64 TCP code (`userport_wic64.c`):

1. After a `TCP_READ` its read alarm stays armed and fires every 30
   frames by itself.  Data that arrives while the program reads nothing
   for 0.6 seconds (e.g. during a long send) goes into a reply nobody
   asked for and is lost.  nettest's "sink 8k" fails with it.
2. A `TCP_WRITE` that fails (the peer reset the connection) is retried
   every frame and never answered: `send()` times out after 2 seconds
   (`ETIMEDOUT`) in place of `ECONNRESET`.

A VICE with both fixed, branch `wic64-tcp-read-fix` of the VICE
repository on the development machine: in `tcp_get_alarm_handler`
`alarm_unset(tcp_get_alarm)` in place of the `alarm_set` 30 frames on,
and in `tcp_send_alarm_handler` an error ends the write with a
"Failed to write TCP data" reply (and the bytes-sent count is reset).

nettest in VICE with both fixed: 23 pass, 13 skip (UDP, several
connections, half-close, listen).  About 9.6 KB/s down, 14 KB/s up,
6.7 KB/s both ways.  A 5 minute soak: 2192 cycles, none failed (137 ms
each).  They run with `make run-vice-nettest` and `make run-vice-soak`
([demos](demos.md#running-in-vice)).

## Meatloaf: C64 IEC bus

For [Meatloaf](https://github.com/idolpx/meatloaf)'s network
device on the C64's IEC (serial) bus: FujiNet's "N:" device, through
the KERNAL's serial bus calls.  Built in place of the UCI in the
`*c64ml.prg` builds (`demo/c64ml/socket_platform.p8`).  Tested on a C64
Ultimate at 1 MHz, with Meatloaf's firmware of 2026-12-18.

- **The device:** IEC device 16 (`DEVICE`), its secondary addresses are
  the connections.  `OPEN lfn,16,ch,"tcp://host:port"` connects (the
  device looks a name up), `CLOSE` closes; the data goes through the
  channel itself (`CHKOUT`/`CHROUT`, `CHKIN`/`CHRIN`).  The driver uses
  channels 2-5 (4 connections) and the KERNAL's logical files 100-104,
  out of the way of a program's own.  The URL and the commands are
  PETSCII (the device converts them).  TCP only: no UDP, no `listen()`,
  no half-close yet (the device has `udp://` and a TCP server).
- **Status:** `statusb,<ch>` to channel 15, then 4 bytes back from
  channel 15: bytes waiting (low byte first), connected, error (1 none,
  136 end of file).  A channel without a connection answers one byte
  with ST `$42`.
- **Reads:** `recv()` reads until the byte with EOI (the last one
  waiting); with nothing waiting the device times out at once.  The
  status's count is not used for reading: the device's IEC layer
  (`IECFileDevice`) reads 2 bytes ahead into a buffer of its own that
  the count leaves out, and a driver that read only the count lost 1 or
  2 bytes at the end of a transfer.  Only a `recv()` that gets nothing
  asks for the status, to tell the end from "nothing yet".  `send()`
  asks for it first (the device takes bytes for a connection that is
  gone).
- **Connect:** the device connects during the `OPEN`, and the bus waits
  for it.  A connect that fails leaves no connection on the channel,
  and the device's message is "file not found" whatever the reason: the
  driver says `ECONNREFUSED` for a dotted address and `EHOSTUNREACH`
  for a name.  A refused connect takes about 0.1 s, a name that is not
  found about 9 s.
- **The clock:** the KERNAL's serial routines keep interrupts off during
  each handshake, and the KERNAL's jiffy clock fell to a third of real
  time in nettest.  `init()` switches the library's clock to CIA 2's
  timers (`socket_clock.use_cia()`, `src/c64/socket_clock_platform.p8`):
  no RS-232 through the KERNAL with this driver.
- **Keys and interrupts:** the KERNAL's serial routines read CIA 1's
  interrupt register to time their handshakes, which takes the timer's
  interrupt away when it was due: with `recv()` called over and over
  and nothing arriving (a terminal), 52 of 182 interrupts came, up to
  0.3 s apart, and keys typed in a gap were lost.  So the driver stays
  off the bus when it can (2026-12-29: 174 of 180):
  - `recv()` says `EWOULDBLOCK` without asking the device unless data
    may be there.  The device pulses SRQ (CIA 1's FLAG, `$DC0D` bit 4)
    every 10 ms while data waits on a channel; the driver reads the flag
    at each `recv()`, and a routine of its own before the program's at
    `CINV` (while there is a connection) notes a pulse that the
    interrupt's own read of the register would take away.
  - SRQ only saves asking, it is not relied on: the device is asked
    anyway every 30 jiffies (`ASK_CLOSED`; SRQ does not tell of a close,
    so a close is seen up to half a second late), and every 6
    (`ASK_EVERY`) as long as no SRQ was ever seen (the line is not
    wired on every cable) or the driver's routine at `CINV` does not
    run (a program that set the vector after `connect()` without
    calling the one that was there).
  - `send()` asks for the status first only when the last answer is 30
    jiffies old: a `send()` right after the peer closed can take up to
    half a second of bytes without an error, and the next `recv()` says
    closed.
  - Within a transfer, every 16 bytes, the interrupt's routine is run
    from the driver when none came for two jiffies.  A program's own
    routine at `CINV` is so called from the main program too, between
    two bytes, up to 30 times a second.
  - The driver's routine reads `$DC0D` before the program's, which
    clears it: what it read is in `socket.cia1_icr`, for a program's
    routine that looks there for which interrupt came.  When the driver
    reads the register itself and finds the timer's interrupt due, it
    runs the interrupt's routine only if that interrupt is on (bit 7):
    with Prog8's raster interrupt (`sys.set_rasterirq()`, which turns
    the timer's off) the timer's bit is set every jiffy all the same.
  - The routine is the block `socket_meatloaf_irq`, which must stay in
    main memory: with `socket` in an overlay, leave this block out of it.
  - A program that takes its own routine out of `CINV` again while
    connected, by putting back the address it found, is fine; one that
    put its routine there before `connect()` and takes it out after
    removes the driver's too (then the device is asked every 6 jiffies).
  - 32 KB down went from 3.3 to 3.1 KB/s with this (the interrupts that
    now come take their time), up stayed at 2.6.
  - **A 1581 on the same bus** can lock up when it is written to while
    data waits on a connection: SRQ is its fast serial clock, and the
    device pulses it whatever the bus is doing (seen with p8term, a
    capture to a file; a 1541 has no SRQ).  That is the firmware's to
    fix; until then read what waits before writing to such a drive.
- The device keeps its channels across programs: `init()` closes the
  driver's channels.
- **Short status replies:** on a busy bus a status reply sometimes
  comes back short, which looks like a channel without a connection.
  `status()` asks up to 3 times before it believes one: without that a
  5-minute soak had 12 more failures (send "not connected", connect
  "refused", "reset").

**Firmware bugs**, to report to Meatloaf:

1. **Data that arrived just before the peer closed is lost**
   (`lib/network-protocol/TCP.cpp`).  `fnTcpClient::available()` moves
   the bytes from the socket into its own buffer; `connected()` then
   peeks the empty socket, sees the FIN and says disconnected; and
   `NetworkProtocolTCP::read()` refuses to read when not connected, so
   the bytes in the buffer never reach the C64 (the console shows
   `NetworkProtocolTCP::read(9)` over and over).  Every reply of a
   server that sends and closes (an HTTP reply with `Connection: close`)
   loses its end.  The fix: read while `connected()` or `available()`.
2. **A failed connect always says "file not found"**
   (`lib/device/iec/network.cpp`, `iec_open()`): the TCP error is
   overwritten, so a refused connect and an unknown name look the same
   (see Connect above).
3. **With JiffyDOS, the last byte of a transfer is sometimes lost**
   (`lib/bus/iec/protocol/jiffydos.cpp`, `transmitJiffyByte()`).  It is
   the byte sent with EOI, the last one waiting: a soak's 8-byte reply
   `OK ECHO\n` reached the C64 as `OK ECHO`, the status then said
   nothing waiting and connected, and the C64 waited for a newline that
   never came.  About 1 cycle in 500 to 1000 of the soak, as "ECHO
   COMMAND: TIMED OUT".  The device signals EOI with CLK high and DATA
   low and released DATA 61 µs into the byte.  The C64 reads that status at
   about 50 µs, but a VIC bad line holds it up for 40-43 cycles (about
   3% of the bytes; its "done" came as late as 104 µs instead of
   63-66).  It then read CLK high and DATA high, which is "error" (ST
   `$42`, the same as an empty read, so the driver cannot tell), threw
   the byte away, and the device took its "done" for a byte delivered.
   The fix: hold EOI until 110 µs.  A 40-minute soak went from 4 failures
   in 4563 cycles to 0 in 4594, and its empty reads from 482 to 14.  Not
   tested on PAL.  The stock KERNAL's routine (`transmitIECByte()`) has
   a real acknowledgement for EOI and lost nothing in 19704 cycles.
4. **With the stock KERNAL, the bus sometimes hangs**
   (`lib/bus/iec/IECBusHandler.cpp`, `transmitIECByte()`).  When the C64
   asserts ATN after the device's `task()` last looked for it and before
   `transmitIECByte()` turns interrupts off, the ATN interrupt has
   already pulled DATA low; the routine then waits for DATA high
   ("ready to receive") for ever, with interrupts off, and the C64 waits
   for the device.  A soak hung at about cycle 335; the device's
   console (`iec state`) showed `IEC wait ready-to-receive (DATA high)`
   with ATN and DATA low.  The fix: return when ATN is already flagged.
   19704 soak cycles in 5.5 hours since, without a hang.

Bugs 1, 3 and 4 are fixed upstream (idolpx/meatloaf pull request 97,
December 2026).  Pull request 102 fixes a hang with JiffyDOS on a
Freenove ESP32-S3 board: `task()` asked the device for data before it
looked at ATN.

nettest (2026-12-19), the firmware of 2026-12-18: 18 pass, 6 fail, 13
skip; the six failed with bug 1 (source 8k, peer close, half-close, no
data, long lines and bench down 32k each lost what came before the
server's close).  With bug 1 fixed: 23 pass, 0 fail, 14 skip, and a
5-minute soak 1-5 failures in about 550 cycles, all bug 3.  With bugs
3 and 4 fixed as well: 23 pass, 0 fail, 14 skip with JiffyDOS and with
the stock KERNAL; soaks of 40 minutes and 2 hours (JiffyDOS, 14021
cycles in the 2 hours) and of 30 minutes, 2 hours and 3 hours (stock
KERNAL) without a failure.
About 3.2 KB/s down, 1.8 KB/s up, 2.2 KB/s both ways at 1 MHz.
`make run-ml-nettest` runs it ([demos](demos.md#meatloaf-on-the-c64-ultimate)).

## mega-ip: MEGA65 Ethernet

The MEGA65 has an Ethernet controller (the 45E100), not a network
processor: the TCP/IP stack runs on the machine.  This driver uses
[mega-ip](https://github.com/mega65-c65/mega-ip), Scott Hutter's stack
for BASIC 65 (64tass, public domain), as a binary built to run from bank
1 and without what only BASIC uses: `ETHML.BIN`.
Tested on a MEGA65 and in Xemu (Linux, a TAP device).

- **`ETHML.BIN`** must be on the SD card, in the program's directory:
  `init()` loads it to `$12000` (bank 1, BASIC's variable space) with the
  hypervisor, and fails with `ENODEV` without it, or with a build for
  another bank or ABI (the stock `ETH.BIN` runs from bank 4).  Its name on
  the card must be in capitals, `ETHML.BIN`: the hypervisor finds only
  files whose long name is all uppercase (a file copied as `ethml.bin` is
  not found; Xemu's virtual SD card does not mind).  `make build/ETHML.BIN`
  builds it from the mega-ip sources in `MEGAIP_DIR` (default
  `../mega-ip`, its local `prog8` branch, which takes the banks and
  `ML_ONLY` from the command line).  Its code and buffers take
  `$12000-$19FFF` and `$1B000-$1EFFF`: keep other data out of them.  Banks 4 and 5 are the
  program's (why, and what it means for p8p8's modules:
  [mega65.md](mega65.md#why-bank-1); what the ML-only build leaves out:
  [mega65.md](mega65.md#the-ml-only-build)).
  `driver_info()` is its ABI version, "mega-ip abi 1.0".
- **The calls:** mega-ip runs with CPU `$2000-$7FFF` mapped to `$12000`,
  where the program itself is.  `init()` copies a stub of 183 bytes to
  `$1E00` (memory the KERNAL leaves free): it maps mega-ip in, calls the
  entry point and maps the program back (the map p8p8's start set:
  nothing in the lower half, the KERNAL at `$E000`).  `send()` queues a
  byte at a time with mega-ip's send-byte call, `recv()` takes up to 255
  bytes a call into the caller's buffer (its 32-bit pointers reach bank
  0 whatever is mapped).
- **Interrupts are off during each call into mega-ip** (the stub's
  `sei`, the caller's flag back after).  With them on, the KERNAL's
  interrupt handler ran with mega-ip mapped in place of the program, and
  in Xemu nettest stopped at a random test in 2 runs of 3, the CPU in
  the KERNAL (not seen on the machine, but the same can happen there).
  mega-ip's own `php`/`sei`/`plp` never turns them on.
- **Nothing runs in the background.**  `recv()`, `send()` and the waits
  call mega-ip's poll, which takes in what arrived, answers ARP and ping,
  and sends what is queued.  A program that does not call the library
  for a while leaves frames in the controller (it holds three).
- **Three connections** (`MAX_CONNECTIONS`, `EMFILE` for a fourth):
  `ETHML.BIN` is built with three of mega-ip's sockets, each with its own
  rings, and the driver selects one before each call
  ([mega65.md](mega65.md#several-sockets)).  `init()` refuses a build
  with fewer.  TCP only: no UDP.
- **Half-close:** after the peer's FIN, `recv()` returns 0 and `send()`
  goes on (mega-ip's CLOSE_WAIT); `close()` then sends the FIN once what
  is queued has been acknowledged.  `send()` fails only after a reset
  (`ECONNRESET`) or once the connection is gone (`ENOTCONN`).
- **`listen()`** (`socket_features.MEGAIP_LISTEN`, on by default; off:
  `EOPNOTSUPP`) arms mega-ip's listener in one of its free sockets: one
  listening socket (`EADDRINUSE` for a second).  `accept()` runs the
  stack once and gives the connection it took a socket of its own, and
  the listener moves to another free socket.  While all three are in
  use, `accept()` says `EWOULDBLOCK` and a client's connect is not
  answered (it retries) until one is closed; a `connect()` with no
  socket free takes the listener's (it listens again once one is).
- **`set_option(fd, SO_NO_RX_CHECKSUM, true)`**: mega-ip does not sum
  the TCP checksum of what that connection receives (it still checks the
  lengths, and the IP header's checksum).  Summing is about 0.7 ms of
  the 1.1 ms a full segment takes: for a stream from a machine on the
  same LAN, where Ethernet's CRC checks every frame anyway.  The option
  is per connection; set before `connect()` it is applied there, and an
  accepted connection starts without it.  Needs an `ETHML.BIN` with
  mega-ip's `ETH_SOCKET_OPTIONS` (`$7624`): with an older one
  `set_option()` returns false with `EOPNOTSUPP`.
- **The address:** DHCP in `init()` (15 seconds at most, `ENETDOWN`), or
  a static one: `socket_features.MEGAIP_ADDRESS`, `MEGAIP_GATEWAY` and
  `MEGAIP_NETMASK`, or `socket.mip_address` (and `_gateway`, `_netmask`)
  set before `init()`.  The `Makefile` takes `M65_ADDRESS=a.b.c.d` (and
  `M65_GATEWAY`, `M65_DNS`) for its MEGA65 builds.
- **Host names** are looked up by DNS with mega-ip's resolver
  (`socket_features.MEGAIP_DNS`, on by default; off leaves the code out
  and a name gets `EHOSTUNREACH`).  The server: the one DHCP names, or
  with a static address `MEGAIP_DNS_SERVER` (`socket.mip_dns`); with
  none, mega-ip's own, 8.8.8.8, through the gateway (no server and no
  gateway: `EHOSTUNREACH` at once), which knows no names that only the
  LAN's server has: nettest's "by name" test with such a `SERVER_NAME`
  needs `M65_DNS`.  A name not found is `EHOSTUNREACH`,
  no answer in 10 seconds `ETIMEDOUT`.  Names up to 127 characters.  On
  the machine, through the LAN's server: a LAN name in 1 frame, a name
  on the Internet in about 20, a name not found in about 20.
- **The MAC address** comes from the SD card's config sector (the
  hypervisor sets it).  Xemu's config sector may hold none: the
  registers read 0, and mega-ip would send with 0 as its source (a
  bridge drops that).  `init()` then sets a locally administered one,
  `02:4D:36:35` and two random bytes.
- **Timeouts:** the MEGA65's KERNAL has no jiffy clock (`cbm.RDTIM`
  reads the time of day), so `socket.jiffies()` counts frames there, 50
  a second in PAL: `timeout` and the waits are 20% longer than on the
  others.  mega-ip's own timers count frames too.
- `ETH_INIT` waits about 4 seconds for the PHY with interrupts off.
- **ARP:** mega-ip counts its ARP timeout in polls (15 polls, 8 tries),
  not in time.  Polled as fast as the machine goes, it gave up on the
  first connect long before the reply could come (`ECONNREFUSED`; on the
  machine, not in Xemu).  `connect()` polls once a frame while mega-ip
  waits for ARP: about 2.4 seconds.
- **Local ports:** mega-ip counts them up from 49153 on every load, so a
  program run again used the ports of its last run, which the server
  may still keep (TIME_WAIT): connects failed with `ECONNREFUSED` after
  6 seconds.  And past 65535 its count goes on at 0.  The driver keeps
  the count itself: a random start in 49152-65535, the next port for
  each connect, back to 49152 after 65535 (a soak makes over 12000
  connections in 5 minutes).

**Xemu**: its Ethernet needs Linux (`-ethertap`, a TAP device made
beforehand); the macOS builds have none.  On the first start Xemu's new
SD card image shows the MEGA65's onboarding screen and waits for a key:
start it once with a window, or copy sector 1 (the config sector) of an
image that has been through it.

nettest on a MEGA65 (static address, 100 Mbit LAN): 27 pass with
`SERVER_NAME` (DNS), 11 skip (UDP, several connections),
the whole run in about
14 seconds; 32 KB down in 5 frames (about 390 KB/s, the server on Wi-Fi),
up in 23.  mega-ip receives into its ring and out of it by DMA, and sums
the checksum in a tight loop: a full segment takes about 1.1 ms (it was
about 10 ms, about 120 KB/s).  Only two segments are in flight (the
controller holds three frames), so the round trip sets the rate: about
690 KB/s from a wired machine, 430 KB/s over Wi-Fi.  A 60 minute soak on
the machine with that mega-ip: 161851 cycles, none failed (22 ms each).  In Xemu (TAP device in a bridge): the same 23 pass, about
58 KB/s down, 15 KB/s up.  A 5 minute soak in Xemu right after it: 3123 cycles, none
failed (about 100 ms each).  They run with `make run-m65-nettest` on the
machine ([demos](demos.md#running-on-a-mega65)), `make run-xemu-nettest`
and `make run-xemu-soak` in Xemu ([demos](demos.md#running-in-xemu)).

## RP6502: Picocomputer 6502 with Wi-Fi

`socket_rp6502.p8`, for a Picocomputer 6502 whose RIA is a Pi Pico 2 W
(the machine's manual: "Modem Emulation").  p8c (p8p8) only: prog8c has
no rp6502 target.  The Wi-Fi is set up in the machine's monitor (`SET
SSID`, `SET PASS`).

- Each connection is one of the RIA's modems, the file `AT:`: up to 4
  (`MAX_CONNECTIONS`), set to plain TCP (`\N0`), no echo, results in
  words, no escape characters (`S2=255`), then `ATDhost:port`.  The
  modem looks names up.  A name that is not found and a refused
  connection both give `NO CARRIER`: a name gets `EHOSTUNREACH`, an
  address `ECONNREFUSED`.
- TCP only (`SOCK_DGRAM`: `EOPNOTSUPP`); no half-close, no `local_ip()`.
- `listen()` takes a modem of its own (one of the four) that listens on
  the port (`AT\Lport`: the manual's `AT\L=port` gives `ERROR`, the
  firmware reads the digits right after `\L`).  The firmware rings the
  first listening modem on hook when a call comes and drops the call when
  there is none.  The listening modem answers by itself (`S0=1`): until a
  call is answered, the firmware's TCP stack throws away what the caller
  sends.  With `ATA` from `accept()`, 3 calls in 10 that spoke first lost
  their first line; with the modem answering, none in 20.  `accept()`
  takes the answered call (`CONNECT`): that modem becomes the new
  socket's, and another modem listens in its place, when one is free
  (until then calls are refused).  The telnet console's port gives
  `EADDRINUSE`.
- **A program stopped from outside keeps its modems.**  The firmware
  hangs up a program's connections, and stops its listeners, only when
  its chain of programs ends, not when it is stopped (a BREAK, which
  `rp6502.py run` sends before each load).  So a program that is stopped
  while it has connections open leaves them open, using up the four
  modems, and a listener left that way takes calls on its port that
  nobody answers.  The monitor's `REBOOT` (or the reboot button) clears
  them.  A program that ends by itself closes them (`close_all()`, see
  [the API](api.md)).
- `send()` and `recv()` move at most 512 bytes (one call of the RIA, its
  stack); `send()` gives 0 when the modem takes nothing now.
- **The peer's close.**  The modem has no call for its state, only the
  data: when the peer closes, the firmware waits until every byte that
  came has been read, and then the next read gives `\r\nNO
  CARRIER\r\n` and nothing else.  So the driver reads at least 14
  bytes at a time, one RIA call per read, and a read of exactly those 14
  bytes is the close.  A peer that sends just those bytes, arriving
  alone, would be taken for gone.  A `recv()` of fewer than 14 bytes
  goes through a 64 byte buffer per connection.  After the close the
  modem is in command mode, where bytes are commands: `send()` writes
  only while the connection is up.
- The timeouts count the RIA's frames (`socket_clock`), which go on only
  with a VGA module.  Its count is 8 bits, counted on in a word whenever
  the clock is read: `send()` and `recv()` read it, so a program that
  times a long transfer by its ends sees the right time (before, netbench
  said 452 KB/s where it was 157).
- netbench, the server on Wi-Fi: about 157 KB/s into a buffer, 160 KB/s
  into a 1000 byte "screen", 128 KB/s copied there; nettest's 32 KB down
  at about 140 KB/s.
- The emulator (`rp6502-emu`) has no network: `init()` gives `ENODEV`.

## W6100: Foenix/Wildbits F256K2

The F256K2's wired Ethernet, a WIZnet W6100: a chip with TCP and UDP of
its own, driven through its registers (`socket_w6100.p8`) over the K2's
bridge to it (`f256/socket_w6100_port_platform.p8`).  p8c only, the
default of the `f256` target.  Tested on an F256K2 (the chip's version
$4661, 100 Mbit full duplex, 2026-12-24): nettest 36 pass, 0 fail, 2 skip
(no server name given; no `SO_NO_RX_CHECKSUM`), and a 60 minute soak
against a wired server of 403959 cycles (about 8 ms each) without a
failure.

- **Local ports are not reused while open**: `connect()` picks them from
  49152-65535 in turn, and skips one an open socket or the listener
  still holds.  Before that, the counter came back to a long lived
  connection's port every 16384 connections, and that connect timed out.

- **Fast**: against a wired server TCP about 490 KB/s down and up (32 KB
  in 4 jiffies, so the figures are rough), both ways at once about 280
  KB/s; against one on Wi-Fi about 220-245 KB/s down and 280-330 KB/s up,
  both ways at once about 100 KB/s; a UDP burst of 64 datagrams of 512 bytes 45 KB/s.
- **DHCP and DNS are the driver's**: the chip has neither.  `init()` asks
  a DHCP server (in about a second) when the chip has no address, which
  is after it was powered on; a later program finds the address in the
  chip and skips it.  The lease is not renewed.  Host names in
  `connect()` are looked up with the DNS server DHCP named (8.8.8.8 when
  it named none), which is kept in the chip too: in `SLDIPR`, the
  socket-less commands' address, unused otherwise.  `init()` waits up to
  `timeout` for the cable's link and fails with `ENETDOWN` without one, or
  when no DHCP server answers.
- **A MAC address of the driver's**: the chip has none of its own.
  `init()` gives it `socket.w6_mac` (02:f2:56:4b:32:01, a locally
  administered one) when it has none yet; set `w6_mac` before `init()`
  (and power the K2 off and on) for another.  Two K2s on one network need
  different ones.
- **Socket 0 receives into 8 KB**: the chip has 16 KB for each way's
  buffers.  With `W6100_SOCKETS` at 4 (the default), `init()` gives socket
  0, the first connection, 8 KB to receive into, sockets 1-3 and 7 2 KB
  each, and 4-6, unused, none; above 4 every socket has 2 KB.  Send buffers
  are 2 KB each.  A bigger buffer is a bigger TCP window: P8TV's player,
  which reads in bursts between waits for the raster, stalled for about 5
  s at a time with 2 KB, and streams 440 KB/s without a stall with 8 KB.
- **TCP acknowledges at once**: the driver sets the socket mode's ND bit
  (no delayed ACK), so a sender with a small window does not wait for the
  chip's delayed acknowledgement.
- `MAX_SEND` and `MAX_RECV` 2048 (the bridge moves at most 2048 bytes at
  once).  A datagram is
  sent whole, up to 1472 bytes (`EMSGSIZE` above).
- `socket_features.W6100_SOCKETS` connections (4, at most 7: the chip's
  sockets; socket 7 is DHCP's and DNS's).
- UDP: one datagram per `recv()`, cut to the buffer with `EMSGSIZE`, from
  the connected peer's address and port only (others are dropped: `skip`
  in `driver_stats()`).  `connect()` to `0.0.0.0` takes datagrams from
  anyone and sends to the last one heard from.  What does not fit in the
  socket's receive buffer is lost (nettest's UDP FLOOD: 5 of 64).
- TCP: the peer's close is a half-close (`send()` still works);
  `listen()` with one listener at a time, which takes one connection and
  then listens again on another free socket.
- `init()` closes the chip's sockets that an earlier program left open.

How the chip was found to behave through the bridge (the driver copes):
- `Sn_RX_RD` read back before the `RECV` that follows its write gave the
  old value, so the driver keeps where it reads and where it writes
  (`Sn_TX_WR` after `OPEN` is not the connection's: `CONNECT` sets it)
  itself.
- A peer's reply and its FIN can come between reading `Sn_RX_RSR` and
  `Sn_SR`: `recv()` reads the size again before it gives the end.

The bridge (machine facts, for the F256K2's library in p8p8 later): nine
registers at `$D8C0`-`$D8C8` in I/O page 0 (`$F018C0` flat); `$D8C1`
holds the SPI frame's control byte, whose block select picks the chip's
common registers (`$00`), a socket's registers (`$08 + 32n`), its send
buffer (`$10 + 32n`) or its receive buffer (`$18 + 32n`).  The rest is in
the port file's header.

**Flat memory (`f256flat`).**  The same driver builds for p8p8's
`f256flat` target, the 65816 in native mode with the 2 MB flat (a 2x
core): `build/%f256flat.pgz`, `make run-f256flat-nettest`.  On the K2
(core 02020113, 2026-12-26) nettest against the wired server gave the
same results as `f256` (34 pass; REFUSED and RESET MID-DOWNLOAD fail
against Windows only) and the same speed, 490 KB/s each way.  It is no
faster because the bridge's FIFO is one register read a byte at a time.
With `%overlay 1, socket, socket_w6100_port` the driver's 8.9 KB of
code go into bank 1, out of the 48 KB below `$c000`, also at the same
speed.  One thing about the bridge only shows there: **read from code
outside bank 0, the FIFO (`$D8C8`) gives the byte before**, the first
one twice, with absolute and long addresses alike (and `$F018C8` does not
empty the FIFO at all).  Every 16-bit register then read as two equal
bytes, and a connection's first send went out with up to 2 KB of what an
earlier program had left in the send buffer.  So the FIFO's two loops are
a block of their own, `socket_w6100_fifo`, which stays in bank 0 when
`socket_w6100_port` goes into an overlay: do not put it in one.

`socket.recv_far(fd, dest, size)` receives to a 24-bit address of the
flat memory (`dest`, a long) instead of a buffer: the bytes go from the
FIFO straight there with the 65816's long indirect store (in
`socket_w6100_fifo`, for the reason above), with no copy after.  P8TV's
player receives its pictures that way: 320x180 at 8.5 fps instead of 6.2
with a receive into a buffer and `farmem.copy`, the same as `f256`
through the MMU's window.  On `f256` it is `SOCKET_ERROR` with `EINVAL`
(the 65C02 has no long addresses; `socket_w6100_fifo.far()` is false).

`make run-f256-nettest` runs the tests on the machine (below, and
[demos](demos.md)).

## WizFi360: Foenix/Wildbits F256K2

The F256K2's Wi-Fi module, a WIZnet WizFi360, driven with its AT
commands over the machine's port for it (two registers at `$DD80`, I/O
page 0: `f256/socket_wizfi_port_platform.p8`).  p8c only.  Not the
default (the K2's W6100 is, above): the `*f256wifi.pgz` builds use it
(`demo/f256wifi/socket_platform.p8`).  Tested on an F256K2 (the module's AT version 1.1.2.0,
2026-12-24): nettest 32 pass, 0 fail, 6 skip (two of them the module's
UDP limits, below).

The module joins the network it has saved (`AT+CWJAP_DEF`, in its flash;
`AT+CWJAP` alone may not be kept); the driver does not join one.
`init()` waits up to `timeout` for it to be on the Wi-Fi (after a reset it
joins in a few seconds), and succeeds when the module answers.

- **Read often.** The module sends what arrives on its own, as
  `+IPD,id,len:` and the bytes; it has no passive receive mode
  (`AT+CIPRECVMODE`), and on the K2 nothing holds it back: its RTS/CTS
  flow control made no difference, and what does not fit in the port's
  2047 byte FIFO is lost.  At 115200 baud that is 0.17 s of data.  Every
  call of the library (`recv()`, `send()`, the waiting helpers) empties
  the FIFO into the connections' rings (`WIZFI_RING`, 2048 bytes each), so
  a program must call it at least that often while data comes, and read
  each socket before its ring fills.  What is lost is counted (`drop` in
  `driver_stats()`), and TCP cannot get it back: the module acknowledged
  it.
- **11 KB/s each way** at most (115200 baud): measured 11.3 KB/s down,
  9.2 KB/s up and 9.6 KB/s both ways.  The port's speed is not known to be
  settable (the reference code's status bit 0 is named `CTRL_FAST`;
  untried, and a module set to a speed the port cannot match is out of
  reach until it is powered off).
- `MAX_SEND` 1024 (one `AT+CIPSEND`; the module takes 2048, but an echo of
  a whole send then would not fit in the ring while `send()` waits for its
  `SEND OK`), `MAX_RECV` 2045.
- `socket_features.WIZFI_SOCKETS` connections (4, at most 5: the module's
  link ids 0-4, which are the driver's slots); each has a `WIZFI_RING`
  byte ring.
- Names are looked up by the module (`AT+CIPSTART` takes them).
- UDP: one datagram per `recv()`, cut to the buffer with `EMSGSIZE` (each
  is kept whole in the ring, with its length).  `bind()` sets the local
  port; without it the driver picks one (from 50000 on: the module gives
  every link the same one).  `connect()` to `0.0.0.0` takes datagrams from
  anyone (the module's UDP mode 2).  Two things the module does that the
  driver cannot help:
  - a connected socket gets datagrams from any port of its peer, and the
    module reports them as from the connected port (`AT+CIPDINFO`), so
    they cannot be told apart (nettest's UDP WRONG PORT);
  - two UDP sockets to the same host and port share the first one's
    link: both send from its port, and what comes back arrives on it
    (nettest's UDP MULTI 3).

  Both tests skip there (`SKIP_UDP_PEER` in
  `demo/f256wifi/nettest_platform.p8`).
- No half-close (when the peer closes, the module closes too), no
  `listen()` yet (the module has `AT+CIPSERVER`).
- `init()` closes what an earlier program left open (`AT+CIPCLOSE=5`),
  after giving an `AT+CIPSEND` that still waits its bytes.
- How the module's replies were found to behave (the driver copes):
  `AT+CIPSEND`'s `OK` comes before its `> ` prompt, and after a link was
  reset by its peer the next one can answer `ERROR` and then the prompt
  anyway; a `+IPD` can come in the middle of a reply line (`SEND `, the
  data, `OK`); and after a close with data still coming, the module first
  sends us all it had received (its `OK` can take seconds, and its
  `id,CLOSED` and `OK` must not be taken for the next connection's).

`make run-f256wifi-nettest` runs the tests on the machine
([demos](demos.md)).

## MicroKernel: Foenix F256K and Jr.

**Not run on a machine yet** (written from the kernel's sources, built,
and run without a network in MAME, where a connection times out and a
name is not found, as they should).  p8c only, with p8p8's `f256`
library (`f256.poll()` and its `on_net` hook).

For the F256K and Jr. under the TinyCore MicroKernel, which has a small
TCP and UDP stack of its own (over SLIP, to the F256K's ESP8266 or a
serial line).  The F256K2's network chips are not the kernel's: its
W6100 and WizFi360 have drivers of their own (above).  Not the default: the
`*f256k.pgz` builds use it (`demo/f256k/socket_platform.p8`).

- `MAX_SEND` 128 bytes: what a kernel socket holds unacknowledged.
  `send()` takes what there is room for, often 0; `send_all()` waits.
  `MAX_RECV` 511 bytes, from a 512 byte ring per connection.  A UDP
  datagram: up to 228 bytes, each way.
- `socket_features.F256_SOCKETS` connections at once (4; 768 bytes each).
- Every packet that arrives is a kernel event.  The driver takes it in
  whenever the program calls the library or anything else that polls
  (`txt.waitkey`, `diskio`).  When a ring is full the packet is left
  unacknowledged and the peer sends it again (`drop` in `driver_stats()`).
- The kernel sends nothing again by itself: the driver sends a queue
  that is not acknowledged again every second (`resent`), and a SYN
  every two seconds until `timeout`.
- Names: the kernel has no resolver, so the driver asks a DNS server by
  UDP (`F256_DNS`; `F256_DNS_SERVER`, 8.8.8.8 when 0; `socket.fk_dns`
  set after `init()` overrides it).  A lookup uses one connection while
  it asks, and waits up to six seconds.
- `local_ip()` gives the address the kernel uses, which is fixed (the
  Wi-Fi module does DHCP for itself and translates).
- `listen()` / `accept()`: `EOPNOTSUPP` (the kernel's Accept is not
  written).  `bind()` is for UDP.
- When the peer closes, the kernel closes our side too: no half-close.
- Nothing says whether there is a network: `init()` always succeeds.
- The file log of nettest is off (`demo/f256`): the kernel cannot open a
  file to append to it.

`make build/nettestf256k.pgz` builds the tests; `/- nettestf256k` runs
them from the SD card.

## Feature switches

`src/socket_features.p8` holds the defaults as constants, so the code for
a switch that is off is left out of the program:

| Switch | Default | Effect |
|--------|---------|--------|
| `TRACK_SOCKETS` | `true` | [Socket tracking](#socket-tracking) (UCI only) |
| `BIG_READS` | `true` | `recv()` moves up to 1472 bytes instead of 892 (UCI only; 892 on firmware that refuses more).  Off: datagrams over 892 bytes are cut off (`EMSGSIZE`), and with `UCI_SMALL_REPLIES` off the driver's reply buffer is 580 bytes smaller |
| `UCI_SMALL_REPLIES` | `true` | The UCI driver's reply buffer is 256 bytes, for the firmware's short replies (the longest, IDENTIFY's, is 34): `recv()` reads TCP and UDP straight into the caller's buffer.  Off: 1476 bytes (896 without `BIG_READS`), for a program that calls `socket_uci_hw.read_socket()` with more than 252 bytes, as `demo/bigread.p8` does |
| `UDP` | `true` | `SOCK_DGRAM` sockets.  Off: `connect()` and `bind()` of one fail with `EOPNOTSUPP` and the UDP code is left out; with the Calypso driver so is its 1491 byte datagram buffer (for programs that use only TCP) |
| `ZIMODEM_SOCKETS` | `4` | Connections the [ZiModem driver](#zimodem-commander-x16-serial--wifi-card) can have open at once (`MAX_CONNECTIONS`), 1 to 4.  Each has a 512 byte receive ring in main memory: 2 saves 1 KB |
| `ZIMODEM_BASE` | `0` | The address of the [ZiModem](#zimodem-commander-x16-serial--wifi-card) card's UART, e.g. `$9F80` (IO4).  0: `init()` looks for the modem from `$9F60` up, and each UART without one costs 4.6 seconds.  A program that sets `socket_uart.base` itself overrides it |
| `ZIMODEM_SPEED` | `1` | The serial speed of the [ZiModem driver](#zimodem-commander-x16-serial--wifi-card): 0 115200, 1 230400, 2 460800, 3 921600 baud.  230400 has passed a 30 minute soak; 460800 and up are faster but lose a command reply now and then |
| `W6100_SOCKETS` | `4` | Connections the [W6100 driver](#w6100-foenixwildbits-f256k2) can have open at once, 1 to 7 |
| `WIZFI_SOCKETS` | `4` | Connections the [WizFi360 driver](#wizfi360-foenixwildbits-f256k2) can have open at once, 1 to 5 |
| `WIZFI_RING` | `2048` | The WizFi360 driver's receive ring of each connection (a power of 2): what may wait unread on a socket, as nothing holds the module back |
| `F256_SOCKETS` | `4` | Connections of the [MicroKernel driver](#microkernel-foenix-f256k-and-jr), 1 to 8 (768 bytes each) |
| `F256_DNS` | `true` | MicroKernel driver: host names in `connect()`, looked up by DNS over UDP |
| `F256_DNS_SERVER` | `0` | MicroKernel driver: the DNS server as a long (0: 8.8.8.8) |

To change one, copy `socket_features.p8` (keeping the block name and every
constant) into a directory of the program that comes before the library's
`src` in `-srcdirs`; the compiler uses the first one it finds.
