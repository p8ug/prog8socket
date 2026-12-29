# API reference

Everything is in the `socket` namespace.  A program imports
`socket_platform`, which brings in the driver for the target; the portable
part (`src/socket_base.p8`) is merged into the same block, so there is one
namespace whatever the driver.

## Conventions

| Name | Meaning |
|------|---------|
| `fd` | a socket number from `create()`, `0` to `MAX_SOCKETS - 1` (8 sockets) |
| `INVALID_SOCKET` (`$ff`) | returned by `create()` and `accept()` on failure |
| `SOCKET_ERROR` (`$ffff`) | returned by the `uword` functions on failure |
| `errno` | why the last call failed; `strerror(errno)` is the text |
| `timeout` | jiffies (1/60 s) the waiting helpers wait without progress; default `5 * 60` |
| `cia1_icr` | C64, the Meatloaf driver: CIA 1's interrupt flags (`$DC0D`) that the driver read, ORed in.  Its routine at `CINV` reads the register before the program's: a program's interrupt routine that looks at `$DC0D` for which interrupt came looks here instead, and clears what it handled ([drivers](drivers.md#meatloaf-c64-iec-bus)) |
| `cia2_icr` | C64: CIA 2's interrupt flags (`$DD0D`) that the program's own interrupt routine read, ORed in; the WiC64 driver's handshake is one of them ([drivers](drivers.md#wic64-c64-user-port)) |
| `jiffies() -> uword` | The clock of the timeouts: the KERNAL's jiffy clock, on the MEGA65 a count of frames (its KERNAL has no jiffy clock) |
| `MAX_CONNECTIONS` | connections the hardware can have open at once (at most `MAX_SOCKETS`): 8 on the Ultimate, 4 on the Calypso |
| `MAX_SEND`, `MAX_RECV` | the most one `send()` / `recv()` moves (driver dependent, see [drivers](drivers.md)).  A buffer passed to `recv()` with size `MAX_RECV` must hold `MAX_RECV` bytes: size buffers with it, e.g. `memory("rxbuf", socket.MAX_RECV, 0)` |

## Setting up

| Subroutine | Description |
|------------|-------------|
| `init() -> bool` | Find (and on the X16 load) the network hardware.  `ENODEV` if there is none. |
| `create(type) -> fd` | A new socket: `SOCK_STREAM` (TCP) or `SOCK_DGRAM` (UDP). |
| `bind(fd, port) -> bool` | UDP: use this local port (before `connect()`; 0 = any).  The port used is in `sock_port[fd]` after `connect()`. |
| `connect(fd, host, port) -> bool` | `host` is a name or a dotted IP string. |
| `close(fd) -> bool` | Close and always free the fd; false if the hardware reported an error. |
| `close_all()` | Close every socket.  Use `defer socket.close_all()` after `init()`. |
| `listen(fd, port) -> bool` | TCP server side, where the driver has it (`EOPNOTSUPP` otherwise). |
| `accept(fd) -> fd` | Never waits: `EWOULDBLOCK` until a client has connected. |
| `set_option(fd, opt, on) -> bool` | Turn an `SO_*` option on or off, before or after `connect()`; `sock_opts[fd]` holds the ones in effect.  False with `EOPNOTSUPP` when the driver has not got it, so a program can always ask.  `SO_NO_RX_CHECKSUM`: received TCP data is not checked by its checksum, for a stream on the LAN (only mega-ip, [drivers](drivers.md#mega-ip-mega65-ethernet)). |

## Sending and receiving

| Subroutine | Description |
|------------|-------------|
| `send(fd, buf, size) -> uword` | Up to `MAX_SEND` bytes; returns the count.  TCP: also allowed after the peer closed (half-close), if the hardware allows it. |
| `recv(fd, buf, size) -> uword` | Never waits.  `n > 0`: bytes received; `0`: the peer closed (TCP) or an empty datagram (UDP); `SOCKET_ERROR` with `EWOULDBLOCK`: no data yet.  A datagram larger than `size` is cut off with `errno` `EMSGSIZE`. |
| `recv_far(fd, dest, size) -> uword` | The W6100 driver on `f256flat` only (the F256K2 in the 65816's native mode): `recv()`, the bytes going from the chip straight to `dest`, a long: a 24-bit address of the flat memory, where they may cross a bank.  On `f256` it returns `SOCKET_ERROR` with `EINVAL`; the other drivers do not have it.  See [drivers](drivers.md#w6100-foenixwildbits-f256k2). |
| `send_all(fd, buf, size) -> uword` | Send everything in `MAX_SEND` pieces; fewer than `size` means an error. |
| `send_string(fd, str) -> uword` | Send a null terminated string (without the 0). |
| `send_byte(fd, value) -> uword` | Send one byte. |
| `recv_wait(fd, buf, size) -> uword` | Like `recv()`, but waits up to `timeout` for data (`ETIMEDOUT`). |
| `recv_all(fd, buf, size) -> uword` | Exactly `size` bytes unless the peer closes, an error, or `timeout` passes without data.  Returns the count; when short, `errno` says why (`EOK`: the peer closed). |
| `recv_line(fd, buf, maxlen) -> uword` | One line ending in LF, read a byte at a time so nothing after it is consumed.  CR is dropped, the LF not stored, `buf` (`maxlen + 1` bytes) is null terminated.  Longer lines are cut off at `maxlen` and the rest is skipped.  Returns the length, or `SOCKET_ERROR` on an error, a timeout, or when the peer closed before any data (`ECONNRESET`). |

## Helpers

| Subroutine | Description |
|------------|-------------|
| `strerror(err) -> str` | The text of an error code. |
| `local_ip(buf4) -> bool` | Our IPv4 address (4 bytes), where the driver has it. |
| `inet_ntoa(ip4) -> str` | 4 address bytes as `"a.b.c.d"` (a static buffer). |
| `htons(w)`, `ntohs(w)` | Swap the bytes of a word (network order is big endian). |
| `to_ascii(src, dest)`, `to_petscii(src, dest)` | Convert a string between PETSCII (lowercase set) and ASCII; letters swap case ranges, LF and CR swap.  `src` and `dest` may be the same. |
| `pet2ascii(c)`, `ascii2pet(c)` | The same for one character. |
| `used_count() -> ubyte` | How many sockets are in use. |
| `driver_info() -> str` | Hardware / firmware identification. |
| `driver_status() -> str` | The last raw status from the hardware (diagnostics). |
| `driver_stats() -> str` | Driver counters (diagnostics). |

## Socket table

`sock_state[fd]`, `sock_type[fd]`, `sock_handle[fd]` (the hardware's own
socket number) and `sock_port[fd]` can be read.  States: `STATE_FREE`,
`STATE_CREATED`, `STATE_CONNECTED`, `STATE_LISTENING`, `STATE_EOF` (the
peer closed; `recv()` returns 0).

## Error codes

| Code | Text | Typical cause |
|------|------|---------------|
| `EOK` | ok | |
| `EBADF` | bad socket | not a valid fd, or the hardware closed the socket |
| `EWOULDBLOCK` | would block | `recv()` / `accept()`: nothing yet |
| `ETIMEDOUT` | timed out | a waiting helper or the hardware gave up |
| `ECONNREFUSED` | connection refused | nothing listens on that port |
| `EHOSTUNREACH` | host not found | name lookup failed / unreachable |
| `ECONNRESET` | connection reset | the peer reset the connection |
| `ENOTCONN` | not connected | the socket is not connected |
| `EISCONN` | already connected | `connect()` on a connected socket |
| `EMFILE` | no free socket | all fds, or all hardware sockets, in use |
| `EINVAL` | invalid argument | |
| `EIO` | i/o error | a driver or hardware error |
| `ENODEV` | no network device | `init()` found no hardware |
| `EOPNOTSUPP` | not supported | the driver or firmware lacks it (UDP bind, listen, ...) |
| `EMSGSIZE` | message truncated | a datagram larger than the buffer |
| `EADDRINUSE` | address in use | the port is taken |
| `ENETDOWN` | network down | no working network interface |
