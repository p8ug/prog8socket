# Getting started

## Adding the library to a project

The library is a [p8lib](#p8lib) package named `socket`.  Its sources are in
`src/`, with one directory per target (`src/c64`, `src/c128`, `src/cx16`)
for the files that differ between machines.

### p8lib

In the program's `p8lib.toml`:

```toml
[dependencies]
socket = { path = "../libnet_uci" }          # a local checkout
# socket = { git = "https://...", tag = "..." }   # or a git repository
```

Then `p8lib install`, and get the directories for the compiler from
`p8lib srcdirs -target c64` (add `-own` to include the program's own
`src/` first).

### By hand

Put the library's `src` and the target's directory in `-srcdirs`, after
the program's own directories:

```
p8c -target c64  -srcdirs src:../libnet_uci/src:../libnet_uci/src/c64  main.p8
p8c -target cx16 -srcdirs src:../libnet_uci/src:../libnet_uci/src/cx16 main.p8
```

(`prog8c` takes the same options.)  The target directory is what picks
the driver: every target has a `socket_platform.p8` that imports its
default one (the Calypso on the X16).  For the X16's serial / WiFi card
see [choosing a driver](drivers.md#choosing-a-driver): the driver is
chosen when the program is compiled, one per program.

## A first program

```prog8
%import textio
%import socket_platform

main {
    sub start() {
        if not socket.init() {
            txt.print("no network: ")
            txt.print(socket.strerror(socket.errno))
            txt.nl()
            return
        }
        defer socket.close_all()

        ubyte fd = socket.create(socket.SOCK_STREAM)
        if not socket.connect(fd, "example.com", 80) {
            txt.print(socket.strerror(socket.errno))
            return
        }
        ; protocol text is ASCII: iso: strings, lines end in \x0a
        void socket.send_string(fd, iso:"HEAD / HTTP/1.0\x0d\x0aHost: example.com\x0d\x0a\x0d\x0a")
        str line = "?" * 80
        if socket.recv_line(fd, line, len(line) - 1) != socket.SOCKET_ERROR {
            socket.to_petscii(line, line)
            txt.print(line)
        }
    }
}
```

`demo/main.p8` is a complete example that talks to the test server in
`tools/`.

## Rules worth knowing

- **Close your sockets.**  The Ultimate keeps a socket open until it is
  closed or the machine is reset, also after the program has ended, and it
  has only about ten.  Put `defer socket.close_all()` right after a
  successful `init()`: it runs on every return from `start()` and on
  `sys.exit()`.  It costs about 130 bytes (45 if the program already uses
  `defer`).  For what it cannot catch (RUN/STOP+RESTORE, a crash) see
  [socket tracking](drivers.md#socket-tracking).
- **Text is ASCII.**  Write protocol text as `iso:"..."` strings.  `\n`
  is the machine's newline, which is CR (13) on Commodores even in an
  `iso:` string: end lines with `\x0a` (or `\x0d\x0a`).  `to_petscii()`
  and `to_ascii()` convert received or typed text.
- **`recv()` never waits.**  It returns `SOCKET_ERROR` with `errno`
  `EWOULDBLOCK` while there is no data.  `recv_wait()`, `recv_all()` and
  `recv_line()` wait, up to `socket.timeout` jiffies without progress.
- **Sizes are limited per call:** `send()` and `recv()` move at most
  `MAX_SEND` / `MAX_RECV` bytes.  `send_all()` and `recv_all()` loop.
  `MAX_RECV` differs per driver and setting (1472, 892 or 255), so size
  receive buffers with it rather than with a number.
- **Errors** are in `socket.errno`; `socket.strerror(errno)` gives the
  text.
