# NETZI.BIN: the Calypso API on the ZiModem card

`NETZI.BIN` implements Calypso's network API (`net.bin`, see
[x16-esp-fw](https://codeberg.org/smrobtzz/x16-esp-fw),
`doc/usage/Network API.md`) for the Commander X16 serial / WiFi card,
whose ESP32 runs ZiModem.  With it:

- the socket library's Calypso driver (`socket_calypso`) runs on either
  card, so one build of a program works on both, and the card is chosen
  when the program runs;
- any program written for Calypso's `net.bin`, in any language (Prog8,
  C, assembly), gets several TCP connections on the ZiModem card.

Status: nettest passes on an X16 with the card (ZiModem v4.0.2,
2026-12-16), see [A/B test](#ab-test).  The `socket_zimodem` driver
stays as it is, so the two can be compared on the same card.

## Using it

`make build/NETZI.BIN` builds it (part of `make`); a build is in
`bin/NETZI.BIN` ([bin/README.md](../bin/README.md)).  Copy it to the SD
card's root directory as `NETZI.BIN`.  The Calypso driver's `init()`
loads `//:net.bin` and, if there is none (no Calypso), `//:netzi.bin`.
On an X16 with both cards, a `NET.CFG` in the root directory whose
first word is `NETZI.BIN` picks the ZiModem card for every program, or
a program sets `socket_calypso_hw.netfile =
socket_calypso_hw.netfile_zimodem` before `init()` (see
[drivers](drivers.md#calypso-commander-x16)).  Other programs can follow
the same convention: `NET.CFG`'s first word, else `NET.BIN`.

`NET.CFG` can also name the card's UART after the file name:
`NETZI.BIN $9F80` (hex, upper or lower case).  The driver puts it at
`$A0F0` before the first call, and NETZI.BIN tries that UART first.  A
program can set `socket_calypso_hw.uart_addr` instead (it wins over
`NET.CFG`).

Another program loads it like Calypso's: into any RAM bank at `$A000`,
calls through the jump table with that bank selected.  It looks for the
modem the first time it is called, so the first call can take a while.
`net_init` ($A015) tells whether it found one.  The search:

1. the UART at `$A0F0`-`$A0F1`, if the loader put one there, at every
   speed;
2. every UART from `$9F60` to `$9FF8` at 115200 and 230400 baud, where
   NETZI.BIN and the `socket_zimodem` driver leave the modem: about 0.4 s
   for a UART without the modem;
3. every UART at every speed: about 4.6 s for a UART without the modem.

On an X16 with four UARTs and the modem on the third (`$9F80`):
11.1 s before the quick search (2026-12-16), 2.7 s with it, 1.85 s with
`$9F80` in `NET.CFG`, 7.3 s with a wrong UART there.

## The file

| Address | What |
|---|---|
| `$A000`-`$A014` | the Calypso jump table: `net_open`, `net_close`, `net_send`, `net_recv`, `net_poll`, `net_gethostbyname`, `net_caps` |
| `$A015` | `net_init` (proposed): res (`$04`) 0 when the modem is ready, 1 when there is none; looks again if the first call did not find one |
| `$A018` | `net_info` (proposed): `$04`-`$05` the address (in this bank) of the modem's identification and speed, ASCII: "Zimodem ESP32 Firmware v4.0.2 230400" |
| `$A0A0`-`$A0EF` | the library's command buffer (no room for it there) |
| `$A0F0`-`$A0F1` | the modem's UART (proposed, `FEAT_UART_ADDR`): put there by the loader before the first call, 0 (as in the file) to look for it |
| `$A0F4`-`$A0FD` | the description (proposed, see [drivers](drivers.md#calypso-commander-x16)): layout 1, 4 sockets, `ZIMO`, socket features `$00184E37` |
| `$A0FE`-`$A0FF` | capability bits `$0001` |
| `$A100`- | the Prog8 library (`netzi/netzi.p8`): its own jump table, code, variables, the packet slots; ends at `$BF99` (102 bytes left in the bank; prog8c's build ends at `$BFFF`, none left) |

Sources: `netzi/netzi_front.asm` (the first page, 64tass),
`netzi/netzi.p8` (the API on ZiModem, adapted from
`src/socket_zimodem.p8`), `netzi/netzi_uart.p8` (a copy of
`src/cx16/socket_uart_platform.p8` that keeps no variable in zero
page, as a library must not).  The first page calls the library's
`start()` the first time any entry is called, keeping the arguments
(`$02`-`$18`) on the stack around it.

Zero page: a call changes only `$02`-`$21` (`cx16.r0`-`r15`, where the
arguments and results are, free for the callee as in the X16's
conventions).  The library itself also uses Prog8's scratch registers,
`$22`-`$23` and `$7a`-`$7f`, which another program may have its own
variables in (cc65 keeps its stack pointer at `$22`): the first page
swaps them out and back around every call.  The library has no zero
page variables of its own, so `%zpreserved`/`%zpallowed` are not
needed in a program that uses it.

Socket features: `SOCK_ERROR`, `TCP_SEND`, `POLL_SYNC`, `OPEN_STATUS`,
`REOPEN`, `ERR_NOHOST`, `INFO`, `INIT`, `TCP`, `SEND_STATUS`, `UART_ADDR`.  Not: UDP, half-close,
raw, listen, local address.

## How the API maps onto ZiModem

ZiModem's command mode, as `socket_zimodem` uses it
([serial design](serial-design.md)): several connections, packets pulled
one at a time with an XON (`ATF3`).

| Call | ZiModem |
|---|---|
| `net_gethostbyname` | Keeps the name (4 of them, round robin, up to 63 characters) and returns a stand-in address, `240.0.0.n`: ZiModem looks names up only as it connects |
| `net_open` | `ATC"host:port"`, the name or the dotted address; waits for `CONNECT n` or `NO ANSWER`, so the first `net_poll` tells.  A failed open: res 0, and the socket's status `$24` (refused), `$64` (a name that did not resolve, proposed code 3), `$E4` (no answer from the modem).  An open socket is closed first |
| `net_send` | `ATCn` (when another connection is current), `ATTn` and the bytes, at most 256 per call; res 1 and the status `$24` when the connection is gone |
| `net_recv` | What waits in the socket's packet slots, after one XON when it has none |
| `net_poll` | The four status bytes: 1 data waiting, 2 connected; pulls a packet first when no socket has data waiting, at most once a jiffy |
| `net_close` | `ATHn` |

The peer's close (`NO CARRIER n`) clears the connected bit; data still
waiting can be read.  No half-close: a send after it fails.

Interrupts stay on in every call except while a packet is read (as in
`socket_zimodem`): the calls wait on the jiffy clock.  The Calypso driver
leaves them on around calls into an implementation that is not
Calypso's own (and calls its `net_poll`, not the board's SPI handshake).

Received packets wait in 8 slots of 128 bytes, shared by the sockets:
an XON needs one free slot.  ZiModem sends the next packet of whichever
connection it likes (round robin), so a socket left unread holds the
others up only when its packets fill every slot (about 1 KB).  The
first version had a 256 byte ring per socket, and nettest's "multi"
(three sockets with 300 bytes each waiting) stuck.  `socket_zimodem` has
a 512 byte ring per socket; the bank has no room for that.

The speed is fixed at 230400.

## A/B test

On an X16 with the card (ZiModem v4.0.2, 230400 baud) and a Calypso,
2026-12-16, against `tools/nettestd.py` (see [demos](demos.md)):
`build/nettestcx16.prg` (the Calypso driver, `NET.CFG` naming
`NETZI.BIN`) and `build/nettestcx16zi.prg` (`socket_zimodem`).

| | `NETZI.BIN` | `socket_zimodem` |
|---|---|---|
| nettest | 24 pass, 13 skip | 25 pass, 12 skip |
| skips | UDP (10), half-close, listen, local ip | UDP (10), half-close, listen |
| bench down 32k | 11.8 KB/s | 10.8 KB/s |
| bench up 32k | 13.8 KB/s (first version 12.5) | 14.4 KB/s |
| bench both ways 16k | 10.9 KB/s | 10.8 KB/s |
| 10 minute soak | 6631 cycles, 0 failures | 7003 cycles, 0 failures |

Uploads: at first the Calypso driver asked for the socket's status
before each send (the old Calypso firmware drops a send on a closed
connection and calls it sent), which cost `NETZI.BIN` an XON round trip
per 256 bytes; with `FEAT_SEND_STATUS` it trusts `net_send`'s res
instead.  The bytes go to the UART 16 at a time (its FIFO) rather than
one per wait.  What is left is mostly the modem's: an `ATTn` and its
`OK` per 256 bytes.  The local ip has no call in
the Calypso API (`FEAT_LOCAL_ADDR` is proposed).

Found on the way: the first version stuck in "multi" (256 byte rings,
see above) and failed one connect in 256 in the soak (the connect after
a connection id's low byte clashed with an open connection's sent `ATH`
again instead of `ATC`).
