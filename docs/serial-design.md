# Design: serial network drivers (ZiModem)

Status: proposal (2026-12-10), protocol checked on the card (see [Seen
on the card](#seen-on-the-card-2026-12-10-demoziprobep8)).  Built so far: the X16 UART layer
(`src/cx16/socket_uart_platform.p8`) and the probe program
(`demo/ziprobe.p8`, see [First experiments](#first-experiments)).  The protocol facts below
come from reading ZiModem's README and source (`bozimmerman/Zimodem`,
master, version 4.0.3) and `retrodores/x16net`; the ones marked
**unverified** must be checked on the hardware before the driver relies on
them (see [First experiments](#first-experiments)).

## Goal

A second X16 driver, for the official serial / WiFi card (a TL16C2550
dual UART: port 1 at `$9FE0` wired to an ESP32 running ZiModem, port 2 at
`$9FE8` a 9 pin RS-232 port), that:

- offers the same `socket` API as the UCI and Calypso drivers, with
  several TCP sockets at once, so nettest, soak and nk run on it unchanged;
- works with p8p8 overlays and xmem (no fixed RAM bank, nothing that an
  overlay or xmem can overwrite);
- splits the serial port from the protocol, so the same ZiModem layer can
  later drive a SwiftLink-style WiFi modem on the C64 / C128 (also
  ZiModem) behind a 6551 ACIA.

## What ZiModem offers

Command mode carries several connections at once:

| What | Command | Notes |
|---|---|---|
| open TCP, stay in command mode | `ATC"host:port"` | replies `CONNECT n` (n: the new id, counting up); it becomes the current one; DNS is done inside |
| select a connection | `ATCn` | `ERROR` if there is no id n |
| list connections | `ATC0` | `CONNECTED id host:port`, `LISTENING id *:port`, ... |
| send | `ATTn` then n raw bytes | on the current connection; `OK` after |
| close one / all | `ATHn` / `ATH` | listeners stay |
| listen (TCP) | `ATAn` (port n) | `RING`, then `ATA` answers; `ATNn` closes it |
| reset sockets | `ATZ` | keeps WiFi and baud |
| own address | `ATI2` | |

Received data arrives in command mode as packets: a header
`[ id size crc8 ]` and an end of line, then `size` raw bytes (`S45=0`;
`S45=3` drops the crc8).  `S40` sets the largest packet (default 127).
`ATLn` sends connection n's last packet again (after a crc8 mismatch).

Flow control in command mode (`ATFn`): 0 RTS/CTS, 1 XON/XOFF, 2 XON/XOFF
with an automatic XOFF after each packet, 3 like 2 but starting in XOFF,
so **one XON from the host fetches one packet**.

Not there: UDP (none at all), a DNS-only call, a half-close (shutdown of
the sending side).

### Seen on the card (2026-12-10, `demo/ziprobe.p8`)

ZiModem v4.0.2, the X16 build (`ATI5` starts with `X16:`), 115200 baud.
A card's address is set by a DIP switch and an X16 may have several: the scan
on this machine found UARTs at `$9F60`, `$9F68`, `$9F80` and `$9F88`,
and only `$9F80` answered `AT` with `OK`, so that is the modem.

- **Packets start switched off.**  The X16 build holds them back until
  `AT&K3` (RTS/CTS and packets on) or an XON; `ATF0` alone does not let
  them go.  `init()` must send `AT&K3` (or `ATF3` and XONs).
- **The packet:** `[ id size crc8 ]` CR LF, then exactly `size` raw bytes
  (at most `S40`, 127).  All 256 byte values arrive unchanged, CR, LF,
  XON and XOFF too.
- **Peer closed:** once its data is out, an unsolicited
  `NO CARRIER n` line.  `ATC0` then lists it as `NO CARRIER n host:port`
  until `ATHn` removes it.
- **Pull mode (`ATF3`) works:** nothing until an XON; each XON gives
  exactly one packet, or the `NO CARRIER n` line, or, with nothing
  waiting, an empty packet `[ id 0 0 ]`: a clear "nothing" answer.
  But the ESP32 leaves its RTS (our CTS) off in this mode, so the UART's
  automatic CTS must be off or the X16 cannot send at all.  Nothing holds
  the ESP32 back then: the driver must read a whole packet (about 140
  bytes) in one go, as the UART's FIFO holds 16.  No overruns in the
  tests so far; the soak will tell.
- **`ATTn` is binary safe** (256 values echoed back in order, in both
  modes), and 600 bytes in one `ATTn` went through.
- **Connection ids count on** across connections and `ATZ` (`CONNECT
  277`), and `ATCn` / `ATHn` take the whole id, but a packet header
  carries only its low byte (`[ 21 ...]`).  The driver matches packets on
  the low byte and connects anew when a new id's low byte is that of a
  connection still open (a long-lived one, 256 connections older).
  The ids count on until the ESP32 restarts, past 65535 (a 60 minute
  soak makes about 41000 connections): the drivers keep each id as the
  text the modem sent.  When they kept a 16 bit id, `ATHn` past 65535
  named no connection, its `ERROR` was taken for "closed already", and
  after about 14 such connections left open the modem refused every
  connect (2026-12-17).
- **`ATC` fails with `NO ANSWER`** both for a name that does not resolve
  and for a refused connection: the driver gives `EHOSTUNREACH` for a
  name, `ECONNREFUSED` for a dotted ip.
- **`ATTn` to a connection that is gone answers `ERROR` before it reads
  the n bytes**, which then reach the command line as if typed.  The
  driver waits about 3 ms for that `ERROR` before sending the bytes, and
  gets back in step (`^C`, `AT` until `OK`) if a send still fails.
- **An `ATTn` that gets fewer than n bytes waits for the rest** for 60 s
  after the last byte, and takes everything sent meanwhile as data, `AT`
  and `^C` too (the firmware's serial timeout); then it answers `ERROR`.
  That happens when the UART stalls during a send, or a program stops
  in the middle of one.  So to get back in step, and before looking for
  the modem at 115200 and up, the drivers first send 256 NULs (as many
  as the largest `ATTn`, about 11 ms at 230400): they complete the
  `ATTn`, whose `OK` or `ERROR` is thrown away, and the command line
  ignores the rest.  The connection the NULs went to is hung up (`ATHn`).
  Tested with `ATT200` and 10 bytes: `AT` answered after 20 jiffies
  instead of up to 60 s, and a new program found the modem in its usual
  time (2026-12-17).
- **The driver (2026-12-10):** nettest 24 pass, 0 fail, 12 skip (UDP,
  half-close, listen); about 8 KB/s each way at 115200 baud; a 10 minute
  soak 5856 cycles without a failure, overrun or resync.
- **`ATB<rate>` switches the speed before it answers**: the `OK` comes
  at the new speed (`demo/zibaud.p8`).  The modem keeps it until it is
  switched off, so the driver looks for the modem at every speed.
- **Speeds (2026-12-11)**, `socket_features.ZIMODEM_SPEED`: the XON and
  its whole answer are read by one assembly routine with interrupts off
  (the X16's interrupt outlasts the 16 byte FIFO above 115200).  nettest
  passes at all four; download levels off at about 13 KB/s (a round trip
  per 127 byte packet), upload reaches 26 KB/s at 921600.  10 minute
  soak: 460800 1 failure in 8175 cycles, 921600 2 in 8513, each a
  command reply (`ATH`, `ATT`) that did not come, no overrun; 230400
  (7333 cycles) and 115200 (5687) none.  The default is 230400.
- **Finding the modem:** `init()` tries AT at every speed from 300 to
  921600 (the likeliest first), sets the modem up at 115200, then asks
  for the speed of `ZIMODEM_SPEED`.  It never writes it (`AT&W`): the
  power-on speed stays the owner's.  Tested from 300, 2400 and 921600.
  A UART with no modem costs about 4 seconds.
- **RTS/CTS mode (`AT&K3`):** packets and `NO CARRIER` lines come
  whenever there is data, also between a command and its reply (seen:
  `OK`, a packet, then `CONNECT 6`).

A Prog8 trap found on the way: `"\n"` is encoded as CR (13) even in an
`iso:` string; write a line feed as `\x0a`.

The other mode, `ATD"host:port"`, is one connection in stream mode: raw
bytes both ways, `+++` (or DTR, with `S63`) to leave.  That is what
x16net does (one socket, no framing, DCD for the connection state).

## The card

From Texelec's store page (the only documentation of the card) and the
TL16C2550 datasheet (TI SLWS161E):

- Two UARTs of a TL16C2550, 16550 compatible with a 16 byte FIFO, on a
  14.7456 MHz crystal: the divisor is 921600 / baud (96 for 9600, 3072
  for 300), 921600 the highest speed.  Port 1 is the ESP32 (ZiModem,
  115200 with RTS/CTS out of the box), port 2 (8 bytes on) a 9 pin
  RS-232 port with all the handshake lines.
- The address is set by a DIP switch, one of ten I/O ranges: IO7 low
  (`$9FE0`-`$9FEF`) by default; the maker suggests IO7 high (`$9FF0`)
  for a second card.  But the X16's memory map ("X16 Reference - 08 -
  Memory Map") recommends IO7 for cartridges that need MMIO, and that
  expansion cards take it last: so we set the card to another range
  (IO4, `$9F80`, on the test machine).  The driver searches every range.  The I/O area runs at 2 MHz, fast enough for the
  UART at its top speed.
- A jumper sends the card's interrupt to IRQ (default) or NMI.  Cards
  sold before October 2024 have a fault there (and in the riser of the
  Lazer3D case), and Texelec replaces them free of charge.  The driver
  polls and does not use the line.
- **Option pin A** (OPA, from the UART to the ESP32): low forces ZiModem
  back to command mode while it is connected (stream mode), high lets
  it be; ROMTERM sets it high.  Option pin B is wired but unused.  OPA
  is the UART's OP output for port 1, set by MCR bit 3 (OUT2): bit 3 on
  pulls OPA low and also lets the INT output drive the interrupt line,
  bit 3 off leaves OPA high and INT in its high-impedance state
  (datasheet, MCR).  The driver's MCR values (`$27`, `$03`) have bit 3
  off, so OPA stays high.  For stream mode (phase 5) OPA is a way back
  to command mode without `+++` and its guard times: set bit 3 with the
  UART's interrupts still off in IER.

## Layers

```
socket (API, socket_base.p8)
  └─ socket_zimodem.p8        ZiModem command-mode driver: sockets, packets
       └─ socket_uart         byte transport: init, can_read, get, put
            ├─ cx16: TL16C2550, polled, auto RTS/CTS     (socket_uart_platform.p8)
            └─ c64/c128: 6551 (SwiftLink), NMI + ring buffer   (later)
```

Following the repository rules: the portable driver in
`src/socket_zimodem.p8` (block `socket`, merged like the others), the UART
in `src/<target>/socket_uart_platform.p8` (block `socket_uart`).

### socket_uart

The smallest interface a ZiModem driver needs, so the protocol layer never
touches registers:

```prog8
socket_uart {
    uword base                          ; the UART in use; 0: find one
    sub find(uword from) -> uword       ; the next UART at or after from
    sub init(uword addr, uword divisor) -> bool
    sub can_read() -> bool
    sub get() -> ubyte                  ; only after can_read()
    sub put(ubyte b)                    ; waits for room (gives up after 1 s)
    sub auto_flow(bool on)              ; automatic RTS/CTS on or off
    sub cts() -> bool
}
```

- **X16:** polled.  The TL16C2550 has a 16 byte FIFO and automatic
  RTS/CTS (`MCR = $27`, as `serial.p8` and x16net set it), so the ESP32
  stops sending when the FIFO fills and no byte is lost without an
  interrupt.  The driver uses `base` if the program set it; otherwise
  `find()` lists the UARTs (`$9F60`-`$9FF8` in steps of 8, without the
  emulator's `$9FB0`-`$9FBF`) and the first that answers `AT` with `OK`
  is the modem.  Detection as in Prog8's `serial.detect_uarts()` (IER high
  nybble and MCR bits 6-7 always read 0).  Note `serial.p8`'s remark on
  `sta (zp),y` dummy reads: register 0 must be written without an index.
- **C64 / C128 (later):** the 6551 has a one byte receive register and no
  automatic flow control, so above 2400 baud it needs an NMI handler and
  a ring buffer (256 bytes, main memory), and RTS by hand.  `can_read()`
  and `get()` then read the ring.  The handler must live in main memory,
  never in an overlay.

### socket_zimodem

- **init():** find the UART, set the baud, send `^C`, then one setup line:
  echo and verbose result codes off (`E0V0`, or `V1` while the parser is
  young), `S45=0`, `S40=` the packet size, `F3`, `ATZ` to drop sockets a
  previous program left open (the same job `TRACK_SOCKETS` does on UCI).
  `driver_info()` from `ATI` (version).
- **Pull model (`ATF3`):** the modem sends nothing until the driver sends
  XON, then one packet.  Command replies never mix with data, and the
  driver never has to take more than it has room for.  This is the main
  design choice; without it every command reply could have a packet
  inside it.  It stays only if it holds up in testing (the probe's
  experiment 6, then soak); the fallback is RTS/CTS (`ATF0`) with the
  driver parsing packets wherever they come.
- **Receive buffers:** packets for several connections arrive in one
  stream, so a `recv(fd)` that pulls a packet for another socket must
  keep it.  One buffer per connection of one packet (`S40`, e.g. 256
  bytes; `MAX_CONNECTIONS` 4 gives 1 KB) in main memory.  The driver asks
  for a packet only when the buffer it could land in is free; while one
  socket's buffer is full and unread, the others wait (head of line
  blocking, but nothing is lost).
- **send():** `ATCn`, `ATTn` with at most `MAX_SEND` bytes, the bytes,
  wait for `OK`.  The selected connection is remembered so `ATCn` is
  skipped when it is already current.
- **connect():** `ATC"host:port"`, parse the new id.  No dotted-ip
  shortcut is needed: ZiModem resolves inside the connect.
- **Peer closed:** if there is no unsolicited notice, `recv()` with an
  empty buffer polls `ATC0` now and then (rate limited) to see the
  connection gone.  `recv()` then returns 0 (EOF) as the other drivers do.
- **UDP:** `EOPNOTSUPP` (and `socket_features.UDP` folds the code anyway).
- **listen / accept:** `ATAn`; `RING` / `CONNECT` show the new id.  Phase 2.
- **crc8:** check it (Dallas/Maxim CRC-8, a 256 byte table or a bit loop)
  and on a mismatch ask again with `ATLn`.  `S45=3` turns it off if the
  link proves clean and speed matters.

## Overlays and xmem

The design keeps everything in main memory, which is what makes it safe:

- no RAM bank is used (unlike Calypso's `net.bin` and `netbank`), so
  neither overlays (overlay n is RAM bank n at `$A000`) nor xmem can
  overwrite the driver;
- the receive buffers and the C64 ring buffer are `memory()` slabs in main
  memory, so the copy to the caller's buffer works even when the caller's
  buffer is in the `$A000` window of an overlay or xmem bank;
- the driver's own code may go into an overlay like the other drivers
  (`%overlay n, socket`); only the C64 NMI handler and its ring buffer
  must stay out of overlays.

## Two drivers in one X16

The library has one driver per program (the `socket` block is merged from
the driver module), so a program cannot use Calypso and ZiModem sockets at
once.  For development that is not needed: the raw layers are separate
blocks.  With the serial card in the X16 that has the Calypso:

- test the ZiModem driver as `socket`, and send the debug log over the
  Calypso through `socket_calypso_hw` directly (open, send, close: a
  small logger, no `socket` block), or
- the other way round: test Calypso as `socket` and log over port 2
  (RS-232) or a ZiModem stream connection through `socket_uart`.

Driver choice at build time: the X16's `socket_platform.p8` imports
`socket_calypso`; a second directory (`src/cx16zi/socket_platform.p8`
importing `socket_zimodem`), put before `src/cx16` in `-srcdirs`, selects
ZiModem without touching programs.  `make DRIVER=zimodem` can do that.

## Speed to expect

115200 baud is about 11 KB/s each way at best, less the packet headers and
the XON per packet; the card's UART can go to 921600 (divisor 1), if the
ESP32 side and the cable keep up.  The Calypso does about 390 KB/s.  The
tests' timeouts are generous enough for that, but the benchmarks will look
very different.

## First experiments

`demo/ziprobe.p8` (`build/ziprobecx16.prg`) runs these against
`tools/nettestd.py` and records every byte the modem sends back, with
timings, on the screen and in `ziprobe.txt` on the SD card; then it is a
small terminal for trying more by hand.  What it should settle:

1. `ATI`: which ZiModem version the card runs (the X16 build in master is
   a compile-time option; the shipped card may be older).
2. `ATC"host:port"` in command mode: the exact reply and the new id.
3. With `S45=0` and `ATF3`: the exact header bytes, whether one XON gives
   exactly one packet, and what happens with no data waiting.
4. Peer closes while in command mode: is anything sent?  What does `ATC0`
   show for it?
5. `ATTn`: the largest n, and whether `OK` can come before the bytes are
   on the network.
6. The highest baud that is clean with RTS/CTS.

## Phases

1. `socket_uart` for the X16 and the experiments above (a demo program).
2. `socket_zimodem`: TCP connect, send, recv, close; nettest's TCP tests.
3. listen / accept, stats, soak.
4. C64 / C128: the 6551 `socket_uart` with NMI, tested on a SwiftLink
   style modem with ZiModem.
5. Stream mode as a feature switch (`socket_features.ZIMODEM_STREAM`):
   one socket over `ATD`, raw bytes, the connection state from DCD (as
   x16net does), back to command mode by OPA (see [the card](#the-card)).  For ZiModem-style modems whose command-mode packets
   misbehave, and plain Hayes modems.  With it on, `MAX_CONNECTIONS` is
   1 and the packet code is left out.

## References

- Texelec's store page for the X16 serial card: address, jumpers, option
  pins, the crystal
- X16 memory map (IO7 for cartridges):
  <https://github.com/X16Community/x16-docs/blob/master/X16%20Reference%20-%2008%20-%20Memory%20Map.md>
- TL16C2550 datasheet: <https://www.ti.com/lit/ds/symlink/tl16c2550.pdf>
  (SLWS161E)
- ZiModem: <https://github.com/bozimmerman/Zimodem> (`README`, `zimodem/zcommand.ino`)
- x16net (Brett): <https://github.com/retrodores/x16net>, MIT; one stream
  over `ATD`, its own ABI at `$8000`, and an adapter for Calypso `net.bin`
- Prog8's `cx16/serial.p8`: UART detection and ZiModem file download
