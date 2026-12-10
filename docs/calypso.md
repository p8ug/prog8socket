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

**Status (2026-12-09):** all seven are fixed in a patched firmware (not
yet upstream), which also adds UDP send and puts the result codes and the
UDP datagram format in `doc/usage/Network API.md`.  The driver tells it
from the old one by the patched byte of bug 7 in `net.bin` (`$a377` is 0)
and only then uses the fixes; the workarounds below stay for the old
firmware.  With it nettest passes 34, skips 2 (local ip, listen).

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

**Driver:** none possible; names must resolve.  nettest skips "bad host"
on the X16 (`demo/cx16/nettest_platform.p8`).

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

**Driver:** none needed after the fix: `send()` returns `sent_sz`, and
`send_all()` retries while `send()` returns 0.  Until then long uploads
can lose data (nettest "bench up 32k" fails).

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

**Driver:** `send()` asks for the connected bit first and fails with
`ENOTCONN`; nettest's "half-close" skips, as on the Ultimate.

### 7. net.bin reads 255 bytes per 256 byte page

`net_recv` in `x16/net/net.asm` copies a reply larger than 255 bytes in
pages: `ldx #$ff` gives 255 bytes, then `inc net.recv.buf + 1` moves on by
256, so every page leaves a byte out.

**Fix:** `ldx #0` (256 bytes per pass).

**Driver:** `recv()` moves at most 255 bytes with the old `net.bin`,
`MAX_RECV` (1472) with the fixed one.

### Status polls right after a command

`net_poll` reads the status bytes from the SPI shared registers without
the handshake commands use.  A poll right after another net.bin call
(while the board re-arms its SPI transfer) can read wrong bytes: right
after `net_open` it read "connected" for a connection still in
SYN_SENT.  More polls there made it worse (the board lost data).

**Driver:** `connect()` waits a jiffy before its first poll; `recv()`
asks again a jiffy later before it ends a connection on a "not
connected" status.

The status can also say data is waiting while `net_recv` returns
nothing, for hundreds of calls in a row; `recv()` then keeps saying
"try again" until the data comes.

## Limits (not bugs)

- 4 sockets (`MAX_CONNECTIONS`), chosen by the caller.
- A refused connect shows as the `SOCK_ERR_RST` error bit (`$20`); the
  error bits are the top three of the status and are cleared only by the
  next open.  `SOCK_ERR_ABRT` is 0, so an aborted connection shows only as
  not connected.
- UDP (`NET_SOCK_UDP`, type 4): the old firmware receives, but
  `net_send()` has no case for it.  The fixed firmware sends too; every
  datagram starts with a 19 byte header (the other side's address, its
  type, its port), and `net_open` binds the local port in arg0/arg1
  without saying which one it took for 0.
- DNS goes to 1.1.1.1, set in `net_init()`.

## nettest on the X16 (2026-12-09)

With the fixed firmware: 34 pass, 0 fail, 2 skip (local ip, listen).
"bad host" fails at once with `EHOSTUNREACH`, "half-close" sends 500
bytes after the server's FIN, all ten UDP tests pass, "bench up 32k"
arrives whole.

Before, with the old firmware:

With the driver's changes, nettest runs to the end: 21 pass, 1 fail
("bench up 32k", bug 3), 14 skip (local ip, half-close, bad host, listen
and the ten UDP tests).  Its file log (`socket.txt`, `caly download
socket.txt`) has each test's name before it runs, every connect and
close, and the four slots' status after each test (`hw 0:2/0 ...`:
slot, status bits, our fd).
