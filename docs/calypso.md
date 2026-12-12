# Calypso firmware: findings and suggested fixes

The socket library's Calypso driver was first run on an X16 with a Calypso
board on 2026-12-09.  `net.bin` on the X16 only passes each call's
zero page arguments to the board over SPI and copies the reply back, so
almost all network behavior is decided by the board's firmware
(`main/net.c` in [x16-esp-fw](https://codeberg.org/smrobtzz/x16-esp-fw)).
The findings below come from `demo/nettest.p8` on the hardware and from
reading that source.  Line references are to `main/net.c` and
`x16/net/net.asm` of the upstream tree as of that day.

What the driver does about each is in `src/socket_calypso.p8`'s header.
`net.bin` is loaded into RAM bank `socket_calypso_hw.netbank` (the top
bank unless the program picks one) and called with `JSRFAR`; see
[drivers](drivers.md#calypso-commander-x16).

## Firmware versions

The driver works with five firmwares.  The fixes went upstream as two
pull requests (2026-12-10): `net-bugfixes` and `net-fixes`, which is
`net-bugfixes` plus enhancements.  Upstream has a new maintainer since,
whose Release 9.3 has the bug fixes (merged from our reports) but not
the enhancements, and changes of its own.  Release 9.4 adds capability
bits to `net.bin`; `net-fixes-v2` is our enhancements rebased onto it,
with a capability bit of their own (`CAP_SET2`), and is merged upstream
(2026-12-11).  Bit 1 (`CAP_VERA_SD`) follows the `X_VERA_SD` build
option, which upstream now leaves off by default: with it on, an X16
with an older VERA FPGA did not answer the Calypso (a newer VERA
firmware fixes that).  The driver does not look at that bit.

| Firmware | What it has | `driver_info()` | nettest |
|---|---|---|---|
| Upstream (old) | bugs 1-8 | "calypso net.bin (old firmware)" | 18 pass, 4 fail (uploads, bug 3), 14 skip |
| Bug fixes (`net-bugfixes`) | bugs 1-5, 7, 8 fixed; UDP receive fixed; joins the strongest access point | "calypso net.bin (bug fixes only)" | 23 pass, 13 skip |
| Full (`net-fixes`) | the bug fixes, plus half-close (bug 6), UDP send, a `net_open` that fails at once and a `net_send` result code, `net_open` closing a slot still open; result codes and the UDP datagram format in `doc/usage/Network API.md` | "calypso net.bin" | 34 pass, 2 skip |
| Upstream Release 9.3 (new maintainer) | the bug fixes; `net_send` result 1 when not connected; the error bit (below); calls time out when the ESP does not answer; no half-close, no UDP send | "calypso net.bin (bug fixes only)" | 23 pass, 13 skip; 5 minute soak without a failure (2026-12-11) |
| Upstream Release 9.4 | 9.3 plus the capability bits (`$0001`, `$0003` with VERA SD) | "calypso net.bin caps $0001" | not run; taken as the bug fixes only |
| Upstream with the enhancements (`net-fixes-v2`, merged) | 9.4 plus the enhancements, `CAP_SET2`: `$0005`, `$0007` with VERA SD | "calypso net.bin caps $0005" | 34 pass, 2 skip on two X16s, 5 minute soaks without a failure (merged build, `$0005`, 2026-12-11); before the merge with VERA SD (`$0007`): 30 minute soak, 19527 cycles without a failure |

The skips: local ip and listen everywhere; half-close and the ten UDP
tests without the full firmware; bad host with the old firmware.

How `init()` tells them apart:

- **Capability bits** (Release 9.4 and later): the word at `$a0fe` of
  `net.bin` (`socket_calypso_hw.caps()`).  The firmware puts its own
  bits there as it sends `//:net.bin`.  Any bit means the bug fixes;
  `CAP_SET2` (`$0004`) means the enhancements as well (half-close, a
  failed `net_open` in the status at once, `net_open` closing a slot
  still open, UDP send).  Release 9.3 and older, and our older
  branches, read `$0000` there (checked against the `net.bin` of every
  branch), and get the two checks below.  `driver_info()` shows the
  word when there is one.
- The firmware serves `//:net.bin` from its own image (not the SD card),
  so `net.bin` always belongs to the flashed firmware.  Its bug 7 fix
  (`ldx #0` in `net_recv`'s page loop) marks every patched firmware.
  The loop moves from one `net.bin` to the next (`$a376` in ours,
  `$a4f3` in Release 9.3, whose `net.bin` is 2642 bytes against 1677),
  so `socket_calypso_hw.fixed()` finds it by its code: `lda recv_sz+1 /
  pha / ldx #n / ldy #0 / lda recv_sz+1` (`A5 06 48 A2 n A0 00 A5 06`),
  which occurs once in each (`net_send`'s loop differs in what comes
  before it).  Checked against the `net.bin` of every branch.
- A TCP `net_open` to address 0 fails at once (`res` 1) only with the
  full firmware; the bug fixes alone (ours and Release 9.3) take it,
  and `net_close` frees it.  The probe runs only on a patched firmware
  without capability bits.

Release 9.3 differences the driver handles:

- **An unknown host name** comes back as address 0.0.0.0 of type
  `IP_V4` with `res` 1 (ours: type 0).  The driver trusts `res` on any
  patched firmware; before, it connected to 0.0.0.0, which 9.3 does not
  refuse, and `connect()` timed out after 10 seconds.
- **Error status:** `SOCK_STAT_ERROR` (`$04`) comes with every error, so
  a reset reads `$24` and an aborted connection `$04` (0 before, so not
  seen).  The code in the top three bits is as before.  The driver
  takes `$04` or a code as an error (`SOCK_ERR_ANY`): a connection
  aborted while connecting now fails at once instead of after
  `connect_timeout`.
- **`net_send` returns 1 when not connected.**  The driver still asks
  for the connected bit first on this firmware, as on the bug fixes.
- **Timeouts:** `net.bin` calls give up after about 2.5 s if the ESP is
  not ready and 25 s without a reply, and return `res` 1.  The driver's
  own status read (`net_poll_safe`, bug 8) still waits for ever.

What the driver does with each:

| | Old | Bug fixes | Full |
|---|---|---|---|
| Host names | refused (`EOPNOTSUPP`, bug 1), unless `socket.allow_names_old_fw` | looked up; unknown: `EHOSTUNREACH` | as bug fixes |
| Dotted ip address | filled in, no lookup | as old | as old |
| `recv()` per call | 255 bytes (bug 7) | 1472 bytes | 1472 bytes |
| Long uploads | can lose data (bug 3) | whole | whole |
| `send()` | asks for the connected bit first | as old | the firmware's result code |
| After the peer's FIN | `send()` fails, `ENOTCONN` | as old | sends (half-close) |
| UDP | `EOPNOTSUPP` | `EOPNOTSUPP` (no UDP send) | yes |

**WiFi:** the upstream firmware joins the first access point it sees
with the SSID, now and then a weak one (about 3 boots in 16 with several
access points): every transfer was 5-17 times slower, and data was lost
now and then (soak timeouts).  The bug fixes make it join the strongest.

## Bugs

### 1. A host name that does not resolve crashes the board

`net_dns_found_cb()` copies the address with `*args->ip = *ip`.  When the
lookup fails, lwIP calls it with `ip == NULL`: the ESP32 crashes, and the
X16 waits in `net_gethostbyname` for a reply that never comes.  The board
needs a power cycle (it also drops off WiFi).  Seen with
`connect(fd, "nosuchhost.invalid", 80)`.

Also: when `dns_gethostbyname()` returns an error other than
`ERR_INPROGRESS` (`ERR_ARG`...), the result is not checked and `ip` is
copied uninitialized.

**Fix:** in the callback, record the failure (`ip == NULL`) instead of
dereferencing it, return an error from `net_gethostbyname()`, and handle
every `dns_gethostbyname()` result.

**Driver:** with the old firmware `connect()` looks up no names: a
dotted ip address works (the driver fills in the address itself, on
every firmware), a name fails with `EOPNOTSUPP`.  A program that knows
its names resolve can set `socket.allow_names_old_fw`.  nettest skips
"bad host" then.

### 2. The lookup's result code never reaches the X16

`NET_CMD_GETHOSTBYNAME` sets `data[0] = 18` (18 reply bytes, `data[1]` to
`data[18]`) and the result in `data[19]`, which is not sent.  The reply is
the 17 byte `struct net_ip` and one byte nobody set.

**Fix:** put the result in `data[18]`.  The X16 then finds it at `$15`,
after the address (`$04`-`$13`) and its type (`$14`), where `net_open`
expects them.

### 3. Sends are dropped when lwIP's send buffer is full

`net_send()` for TCP calls `tcp_write()`, only logs an error (`ERR_MEM`
when the 5744 byte send buffer is full) and reports the whole size as
sent.  An upload faster than the WiFi link loses data: nettest's 32 KB
upload arrived with its first wrong byte at 6024, another time at 12048.
`send()` returned at 393 KB/s.

**Fix:** take `MIN(size, tcp_sndbuf(pcb))`, and report what `tcp_write()`
took (0 when it failed or the buffer is full):

```c
case NET_SOCK_TCP: {
    uint16_t took = 0;

    LOCK_TCPIP_CORE();
    if ((s->status & SOCK_STAT_CONNECTED) != 0) {
        took = MIN(size, tcp_sndbuf(s->tcp_pcb));
        if (took > 0 && tcp_write(s->tcp_pcb, data, took, TCP_WRITE_FLAG_COPY) != ERR_OK)
            took = 0;
        if (took > 0)
            tcp_output(s->tcp_pcb);
    }
    UNLOCK_TCPIP_CORE();

    *size_out = took;
}
    return 0;
```

**Driver:** none needed after the fix (both patched firmwares):
`send()` returns `sent_sz`, and `send_all()` retries while `send()`
returns 0.  With the old firmware long uploads can lose data (nettest
"sink 8k", "bench up 32k" and the bidir tests fail).

### 4. A closed connection's callbacks stay on its slot

`net_close()` calls `tcp_close()` but leaves `tcp_arg()` and the
callbacks pointing at the `net_socket`.  When the slot is opened again
before the old connection is gone, the old connection's events change
the new one's status: the peer's FIN for the old connection
(`net_tcp_recv_fn` with `pb == NULL`) clears the new connection's
`SOCK_STAT_CONNECTED`, and `connect()` waits for ever.  nettest's
"reuse 20" (connect, command, close, 20 times) failed in its second
round that way.

**Fix:** in `net_close()`, `tcp_arg(pcb, NULL)` and clear the callbacks
before `tcp_close()`, and let the callbacks ignore a `NULL` arg.

**Driver:** `connect()` takes the four slots round robin, so a closed slot
rests while the others are used.

### 5. Connections that are not connected are never freed

`net_close()` calls `tcp_close()` only while `SOCK_STAT_CONNECTED` is set.
A connection the peer closed (FIN), or a connect still waiting (timed
out on the X16), keeps its lwIP pcb: one of `LWIP_MAX_ACTIVE_TCP` (16)
gone per such close.  After an error (`tcp_err`) lwIP has freed the pcb
already, which the firmware does not record either.

**Fix:** keep the pcb pointer valid (set it to `NULL` in the error
callback), and in `net_close()` always `tcp_close()` (or `tcp_abort()`
when that fails, or while connecting) a pcb that is still there.

### 6. No sending after the peer's FIN (half-close)

`net_tcp_recv_fn()` clears `SOCK_STAT_CONNECTED` on the peer's FIN, and
`net_send()` then drops data (and reports it as sent, see 3).  TCP allows
sending after the peer has closed its side.

**Fix:** a separate status bit for "the peer closed", with sends still
allowed until the connection is gone.

**Driver:** fixed in the full firmware only.  Without it `send()` asks
for the connected bit first and fails with `ENOTCONN`; nettest's
"half-close" skips, as on the Ultimate.

### 7. net.bin reads 255 bytes per 256 byte page

`net_recv` in `x16/net/net.asm` copies a reply larger than 255 bytes in
pages: `ldx #$ff` gives 255 bytes, then `inc net.recv.buf + 1` moves on by
256, so every page leaves a byte out.

**Fix:** `ldx #0` (256 bytes per pass).

**Driver:** `recv()` moves at most 255 bytes with the old `net.bin`,
`MAX_RECV` (1472) with either patched one.

### 8. net_poll reads without the handshake

Every command first reads the handshake byte (`Rd_BUF` address 0, see
`x16/common/spi.asm`) until the board is armed for a request (1) or has
a response ready (2).  `net_poll` reads the four status bytes (address
10) without it.  After a command the board re-arms its SPI slave
(`spi_ll_slave_reset()` in ESP-IDF's segment ISR, then the handshake
byte becomes 1); a register read in that window can return wrong
bytes.  Seen: right after `net_open`, "connected" for a connection still
in SYN_SENT.  The driver sent at once, `net_send` refused, the close
freed the connecting pcb, and lwIP answered the Mac's SYN-ACK with an
RST: about 1 connection in 1200-3600 lost.  Polling twice back to back
made the board lose data.

**Fix:** read the handshake byte until it is 1 (twice in a row), read
the status, and read the handshake byte again: not 1, start over.  Take
`spi_mutex` like the commands.  The byte only becomes 1 after the re-arm
is over (ESP-IDF calls the "receive ready" callback after the reset).

**Driver:** `socket_calypso_hw.net_poll_safe()` does that (with
`socket.SAFE_POLL`, the default).  Without it, `connect()` waits a jiffy
before its first poll and `recv()` asks again a jiffy later before it
ends a connection.  Soaks on a freshly powered board (10 min each, with
the second diagnostic image): bracketed poll 7160 cycles, jiffy waits
8795, no failure in either; the board's counters showed no status
register mismatch and no lost data.

A side effect of reading data first and polling after: the poll after
an empty `net_recv` often shows data that arrived in between (one
cycle in four in the soak).  The board's own counters show it holds
data during an empty read almost never (68 times in 390920, never
twice in a row): that is ordering, not a firmware fault.  `recv()`
says "try again" and the next call gets the data.

## Limits (not bugs)

- 4 sockets (`MAX_CONNECTIONS`), chosen by the caller.
- A refused connect shows as the `SOCK_ERR_RST` error bit (`$20`); the
  error bits are the top three of the status and are cleared only by the
  next open.  `SOCK_ERR_ABRT` is 0, so an aborted connection shows only as
  not connected.
- UDP (`NET_SOCK_UDP`, type 4): the old firmware and the bug fixes
  receive, but `net_send()` has no case for it.  The full firmware sends
  too; every
  datagram starts with a 19 byte header (the other side's address, its
  type, its port), and `net_open` binds the local port in arg0/arg1
  without saying which one it took for 0.
- DNS goes to 1.1.1.1, set in `net_init()`.

## nettest on the X16 (2026-12-09, 2026-12-10)

With the full firmware: 34 pass, 0 fail, 2 skip (local ip, listen).
10 minute soaks: no failures with either patched firmware on a strong
access point (full 7303 and 7413 cycles, bug fixes 7457).
"bad host" fails at once with `EHOSTUNREACH`, "half-close" sends 500
bytes after the server's FIN, all ten UDP tests pass, "bench up 32k"
arrives whole.

With the old firmware nettest runs to the end: 18 pass, 4 fail (the
uploads, bug 3), 14 skip (local ip, half-close, bad host, listen and the
ten UDP tests); the board does not lock up.  Its file log (`socket.txt`, `caly download
socket.txt`) has each test's name before it runs, every connect and
close, and the four slots' status after each test (`hw 0:2/0 ...`:
slot, status bits, our fd).
