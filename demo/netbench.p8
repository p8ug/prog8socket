;
; netbench - raw TCP receive throughput.
;
; Each pass asks tools/nettestd.py for SOURCE 1048576 on a new connection
; and reads it as fast as recv() allows (no pattern check):
;
;   discard        recv() into one buffer, data thrown away
;   screen direct  recv() straight into screen memory ($0400, 1000 bytes);
;                  each read asks for what is left of the screen, so a
;                  screen takes two reads (892 + 108)
;   screen copy    full size recv() into a buffer, then copied to the
;                  screen, wrapping at 1000 bytes
;
; (On the RP6502, which has no screen memory, a buffer of 1000 bytes.)
; "frames" are whole screens of 1000 bytes.  Results go to the screen at the
; end and to the server as RESULT lines, then DONE, so tools/c64u_nettest.sh
; can run it like nettest:
;
;   tools/c64u_nettest.sh build/netbenchc64.prg
;
; An unmeasured 128 KB transfer runs first (see warmup()).
;
%zeropage basicsafe
%import textio
%import conv
%import strings
%import socket_platform
%import nettest_config

main {
    const long TOTAL = 1024 * 1024
    ; the screen's memory; the RP6502 has none in its address space (its
    ; text is the RIA's): a buffer of the program's own there
    ; (set in start(): p8c crashes on memory() in an if-expression here)
    uword SCREEN = $0400
    const uword SCREEN_SIZE = 1000

    const ubyte MODE_DISCARD = 0
    const ubyte MODE_DIRECT  = 1
    const ubyte MODE_COPY    = 2

    str[] mode_names = [iso:"discard", iso:"screen-direct", iso:"screen-copy"]
    ubyte[] pass_modes = [MODE_DISCARD, MODE_DIRECT, MODE_COPY]

    uword rxbuf = memory("rxbuf", socket.MAX_RECV, 256)
    str line = "?" * 100
    str msg = "?" * 160
    str results = "?" * 250          ; screen summary (petscii), shown at the end
    ubyte logfd
    ubyte passed
    ubyte failed

    sub start() {
        if sys.target == 5
            SCREEN = memory("netbench_screen", SCREEN_SIZE, 0)
        txt.lowercase()
        if not socket.init() {
            txt.print("no network\n")
            return
        }
        defer socket.close_all()            ; on every way out, also sys.exit()
        logfd = open_cmd(iso:"PING")
        if logfd == socket.INVALID_SOCKET {
            txt.print("cannot reach server: ")
            txt.print(socket.strerror(socket.errno))
            txt.nl()
            return
        }
        results[0] = 0
        warmup()
        ubyte i
        for i in 0 to len(pass_modes) - 1
            bench(pass_modes[i])

        void strings.copy(iso:"DONE ", msg)
        void strings.append(msg, conv.str_ub(passed))
        void strings.append(msg, iso:" ")
        void strings.append(msg, conv.str_ub(failed))
        void strings.append(msg, iso:" 0")
        send_line(logfd)
        void socket.recv_line(logfd, line, len(line) - 1)

        txt.clear_screen()
        txt.print("netbench, 1 mb per mode\n\n")
        txt.print(results)
    }

    sub bench(ubyte mode) {
        ubyte fd = open_cmd(iso:"SOURCE 1048576")
        if fd == socket.INVALID_SOCKET {
            failed++
            return
        }
        long got = 0
        uword reads = 0
        uword empty = 0
        uword frames = 0
        uword fill = 0                  ; bytes of the current screen written
        bool ok = true
        uword t0 = socket.jiffies()
        repeat {
            uword n
            when mode {
                MODE_DIRECT -> n = socket.recv(fd, SCREEN + fill, min(SCREEN_SIZE - fill, socket.MAX_RECV))
                ; a copy must not be more than a screen past the fill point
                MODE_COPY -> n = socket.recv(fd, rxbuf, min(SCREEN_SIZE, socket.MAX_RECV))
                else -> n = socket.recv(fd, rxbuf, socket.MAX_RECV)
            }
            if n == socket.SOCKET_ERROR {
                if socket.errno == socket.EWOULDBLOCK {
                    empty++
                    continue
                }
                ok = false
                break
            }
            if n == 0
                break                   ; server closed: all sent
            got += n
            reads++
            when mode {
                MODE_DIRECT -> {
                    fill += n
                    if fill == SCREEN_SIZE {
                        fill = 0
                        frames++
                    }
                }
                MODE_COPY -> {
                    uword room = SCREEN_SIZE - fill
                    if n < room {
                        sys.memcopy(rxbuf, SCREEN + fill, n)
                        fill += n
                    } else {
                        sys.memcopy(rxbuf, SCREEN + fill, room)
                        fill = n - room
                        if fill != 0
                            sys.memcopy(rxbuf + room, SCREEN, fill)
                        frames++
                    }
                }
                else -> {
                    fill += n
                    while fill >= SCREEN_SIZE {     ; a read can be over a screen
                        fill -= SCREEN_SIZE
                        frames++
                    }
                }
            }
        }
        uword jiffies = socket.jiffies() - t0
        void socket.close(fd)
        if jiffies == 0
            jiffies = 1
        long rate = got * 60 / jiffies
        uword fps10 = ((frames as long) * 600 / jiffies) as uword   ; frames/s * 10
        ok = ok and got == TOTAL
        if ok
            passed++
        else
            failed++

        ; RESULT <mode> pass|fail <bytes> bytes <jif> jif <rate> b/s <fps> fps reads <n> empty <n>
        void strings.copy(iso:"RESULT ", msg)
        void strings.append(msg, mode_names[mode])
        if ok
            void strings.append(msg, iso:" pass ")
        else
            void strings.append(msg, iso:" fail ")
        void strings.append(msg, conv.str_l(got))
        void strings.append(msg, iso:" bytes ")
        void strings.append(msg, conv.str_uw(jiffies))
        void strings.append(msg, iso:" jif ")
        void strings.append(msg, conv.str_l(rate))
        void strings.append(msg, iso:" b/s ")
        append_fps(fps10)
        void strings.append(msg, iso:" fps reads ")
        void strings.append(msg, conv.str_uw(reads))
        void strings.append(msg, iso:" empty ")
        void strings.append(msg, conv.str_uw(empty))
        if socket.errno != socket.EOK {
            void strings.append(msg, iso:" ")
            void strings.append(msg, socket.strerror(socket.errno))
        }
        send_line(logfd)

        ; screen summary: "discard: 32581 b/s 32.5 fps"
        str name = "?" * 16
        void strings.copy(mode_names[mode], name)
        socket.to_petscii(name, name)       ; the mode names are iso text
        void strings.append(results, name)
        void strings.append(results, ": ")
        void strings.append(results, conv.str_l(rate))
        void strings.append(results, " b/s ")
        msg[0] = 0
        append_fps(fps10)                   ; digits: the same in petscii
        void strings.append(results, msg)
        void strings.append(results, " fps")
        if not ok
            void strings.append(results, " fail")
        void strings.append(results, "\n")
    }

    ; An unmeasured transfer first: the first connection after a pause is
    ; markedly slower than the ones after it (the host's TCP seems to start
    ; it more carefully), which made whichever mode ran first look slow.
    sub warmup() {
        ubyte fd = open_cmd(iso:"SOURCE 131072")
        if fd == socket.INVALID_SOCKET
            return
        uword t0 = socket.jiffies()
        repeat {
            uword n = socket.recv(fd, rxbuf, socket.MAX_RECV)
            if n == 0 or (n == socket.SOCKET_ERROR and socket.errno != socket.EWOULDBLOCK)
                break
            if socket.jiffies() - t0 > 60 * 60
                break
        }
        void socket.close(fd)
    }

    ; append "12.3" (value in tenths) to msg
    sub append_fps(uword tenths) {
        void strings.append(msg, conv.str_uw(tenths / 10))
        void strings.append(msg, iso:".")
        void strings.append(msg, conv.str_uw(tenths % 10))
    }

    ; connect, send an ascii command line, read the reply line
    sub open_cmd(uword cmd) -> ubyte {
        ubyte fd = socket.create(socket.SOCK_STREAM)
        if not socket.connect(fd, cfg.server, cfg.port) {
            void socket.close(fd)
            return socket.INVALID_SOCKET
        }
        void strings.copy(cmd, msg)
        send_line(fd)
        if socket.recv_line(fd, line, len(line) - 1) == socket.SOCKET_ERROR {
            void socket.close(fd)
            return socket.INVALID_SOCKET
        }
        return fd
    }

    ; send msg (ascii) with a LF
    sub send_line(ubyte fd) {
        ubyte n = strings.length(msg)
        msg[n] = $0a
        void socket.send_all(fd, msg, n + 1)
        msg[n] = 0
    }
}
