;
; soak - open, use and close TCP connections for a long time, to find
; connections or handles the firmware (or the library) never frees.
;
; It cycles through three kinds of connection to tools/nettestd.py:
;
;   echo      ECHO, send 200 bytes, read them back and compare, close
;   source    SOURCE 600, read until the server closes, check the pattern,
;             close (the server closes first)
;   abandon   ECHO, send 200 bytes and close at once without reading the
;             echo (unread data left when closing)
;
; With a soak_hook that is ACTIVE (demo/c64mld: a drive on the same IEC
; bus as Meatloaf's network device) the echo and source connections do
; the hook's operation with the reply still unread: echo after sending
; the 200 bytes, source after the first read.
;
; and watches the firmware's socket handle numbers, the highest fd used,
; the time a cycle takes and the errors.  Every 100 cycles a line
;
;   RESULT SOAK <cycles> ok <n> fail <n> <m:ss> <ms>/cycle handles <lo>-<hi>
;          fd <max> [last error <text> at <cycle>] <driver counters>
;
; goes to the server on a log connection that stays open all the time
; (with a driver that has one connection, the WiC64: on a connection of
; its own each time, between cycles).
; The server says how long to run (nettestd.py --soak-minutes, default 30).
; It stops after that, after 20 failed cycles in a row, on the stop key
; (stopkey_platform.p8: RUN/STOP, Escape on the RP6502) or when
; the log connection fails, and sends DONE <ok> <fail>:
;
;   TIMEOUT=2000 tools/c64u_nettest.sh build/soakc64.prg   (with --soak-minutes)
;
; Where nettest keeps a file log (nettest_platform.FILE_LOG: the X16, the
; RP6502) the soak keeps one too, soak.txt: each line starts with the
; jiffy clock, and it has START, every RESULT line, every failed cycle
; (FAIL <cycle> <what>) and END.  It survives a hang or a lost connection,
; so it tells whether the computer still ran after the network stopped.
;
; On the X16 the soak also leaves a trail in golden RAM, which a reset
; leaves alone ($0780, socket_uart.TRAIL; the drivers add theirs):
;
;   +0  "TRL1"            +4  cycle (long)       +8  phase: 1 create,
;   2 connect, 3 echo/source, 4 close, 0 between  +9  driver step
;   +10 driver steps (word)   +12 jiffies at the cycle's start (word)
;   +14 stack pointer then    +15 kind           +16 the driver's last
;   command (8 bytes)
;
; demo/trailread.p8 writes it to trail.txt after a hang, with the
; modem's connections (ATC0) and free heap (ATI11).
;   make run-soak SOAK_MINUTES=30
;
%zeropage basicsafe
%import textio
%import conv
%import strings
%import socket_platform
%import nettest_config
%import stopkey_platform
%import nettest_platform
%import filelog
%import soak_hook

main {
    const uword ECHO_SIZE   = 200
    const uword SOURCE_SIZE = 600
    const ubyte REPORT_EVERY = 100
    const ubyte GIVE_UP = 20                ; failed cycles in a row

    const ubyte KIND_ECHO    = 0
    const ubyte KIND_SOURCE  = 1
    const ubyte KIND_ABANDON = 2
    str[] kind_names = ["echo", "source", "abandon"]

    uword rxbuf = memory("rxbuf", socket.MAX_RECV, 256)
    uword txbuf = memory("txbuf", 256, 256)
    str line = "?" * 100
    str msg = "?" * 255
    str why = "?" * 40                      ; what the last failure was (ascii)
    str fmsg = "?" * 255                    ; a line for the file log
    ubyte logfd
    ; a driver with one connection: each line to the server on a connection
    ; of its own (log_line())
    const bool LOG_PER_LINE = socket.MAX_CONNECTIONS == 1

    uword minutes = 30
    long elapsed                            ; jiffies since the first cycle
    long cycles                             ; 20 a second in turbo: more than 16 bits
    long ok_count
    long fail_count
    ubyte in_a_row
    uword[3] kind_fails
    ubyte handle_lo = $ff
    ubyte handle_hi
    ubyte fd_hi
    long last_fail_cycle
    ubyte since_report                      ; cycles since the last report
    bool hook_failed                        ; in this cycle
    long window                             ; jiffies of the last REPORT_EVERY cycles
    uword window_cycles

    sub start() {
        txt.lowercase()
        txt.print("soak: tcp connection cycles\n")
        if nettest_platform.FILE_LOG {
            if filelog.start("soak.txt")
                txt.print("log file: soak.txt\n")
        }
        if not socket.init() {
            txt.print("no network\n")
            file_note(iso:"END no network")
            return
        }
        file_note(iso:"START")
        if TRAIL != 0 {
            sys.memset(TRAIL, 24, 0)
            void strings.copy(iso:"TRL1", TRAIL)
        }
        defer socket.close_all()            ; on every way out, also sys.exit()
        logfd = open_cmd(iso:"SOAKTIME")
        if logfd == socket.INVALID_SOCKET {
            txt.print("cannot reach server: ")
            txt.print(socket.strerror(socket.errno))
            txt.nl()
            return
        }
        ; "OK SOAKTIME <minutes>"
        if strings.length(line) > 12
            minutes = conv.str2uword(&line + 12)
        if LOG_PER_LINE {
            void socket.close(logfd)
            logfd = socket.INVALID_SOCKET
        }
        txt.print_uw(minutes)
        txt.print(" minutes, report every 100 cycles\n\n")
        why[0] = 0
        if not soak_hook.init() {
            txt.print("soak hook failed\n")
            void strings.copy(iso:"RESULT SOAK hook failed: ", msg)
            void strings.append(msg, soak_hook.why)
            file_note(msg)
            if not LOG_PER_LINE {
                void log_line()
                void strings.copy(iso:"DONE 0 1", msg)
                send_line(logfd)
                void socket.recv_line(logfd, line, len(line) - 1)
            }
            return
        }

        bool log_ok = true
        ubyte kind = KIND_ECHO
        uword t = socket.jiffies()
        repeat {
            if TRAIL != 0 {
                pokel(TRAIL + 4, cycles)
                pokew(TRAIL + 12, socket.jiffies())
                @(TRAIL + 14) = stack_pointer()
                @(TRAIL + 15) = kind
            }
            bool ok = cycle(kind)
            phase(0)
            cycles++
            since_report++
            uword now = socket.jiffies()
            elapsed += now - t
            window += now - t
            window_cycles++
            t = now
            if ok {
                ok_count++
                in_a_row = 0
            } else {
                fail_count++
                kind_fails[kind]++
                last_fail_cycle = cycles
                in_a_row++
                if nettest_platform.FILE_LOG {
                    void strings.copy(iso:"FAIL ", msg)
                    void strings.append(msg, conv.str_l(cycles))
                    void strings.append(msg, iso:" ")
                    void strings.append(msg, why)
                    file_note(msg)
                }
            }
            if since_report == REPORT_EVERY or in_a_row == GIVE_UP {
                log_ok = report()
                if not log_ok
                    break
            }
            kind++
            if kind == 3
                kind = KIND_ECHO
            if in_a_row == GIVE_UP
                break
            if elapsed >= (minutes as long) * 60 * 60
                break
            if stopkey.pressed()
                break
        }
        if log_ok and since_report != 0
            log_ok = report()

        if log_ok {
            void strings.copy(iso:"DONE ", msg)
            void strings.append(msg, conv.str_l(ok_count))
            void strings.append(msg, iso:" ")
            void strings.append(msg, conv.str_l(fail_count))
            if LOG_PER_LINE {
                ; and BYE back on the same connection
                ubyte fd = log_connect()
                if fd != socket.INVALID_SOCKET {
                    send_line(fd)
                    void socket.recv_line(fd, line, len(line) - 1)
                    void socket.close(fd)
                }
            } else {
                send_line(logfd)
                void socket.recv_line(logfd, line, len(line) - 1)
            }
        }

        file_note(iso:"END")
        txt.print("\nsoak ")
        if in_a_row == GIVE_UP
            txt.print("gave up: 20 failures in a row\n")
        else if not log_ok
            txt.print("stopped: log connection failed\n")
        else
            txt.print("finished\n")
        txt.print_l(cycles)
        txt.print(" cycles, ")
        txt.print_l(fail_count)
        txt.print(" failed (echo ")
        txt.print_uw(kind_fails[KIND_ECHO])
        txt.print(", source ")
        txt.print_uw(kind_fails[KIND_SOURCE])
        txt.print(", abandon ")
        txt.print_uw(kind_fails[KIND_ABANDON])
        txt.print(")\nhandles ")
        txt.print_ub(handle_lo)
        txt.chrout('-')
        txt.print_ub(handle_hi)
        txt.print(", highest fd ")
        txt.print_ub(fd_hi)
        txt.nl()
    }

    ; one connection of the given kind; false (and why) when anything failed
    sub cycle(ubyte kind) -> bool {
        phase(1)
        ubyte fd = socket.create(socket.SOCK_STREAM)
        if fd == socket.INVALID_SOCKET
            return failed("create")
        if fd > fd_hi
            fd_hi = fd
        phase(2)
        if not socket.connect(fd, cfg.server, cfg.port) {
            void failed("connect")
            void socket.close(fd)
            return false
        }
        ubyte h = socket.sock_handle[fd]
        if h < handle_lo
            handle_lo = h
        if h > handle_hi
            handle_hi = h

        phase(3)
        hook_failed = false
        bool ok
        when kind {
            KIND_ECHO -> ok = echo(fd, true)
            KIND_SOURCE -> ok = source(fd)
            else -> ok = echo(fd, false)
        }
        phase(4)
        if not socket.close(fd) and ok
            return failed("close")
        if ok and hook_failed {
            ; the connection was fine, the hook's operation was not
            void strings.copy(soak_hook.why, why)
            return false
        }
        return ok
    }

    ; ECHO, send ECHO_SIZE bytes; with check: read them back and compare
    sub echo(ubyte fd, bool check) -> bool {
        if not command(fd, iso:"ECHO")
            return failed("echo command")
        uword i
        for i in 0 to ECHO_SIZE - 1
            txbuf[i] = lsb(cycles + i)
        if socket.send_all(fd, txbuf, ECHO_SIZE) != ECHO_SIZE
            return failed("echo send")
        if not check
            return true                     ; close with the echo unread
        hook()
        if socket.recv_all(fd, rxbuf, ECHO_SIZE) != ECHO_SIZE
            return failed("echo recv")
        for i in 0 to ECHO_SIZE - 1 {
            if rxbuf[i] != txbuf[i]
                return failed("echo data")
        }
        return true
    }

    ; SOURCE_SIZE pattern bytes (offset modulo 251), then the server closes
    sub source(ubyte fd) -> bool {
        void strings.copy(iso:"SOURCE ", msg)
        void strings.append(msg, conv.str_uw(SOURCE_SIZE))
        if not command(fd, msg)
            return failed("source command")
        uword got = 0
        ubyte expect = 0
        repeat {
            uword n = socket.recv_wait(fd, rxbuf, socket.MAX_RECV)
            if n == 0
                break                       ; the server closed: done
            if n == socket.SOCKET_ERROR
                return failed("source recv")
            uword i
            for i in 0 to n - 1 {
                if rxbuf[i] != expect
                    return failed("source data")
                expect++
                if expect == 251
                    expect = 0
            }
            if got == 0
                hook()
            got += n
        }
        if got != SOURCE_SIZE
            return failed("source size")
        return true
    }

    ; the hook's operation, in the middle of a connection
    sub hook() {
        if soak_hook.ACTIVE {
            if not soak_hook.between()
                hook_failed = true
        }
    }

    ; note what failed (with errno) for the next report
    sub failed(str what) -> bool {
        void strings.copy(what, why)
        void strings.append(why, ": ")
        void strings.append(why, socket.strerror(socket.errno))
        return false
    }

    ; the progress line to the server and the screen; false if it failed
    sub report() -> bool {
        uword secs = (elapsed / 60) as uword    ; up to 18 hours
        uword ms = 0
        if window_cycles != 0
            ms = (window * 1000 / 60 / window_cycles) as uword
        window = 0
        window_cycles = 0
        since_report = 0

        void strings.copy(iso:"RESULT SOAK ", msg)
        void strings.append(msg, conv.str_l(cycles))
        void strings.append(msg, iso:" ok ")
        void strings.append(msg, conv.str_l(ok_count))
        void strings.append(msg, iso:" fail ")
        void strings.append(msg, conv.str_l(fail_count))
        void strings.append(msg, iso:" ")
        void strings.append(msg, conv.str_uw(secs / 60))   ; minutes
        void strings.append(msg, iso:":")
        if secs % 60 < 10
            void strings.append(msg, iso:"0")
        void strings.append(msg, conv.str_uw(secs % 60))
        void strings.append(msg, iso:" ")
        void strings.append(msg, conv.str_uw(ms))
        void strings.append(msg, iso:"ms/cycle handles ")
        void strings.append(msg, conv.str_ub(handle_lo))
        void strings.append(msg, iso:"-")
        void strings.append(msg, conv.str_ub(handle_hi))
        void strings.append(msg, iso:" fd ")
        void strings.append(msg, conv.str_ub(fd_hi))
        if fail_count != 0 {
            void strings.append(msg, iso:" last error ")
            void strings.append(msg, why)
            void strings.append(msg, iso:" at ")
            void strings.append(msg, conv.str_l(last_fail_cycle))
        }
        void strings.append(msg, iso:" ")
        void strings.append(msg, socket.driver_stats())
        if soak_hook.ACTIVE
            void strings.append(msg, soak_hook.stats())

        txt.print_l(cycles)
        txt.print(" cycles, ")
        txt.print_l(fail_count)
        txt.print(" failed, ")
        txt.print_uw(ms)
        txt.print(" ms each\n")

        file_note(msg)
        return log_line()
    }

    ; the trail (X16): where in the cycle the soak is
    const uword TRAIL = if sys.target == 16 $0780 else 0
    sub phase(ubyte p) {
        if TRAIL != 0
            @(TRAIL + 8) = p
    }

    asmsub stack_pointer() clobbers(X) -> ubyte @A {
        %asm {{
            tsx
            txa
            rts
        }}
    }

    ; a line (ascii) to the file log, after the jiffy clock
    sub file_note(uword text) {
        if not nettest_platform.FILE_LOG
            return
        void strings.copy(conv.str_uw(socket.jiffies()), fmsg)
        void strings.append(fmsg, iso:" ")
        void strings.append(fmsg, text)
        void filelog.line(fmsg)
    }

    ; msg (ascii) with a LF on the log connection, or with LOG_PER_LINE on
    ; a connection of its own
    sub log_line() -> bool {
        ubyte fd = logfd
        if LOG_PER_LINE {
            fd = log_connect()
            if fd == socket.INVALID_SOCKET
                return false
        }
        ubyte n = strings.length(msg)
        msg[n] = $0a
        bool ok = socket.send_all(fd, msg, n + 1) == n + 1
        msg[n] = 0
        if LOG_PER_LINE
            void socket.close(fd)
        return ok
    }

    sub log_connect() -> ubyte {
        ubyte fd = socket.create(socket.SOCK_STREAM)
        if fd != socket.INVALID_SOCKET and not socket.connect(fd, cfg.server, cfg.port) {
            void socket.close(fd)
            fd = socket.INVALID_SOCKET
        }
        return fd
    }

    ; connect, send an ascii command line, read the reply line into 'line'
    sub open_cmd(uword cmd) -> ubyte {
        ubyte fd = socket.create(socket.SOCK_STREAM)
        if not socket.connect(fd, cfg.server, cfg.port) {
            void socket.close(fd)
            return socket.INVALID_SOCKET
        }
        if not command(fd, cmd) {
            void socket.close(fd)
            return socket.INVALID_SOCKET
        }
        return fd
    }

    ; send an ascii command line, true if the reply starts with "OK"
    sub command(ubyte fd, uword cmd) -> bool {
        if cmd != msg
            void strings.copy(cmd, msg)
        send_line(fd)
        if socket.recv_line(fd, line, len(line) - 1) == socket.SOCKET_ERROR
            return false
        return strings.startswith(line, iso:"OK")
    }

    ; send msg (ascii) with a LF
    sub send_line(ubyte fd) {
        ubyte n = strings.length(msg)
        msg[n] = $0a
        void socket.send_all(fd, msg, n + 1)
        msg[n] = 0
    }
}
