;
; nettest - test client for the socket library.
;
; Talks to tools/nettestd.py.  The server address comes from the module
; nettest_config (demo/nettest_config.p8, or build/gen/nettest_config.p8
; that 'make nettest SERVER=a.b.c.d' writes).
;
; Results show on screen and are also sent to the server over a separate
; "log" connection (RESULT lines, then DONE <passed> <failed>), so a run
; can be followed and checked on the host.
;

%zeropage basicsafe
%import textio
%import conv
%import strings
%import socket_platform
%import nettest_config
%import nettest_platform
%import filelog

main {
    const ubyte FAIL = 0
    const ubyte PASS = 1
    const ubyte SKIP = 2

    ubyte passed
    ubyte failed
    ubyte skipped
    ubyte logfd = socket.INVALID_SOCKET
    ; A driver with one connection (the WiC64) cannot keep the log
    ; connection open beside a test's: each line then goes on a connection
    ; of its own (log_once()), opened only between tests.
    const bool LOG_PER_LINE = socket.MAX_CONNECTIONS == 1
    bool log_ok

    ; tx holds a pattern of 251*8 bytes plus room to start at any phase
    const uword TXBUF_SZ = 3072
    const uword PATTERN_BLOCK = 251 * 8
    uword txbuf = memory("txbuf", TXBUF_SZ, 256)
    uword rxbuf = memory("rxbuf", 2048, 256)

    str line     = "?" * 100        ; reply lines from the server (ascii)
    str msg      = "?" * 160        ; outgoing lines
    str testname = "?" * 24
    str detail   = "?" * 80
    str tmp      = "?" * 100
    str fline    = "?" * 170        ; a line for the file log

    ; pattern state: byte k of a stream is k % 251
    ubyte gen_pat
    ubyte chk_pat
    uword chk_errors

    sub start() {
        txt.lowercase()
        detail[0] = 0
        txt.print("nettest: socket library tests\n")
        if nettest_platform.FILE_LOG {
            if filelog.start(nettest_platform.FILE_NAME) {
                txt.print("log file: ")
                txt.print(nettest_platform.FILE_NAME)
                txt.nl()
            } else
                txt.print("no log file\n")
        }
        txt.print("server: ")
        txt.print(cfg.server)
        txt.chrout(':')
        txt.print_uw(cfg.port)
        txt.nl()

        if not socket.init() {
            txt.print("no network hardware: ")
            txt.print(socket.strerror(socket.errno))
            txt.nl()
            return
        }
        defer socket.close_all()            ; on every way out, also sys.exit()

        ; pre-fill the transmit pattern
        gen_pat = 0
        fill_pattern(txbuf, TXBUF_SZ)

        ; log connection
        logfd = open_cmd("ping")
        log_ok = logfd != socket.INVALID_SOCKET
        if LOG_PER_LINE and log_ok {
            void socket.close(logfd)
            logfd = socket.INVALID_SOCKET
        }
        if not log_ok {
            txt.print("cannot reach server: ")
            txt.print(detail)
            txt.nl()
            txt.print("(results on screen only)\n")
        }
        log_line("log nettest started, driver ")

        begin("info")
        run(t_info())
        begin("local ip")
        run(t_local_ip())
        begin("ping")
        run(t_ping())
        begin("echo small")
        run(t_echo_small())
        begin("echo sizes")
        run(t_echo_sizes())
        begin("source 8k")
        run(t_source(8192, true, 0))
        begin("sink 8k")
        run(t_sink(8192))
        begin("peer close")
        run(t_eof())
        begin("half-close")
        run(t_halfclose())
        begin("no data")
        run(t_nodata())
        begin("idle polls")
        run(t_idle())
        begin("refused")
        run(t_refused())
        begin("bad host")
        run(t_badhost())
        begin("by name")
        run(t_byname())
        begin("bad fd")
        run(t_badfd())
        begin("multi 4")
        run(t_multi())
        begin("max sockets")
        run(t_maxsock())
        begin("reuse 20")
        run(t_reuse())
        begin("peer reset")
        run(t_reset())
        begin("stall mid-transfer")
        run(t_stall())
        begin("reset mid-download")
        run(t_reset_down())
        begin("reset mid-upload")
        run(t_reset_up())
        begin("long lines")
        run(t_longline())
        begin("udp echo")
        run(t_udp())
        begin("udp boundaries")
        run(t_udp_bounds())
        begin("udp truncation")
        run(t_udp_trunc())
        begin("udp 1472 whole")
        run(t_udp_whole())
        begin("udp wrong port")
        run(t_udp_wrongport())
        begin("udp closed port")
        run(t_udp_closed())
        begin("udp multi 3")
        run(t_udp_multi())
        begin("udp local port")
        run(t_udp_local())
        begin("udp burst")
        run(t_udp_burst(10))
        begin("udp flood")
        run(t_udp_burst(0))
        begin("bidir 8k")
        run(t_bidir(8192))
        begin("listen")
        run(t_listen())
        begin("bench down 32k")
        run(t_source(32768, false, 0))
        begin("no rx checksum 32k")
        run(t_source(32768, true, socket.SO_NO_RX_CHECKSUM))
        begin("bench up 32k")
        run(t_sink(32768))
        begin("bench bidir 16k")
        run(t_bidir(16384))

        txt.print("\npassed ")
        txt.print_ub(passed)
        txt.print(" failed ")
        txt.print_ub(failed)
        txt.print(" skipped ")
        txt.print_ub(skipped)
        txt.nl()
        txt.print(socket.driver_stats())
        txt.nl()

        if log_ok {
            void strings.copy("log ", msg)
            void strings.append(msg, socket.driver_stats())
            log_send()
            void strings.copy("done ", msg)
            void strings.append(msg, conv.str_ub(passed))
            void strings.append(msg, " ")
            void strings.append(msg, conv.str_ub(failed))
            void strings.append(msg, " ")
            void strings.append(msg, conv.str_ub(skipped))
            if LOG_PER_LINE {
                ; wait for BYE on the line's own connection
                ubyte fd = log_connect()
                if fd != socket.INVALID_SOCKET {
                    if send_line(fd, msg)
                        void socket.recv_line(fd, line, len(line) - 1)
                    void socket.close(fd)
                }
            } else {
                log_send()
                void socket.recv_line(logfd, line, len(line) - 1)
            }
        }
    }

    ; ------------------------------------------------------------------
    ; test framework
    ; ------------------------------------------------------------------

    ; Print and report a result.  The test itself has already run: it is
    ; the argument.  Tests explain themselves in 'detail'.
    ; a test is about to run: its name to the file log (before it can hang)
    sub begin(uword name) {
        void strings.copy(name, testname)
        if nettest_platform.FILE_LOG {
            void strings.copy("start ", tmp)
            void strings.append(tmp, testname)
            file_line(tmp)
        }
    }

    ; "<text> <value>" to the file log ($ffff: no value), for the steps
    ; inside a test, so a hang shows where it was
    str tline = "?" * 120
    sub trace(uword text, uword value) {
        if not nettest_platform.FILE_LOG
            return
        void strings.ncopy(text, tline, 100)
        if value != $ffff {
            void strings.append(tline, " ")
            void strings.append(tline, conv.str_uw(value))
        }
        file_line(tline)
    }

    ; petscii text to the file log as ascii
    sub file_line(uword text) {
        void strings.ncopy(text, fline, len(fline) - 1)
        socket.to_ascii(fline, fline)
        void filelog.line(fline)
    }

    sub run(ubyte result) {
        uword name = testname
        txt.print(name)
        txt.print(": ")
        when result {
            PASS -> {
                passed++
                txt.print("pass")
            }
            SKIP -> {
                skipped++
                txt.print("skip")
            }
            else -> {
                failed++
                txt.print("FAIL")
            }
        }
        if detail[0] != 0 {
            txt.spc()
            txt.print(detail)
        }
        txt.nl()

        void strings.copy("result ", msg)
        void strings.append(msg, name)
        when result {
            PASS -> void strings.append(msg, " pass ")
            SKIP -> void strings.append(msg, " skip ")
            else -> void strings.append(msg, " fail ")
        }
        void strings.append(msg, detail)
        ; LOG_PER_LINE: the result needs the test's connection
        if LOG_PER_LINE
            close_test_sockets()
        log_send()
        if nettest_platform.FILE_LOG {
            void strings.copy("stats ", tmp)
            void strings.append(tmp, socket.driver_stats())
            file_line(tmp)
        }
        detail[0] = 0
        close_test_sockets()
    }

    ; leave no socket open between tests (except the log connection)
    sub close_test_sockets() {
        ubyte fd
        for fd in 0 to socket.MAX_SOCKETS - 1 {
            if fd != logfd and socket.sock_state[fd] != socket.STATE_FREE {
                trace(" close fd", fd)
                void socket.close(fd)
            }
        }
    }

    ; append to the detail text, never past its end
    sub det(uword text) {
        if strings.length(detail) + strings.length(text) < len(detail) - 1
            void strings.append(detail, text)
    }

    sub detn(uword value) {
        det(conv.str_uw(value))
    }

    sub det_errno() {
        det(socket.strerror(socket.errno))
    }

    ; append an ascii text (from the network) to the detail
    sub det_ascii(uword text) {
        void strings.ncopy(text, tmp, len(tmp) - 1)
        socket.to_petscii(tmp, tmp)
        det(tmp)
    }

    ; "<bytes> bytes <jiffies> jif <rate> b/s"
    sub det_rate(uword bytes, uword jiffies) {
        if jiffies == 0
            jiffies = 1
        long rate = (bytes as long) * 60 / jiffies
        detn(bytes)
        det(" in ")
        detn(jiffies)
        det(" jif, ")
        det(conv.str_l(rate))
        det(" b/s")
    }

    ; send msg (petscii) as a line on the log connection
    sub log_send() {
        if nettest_platform.FILE_LOG
            file_line(msg)
        if LOG_PER_LINE {
            log_once()
            return
        }
        if logfd == socket.INVALID_SOCKET
            return
        if not send_line(logfd, msg) {
            void socket.close(logfd)
            logfd = socket.INVALID_SOCKET
        }
    }

    ; LOG_PER_LINE: msg on a connection of its own.  Lines are sent between
    ; tests only (results, begin()), when no test socket is open.
    sub log_once() {
        if not log_ok
            return
        ubyte fd = log_connect()
        if fd == socket.INVALID_SOCKET {
            log_ok = false
            return
        }
        void send_line(fd, msg)
        void socket.close(fd)
    }

    sub log_connect() -> ubyte {
        ubyte fd = socket.create(socket.SOCK_STREAM)
        if fd != socket.INVALID_SOCKET and not socket.connect(fd, cfg.server, cfg.port) {
            void socket.close(fd)
            fd = socket.INVALID_SOCKET
        }
        return fd
    }

    sub log_line(uword text) {
        void strings.copy(text, msg)
        void strings.append(msg, socket.driver_name)
        log_send()
    }

    ; send a petscii text as an ascii line ending in LF
    sub send_line(ubyte fd, uword text) -> bool {
        if text != msg
            void strings.copy(text, msg)
        socket.to_ascii(msg, msg)
        ubyte n = strings.length(msg)
        msg[n] = $0a
        bool ok = socket.send_all(fd, msg, n + 1) == n + 1
        msg[n] = 0
        return ok
    }

    ; Connect to the server and send a command line (petscii).  The reply
    ; line (ascii) is left in 'line'.  Returns the fd, or INVALID_SOCKET with
    ; the reason in the detail text.
    sub open_cmd(uword cmd) -> ubyte {
        trace(" connect for", $ffff)
        trace(cmd, $ffff)
        ubyte fd = socket.create(socket.SOCK_STREAM)
        if fd == socket.INVALID_SOCKET {
            det("create: ")
            det_errno()
            return fd
        }
        if not socket.connect(fd, cfg.server, cfg.port) {
            det("connect: ")
            det_errno()
            trace(" connect failed, errno", socket.errno)
            void socket.close(fd)
            return socket.INVALID_SOCKET
        }
        trace(" connected fd", fd)
        trace(" hw", socket.sock_handle[fd])
        if not send_line(fd, cmd) {
            det("send: ")
            det_errno()
            void socket.close(fd)
            return socket.INVALID_SOCKET
        }
        if socket.recv_line(fd, line, len(line) - 1) == socket.SOCKET_ERROR {
            det("reply: ")
            det_errno()
            void socket.close(fd)
            return socket.INVALID_SOCKET
        }
        return fd
    }

    ; open_cmd that also wants a reply starting with "OK"
    sub open_ok(uword cmd) -> ubyte {
        ubyte fd = open_cmd(cmd)
        if fd == socket.INVALID_SOCKET
            return fd
        if not strings.startswith(line, iso:"OK") {
            det("reply: ")
            det_ascii(line)
            void socket.close(fd)
            return socket.INVALID_SOCKET
        }
        return fd
    }

    ; build "<word> <number>" in msg
    sub cmd_num(uword cmdword, uword value) -> uword {
        void strings.copy(cmdword, msg)
        void strings.append(msg, " ")
        void strings.append(msg, conv.str_uw(value))
        return msg
    }

    sub fill_pattern(uword buf, uword n) {
        if n == 0
            return
        repeat n {
            @(buf) = gen_pat
            buf++
            gen_pat++
            if gen_pat == 251
                gen_pat = 0
        }
    }

    sub check_pattern(uword buf, uword n) {
        if n == 0
            return
        repeat n {
            if @(buf) != chk_pat
                chk_errors++
            buf++
            chk_pat++
            if chk_pat == 251
                chk_pat = 0
        }
    }

    ; tx pointer for stream offset 'offset' (txbuf holds the pattern from 0)
    sub tx_at(uword offset) -> uword {
        return txbuf + offset % 251
    }

    sub min_uw(uword a, uword b) -> uword {
        if a < b
            return a
        return b
    }

    ; ------------------------------------------------------------------
    ; tests
    ; ------------------------------------------------------------------

    sub t_info() -> ubyte {
        uword info = socket.driver_info()
        det_ascii(info)
        if strings.startswith(info, "no reply")
            return FAIL
        return PASS
    }

    sub t_local_ip() -> ubyte {
        ubyte[4] ip
        if not socket.local_ip(&ip) {
            det_errno()
            if socket.errno == socket.EOPNOTSUPP
                return SKIP
            return FAIL
        }
        det(socket.inet_ntoa(&ip))
        return PASS
    }

    sub t_ping() -> ubyte {
        ubyte fd = open_cmd("ping")
        if fd == socket.INVALID_SOCKET
            return FAIL
        if strings.compare(line, iso:"PONG") != 0 {
            det("got ")
            det_ascii(line)
            return FAIL
        }
        return PASS
    }

    sub t_echo_small() -> ubyte {
        ubyte fd = open_ok("echo")
        if fd == socket.INVALID_SOCKET
            return FAIL
        str hello = iso:"hello, world"
        if socket.send_string(fd, hello) != len(hello) {
            det("send: ")
            det_errno()
            return FAIL
        }
        uword n = socket.recv_all(fd, rxbuf, len(hello))
        rxbuf[n] = 0
        if n != len(hello) or strings.compare(rxbuf, hello) != 0 {
            det("got ")
            detn(n)
            det(" ")
            det_errno()
            return FAIL
        }
        return PASS
    }

    uword[] echo_sizes = [1, 2, 100, 251, 252, 253, 255, 256, 257, 511, 512, 891, 892, 893, 894, 1000, 1500, 2000]

    sub t_echo_sizes() -> ubyte {
        ubyte fd = open_ok("echo")
        if fd == socket.INVALID_SOCKET
            return FAIL
        ubyte i
        for i in 0 to len(echo_sizes) - 1 {
            uword size = echo_sizes[i]
            uword n = socket.send_all(fd, txbuf, size)
            if n != size {
                det("size ")
                detn(size)
                det(" sent ")
                detn(n)
                det(" ")
                det_errno()
                return FAIL
            }
            n = socket.recv_all(fd, rxbuf, size)
            if n != size {
                det("size ")
                detn(size)
                det(" got ")
                detn(n)
                det(" ")
                det_errno()
                return FAIL
            }
            chk_pat = 0
            chk_errors = 0
            check_pattern(rxbuf, size)
            if chk_errors != 0 {
                det("size ")
                detn(size)
                det(" bad bytes ")
                detn(chk_errors)
                return FAIL
            }
        }
        det("18 sizes 1-2000")
        return PASS
    }

    ; server sends n pattern bytes, then closes.  verify=false only counts
    ; the bytes (benchmark of the library alone).
    ; opt: an SO_* option to turn on first (skip when the driver has not got it)
    sub t_source(uword n, bool verify, ubyte opt) -> ubyte {
        ubyte fd = open_ok(cmd_num("source", n))
        if fd == socket.INVALID_SOCKET
            return FAIL
        if opt != 0 and not socket.set_option(fd, opt, true) {
            if socket.errno == socket.EOPNOTSUPP {
                det("not in this driver")
                return SKIP
            }
            det("set_option: ")
            det_errno()
            return FAIL
        }
        chk_pat = 0
        chk_errors = 0
        uword total = 0
        uword t0 = socket.jiffies()
        repeat {
            uword got = socket.recv_wait(fd, rxbuf, socket.MAX_RECV)
            if got == socket.SOCKET_ERROR {
                det_errno()
                det(" ")
                break
            }
            if got == 0
                break
            if verify
                check_pattern(rxbuf, got)
            total += got
        }
        uword jiffies = socket.jiffies() - t0
        det_rate(total, jiffies)
        if chk_errors != 0 {
            det(" bad ")
            detn(chk_errors)
        }
        if total == n and chk_errors == 0
            return PASS
        return FAIL
    }

    ; client sends n pattern bytes, the server checks them
    sub t_sink(uword n) -> ubyte {
        ubyte fd = open_ok(cmd_num("sink", n))
        if fd == socket.INVALID_SOCKET
            return FAIL
        uword sent = 0
        uword t0 = socket.jiffies()
        while sent < n {
            ; PATTERN_BLOCK is a multiple of 251: every chunk starts at phase 0
            uword chunk = min_uw(n - sent, PATTERN_BLOCK)
            uword s = socket.send_all(fd, txbuf, chunk)
            sent += s
            if s != chunk {
                det("send: ")
                det_errno()
                det(" ")
                break
            }
        }
        uword jiffies = socket.jiffies() - t0
        det_rate(sent, jiffies)
        if socket.recv_line(fd, line, len(line) - 1) == socket.SOCKET_ERROR {
            det(" no result: ")
            det_errno()
            return FAIL
        }
        if strings.startswith(line, iso:"RESULT PASS")
            return PASS
        det(" ")
        det_ascii(line)
        return FAIL
    }

    ; server closes right after its reply: recv() must return 0, every time
    sub t_eof() -> ubyte {
        ubyte fd = open_ok("close")
        if fd == socket.INVALID_SOCKET
            return FAIL
        uword n = socket.recv_wait(fd, rxbuf, 100)
        if n != 0 {
            det("recv ")
            detn(n)
            det(" ")
            det_errno()
            return FAIL
        }
        n = socket.recv(fd, rxbuf, 100)
        if n != 0 {
            det("2nd recv ")
            detn(n)
            return FAIL
        }
        return PASS
    }

    ; half-close: the server closes its sending side but keeps reading.
    ; After recv() reports the close we send 500 bytes and close; the
    ; server tells (on a second connection) how many it got
    sub t_halfclose() -> ubyte {
        ubyte fd = open_ok("halfclose")
        if fd == socket.INVALID_SOCKET
            return FAIL
        uword n = socket.recv_wait(fd, rxbuf, 100)
        if n != 0 {
            det("no eof: ")
            detn(n)
            det(" ")
            det_errno()
            return FAIL
        }
        uword sent = socket.send_all(fd, txbuf, 500)
        ubyte err = socket.errno
        void socket.close(fd)
        fd = open_ok("halfresult")
        if fd == socket.INVALID_SOCKET
            return FAIL
        ; "OK HALFRESULT <bytes> <errors>"
        det("sent ")
        detn(sent)
        if sent != 500 {
            det(" (")
            det(socket.strerror(err))
            det(")")
        }
        det(", server got ")
        det_ascii(&line + 14)
        if sent == 0 and (err == socket.EBADF or err == socket.ENOTCONN or err == socket.ECONNRESET) {
            ; e.g. UCI firmware 1.2.1: it closes its socket when it reports the close
            det(": the network hardware closed its socket at eof")
            return SKIP
        }
        if sent != 500 or strings.compare(&line + 14, iso:"500 0") != 0
            return FAIL
        return PASS
    }

    ; recv() on a quiet socket returns at once with EWOULDBLOCK
    sub t_nodata() -> ubyte {
        ubyte fd = open_ok(cmd_num("hold", 2000))
        if fd == socket.INVALID_SOCKET
            return FAIL
        uword t0 = socket.jiffies()
        repeat 10 {
            uword n = socket.recv(fd, rxbuf, 100)
            if n != socket.SOCKET_ERROR or socket.errno != socket.EWOULDBLOCK {
                det("recv ")
                detn(n)
                det(" ")
                det_errno()
                return FAIL
            }
        }
        uword jiffies = socket.jiffies() - t0
        det("10 empty reads ")
        detn(jiffies)
        det(" jif")
        if socket.recv_line(fd, line, len(line) - 1) == socket.SOCKET_ERROR or strings.compare(line, iso:"BYE") != 0 {
            det(", no bye: ")
            det_errno()
            return FAIL
        }
        if socket.recv_wait(fd, rxbuf, 100) != 0 {
            det(", no eof")
            return FAIL
        }
        return PASS
    }

    ; recv() over and over for 3 seconds with nothing arriving, as a
    ; terminal does: how many calls, and how many of the machine's regular
    ; interrupts came meanwhile (a driver that keeps them off too much
    ; loses keys: Meatloaf's on the IEC bus did)
    sub t_idle() -> ubyte {
        const uword JIFFIES = 180
        ubyte fd = open_ok(cmd_num("hold", 4000))
        if fd == socket.INVALID_SOCKET
            return FAIL
        uword polls = 0
        uword i0 = nettest_platform.irq_ticks()
        uword t0 = socket.jiffies()
        while socket.jiffies() - t0 < JIFFIES {
            uword n = socket.recv(fd, rxbuf, 100)
            if n != socket.SOCKET_ERROR or socket.errno != socket.EWOULDBLOCK {
                det("recv ")
                detn(n)
                det(" ")
                det_errno()
                return FAIL
            }
            polls++
        }
        uword irqs = nettest_platform.irq_ticks() - i0
        uword jiffies = socket.jiffies() - t0
        detn(polls)
        det(" polls in ")
        detn(jiffies)
        det(" jif")
        if nettest_platform.IRQ_TICKS {
            det(", ")
            detn(irqs)
            det(" interrupts")
        }
        if socket.recv_line(fd, line, len(line) - 1) == socket.SOCKET_ERROR or strings.compare(line, iso:"BYE") != 0 {
            det(", no bye: ")
            det_errno()
            return FAIL
        }
        if socket.recv_wait(fd, rxbuf, 100) != 0 {
            det(", no eof")
            return FAIL
        }
        ; fewer than half: keys get lost
        if nettest_platform.IRQ_TICKS and irqs < jiffies / 2 {
            det(": too few")
            return FAIL
        }
        return PASS
    }

    ; connect to a port nobody listens on
    sub t_refused() -> ubyte {
        ubyte fd = socket.create(socket.SOCK_STREAM)
        uword t0 = socket.jiffies()
        bool ok = socket.connect(fd, cfg.server, cfg.port + 1)
        uword jiffies = socket.jiffies() - t0
        if ok {
            det("connected?")
            return FAIL
        }
        det_errno()
        det(" ")
        det_ascii(socket.driver_status())
        det(" ")
        detn(jiffies)
        det(" jif")
        if socket.errno == socket.ECONNREFUSED
            return PASS
        return FAIL
    }

    sub t_badhost() -> ubyte {
        if nettest_platform.SKIP_BAD_HOST {
            det("a failed name lookup crashes this network hardware")
            return SKIP
        }
        ubyte fd = socket.create(socket.SOCK_STREAM)
        uword t0 = socket.jiffies()
        bool ok = socket.connect(fd, "nosuchhost.invalid", 80)
        uword jiffies = socket.jiffies() - t0
        if ok {
            det("connected?")
            return FAIL
        }
        det_errno()
        det(" ")
        detn(jiffies)
        det(" jif")
        if socket.errno == socket.EHOSTUNREACH
            return PASS
        if socket.errno == socket.EOPNOTSUPP {
            ; e.g. the Calypso's old firmware, which crashes on a failed lookup
            det(": the driver does not look up names here")
            return SKIP
        }
        return FAIL
    }

    ; the server by its DNS name (SERVER_NAME in the Makefile), a ping
    sub t_byname() -> ubyte {
        if cfg.server_name[0] == 0 {
            det("no server name given")
            return SKIP
        }
        ubyte fd = socket.create(socket.SOCK_STREAM)
        uword t0 = socket.jiffies()
        if not socket.connect(fd, cfg.server_name, cfg.port) {
            uword jif = socket.jiffies() - t0
            det_errno()
            det(" ")
            detn(jif)
            det(" jif")
            void socket.close(fd)
            if socket.errno == socket.EOPNOTSUPP {
                det(": the driver does not look up names here")
                return SKIP
            }
            return FAIL
        }
        detn(socket.jiffies() - t0)
        det(" jif")
        bool ok = send_line(fd, "ping") and socket.recv_line(fd, line, len(line) - 1) != socket.SOCKET_ERROR
        void socket.close(fd)
        if not ok or strings.compare(line, iso:"PONG") != 0 {
            det(", no pong")
            return FAIL
        }
        return PASS
    }

    sub t_badfd() -> ubyte {
        if socket.send(7, txbuf, 1) != socket.SOCKET_ERROR or socket.errno != socket.EBADF {
            det("send")
            return FAIL
        }
        if socket.recv(200, rxbuf, 1) != socket.SOCKET_ERROR or socket.errno != socket.EBADF {
            det("recv")
            return FAIL
        }
        if socket.close(6) or socket.errno != socket.EBADF {
            det("close")
            return FAIL
        }
        if socket.create(99) != socket.INVALID_SOCKET or socket.errno != socket.EINVAL {
            det("create")
            return FAIL
        }
        ubyte fd = socket.create(socket.SOCK_STREAM)
        if socket.recv(fd, rxbuf, 1) != socket.SOCKET_ERROR or socket.errno != socket.ENOTCONN {
            det("recv unconnected")
            return FAIL
        }
        void socket.close(fd)
        if socket.close(fd) or socket.errno != socket.EBADF {
            det("double close")
            return FAIL
        }
        return PASS
    }

    ; four echo connections at once, data must not cross
    sub t_multi() -> ubyte {
        ubyte[4] fds
        ; as many as the hardware has left (the log connection holds one), at most 4
        ubyte count = min(len(fds), socket.MAX_CONNECTIONS - socket.used_count())
        if count < 2 {
            det("fewer than 2 connections free")
            return SKIP
        }
        ubyte last = count - 1
        ubyte k
        for k in 0 to last {
            fds[k] = open_ok("echo")
            if fds[k] == socket.INVALID_SOCKET
                return FAIL
        }
        det("handles")
        for k in 0 to last {
            det(" ")
            detn(socket.sock_handle[fds[k]])
        }
        ubyte j
        for k in 0 to last - 1 {
            for j in k + 1 to last {
                if socket.sock_handle[fds[k]] == socket.sock_handle[fds[j]] {
                    det(" duplicate")
                    return FAIL
                }
            }
        }
        ubyte round
        for round in 0 to 2 {
            ; send to all first, then read all back
            for k in 0 to last {
                sys.memset(rxbuf, 300, k * 16 + round + 1)
                if socket.send_all(fds[k], rxbuf, 300) != 300 {
                    det(" send ")
                    det_errno()
                    return FAIL
                }
            }
            for k in 0 to last {
                if socket.recv_all(fds[k], rxbuf, 300) != 300 {
                    det(" recv ")
                    det_errno()
                    return FAIL
                }
                uword i
                for i in 0 to 299 {
                    if rxbuf[i] != k * 16 + round + 1 {
                        det(" crossed data")
                        return FAIL
                    }
                }
            }
        }
        return PASS
    }

    ; open echo connections until the socket table is full
    sub t_maxsock() -> ubyte {
        ubyte count = 0
        ubyte expect = socket.MAX_CONNECTIONS - socket.used_count()
        repeat {
            ubyte fd = socket.create(socket.SOCK_STREAM)
            if fd == socket.INVALID_SOCKET
                break
            if not socket.connect(fd, cfg.server, cfg.port) {
                ; the hardware's limit, below the socket table's
                if socket.errno == socket.EMFILE and count == expect {
                    void socket.close(fd)
                    socket.errno = socket.EMFILE
                    break
                }
                det("connect #")
                detn(count + 1)
                det(": ")
                det_errno()
                return FAIL
            }
            count++
        }
        det("opened ")
        detn(count)
        if socket.errno != socket.EMFILE or count != expect {
            det(" ")
            det_errno()
            return FAIL
        }
        return PASS
    }

    ; open and close many times: nothing may leak
    sub t_reuse() -> ubyte {
        ubyte lo = 255
        ubyte hi = 0
        repeat 20 {
            ubyte fd = open_cmd("ping")
            if fd == socket.INVALID_SOCKET
                return FAIL
            ubyte h = socket.sock_handle[fd]
            if h < lo
                lo = h
            if h > hi
                hi = h
            if strings.compare(line, iso:"PONG") != 0 {
                det("got ")
                det_ascii(line)
                return FAIL
            }
            if not socket.close(fd) {
                det("close: ")
                det_errno()
                return FAIL
            }
        }
        det("handles ")
        detn(lo)
        det("-")
        detn(hi)
        return PASS
    }

    ; server aborts with RST: recv must end, not hang
    sub t_reset() -> ubyte {
        ubyte fd = open_ok("reset")
        if fd == socket.INVALID_SOCKET
            return FAIL
        uword n = socket.recv_wait(fd, rxbuf, 100)
        if n == 0 {
            det("eof")
            return PASS
        }
        if n == socket.SOCKET_ERROR and socket.errno != socket.ETIMEDOUT {
            det_errno()
            det(" ")
            det_ascii(socket.driver_status())
            return PASS
        }
        det("recv ")
        detn(n)
        det(" ")
        det_errno()
        det(" ")
        det_ascii(socket.driver_status())
        return FAIL
    }

    ; server sends 1500 bytes, then nothing (connection open): recv_all
    ; must give the 1500 and ETIMEDOUT after the timeout, and the socket
    ; must still close
    sub t_stall() -> ubyte {
        ubyte fd = open_ok("stall 1500 6000")
        if fd == socket.INVALID_SOCKET
            return FAIL
        uword saved = socket.timeout
        socket.timeout = 2 * 60
        defer socket.timeout = saved
        uword t0 = socket.jiffies()
        uword got = socket.recv_all(fd, rxbuf, 2000)
        uword jiffies = socket.jiffies() - t0
        ubyte err = socket.errno
        detn(got)
        det(" bytes, ")
        det(socket.strerror(err))
        det(" after ")
        detn(jiffies)
        det(" jif")
        if got != 1500 or err != socket.ETIMEDOUT or not pattern_ok(rxbuf, got, 0)
            return FAIL
        if jiffies < 2 * 60 or jiffies > 5 * 60 {
            det(", timeout not 2 s")
            return FAIL
        }
        ; still connected: nothing to read, no error
        if socket.recv(fd, rxbuf, 100) != socket.SOCKET_ERROR or socket.errno != socket.EWOULDBLOCK {
            det(", recv after stall: ")
            det_errno()
            return FAIL
        }
        if not socket.close(fd) {
            det(", close: ")
            det_errno()
            return FAIL
        }
        return PASS
    }

    ; server sends 4000 bytes, then an RST: what came must be right, then
    ; recv must end (EOF or an error), and a send must fail
    sub t_reset_down() -> ubyte {
        ubyte fd = open_ok("resetafter 4000")
        if fd == socket.INVALID_SOCKET
            return FAIL
        uword got = 0
        chk_pat = 0
        chk_errors = 0
        uword n
        repeat {
            n = socket.recv_wait(fd, rxbuf, socket.MAX_RECV)
            if n == 0 or n == socket.SOCKET_ERROR
                break
            check_pattern(rxbuf, n)
            got += n
        }
        detn(got)
        det(" bytes, then ")
        if n == 0
            det("eof")
        else
            det_errno()
        if chk_errors != 0 {
            det(", bad data")
            return FAIL
        }
        if n == socket.SOCKET_ERROR and socket.errno == socket.ETIMEDOUT {
            det(": the reset was not seen")
            return FAIL
        }
        if got > 4000
            return FAIL
        if socket.send(fd, txbuf, 10) != socket.SOCKET_ERROR {
            det(", send after reset worked")
            return FAIL
        }
        return PASS
    }

    ; server reads 2000 bytes, then an RST while we are still sending:
    ; sends must start failing within a few seconds, not hang
    sub t_reset_up() -> ubyte {
        ubyte fd = open_ok("sinkreset 2000")
        if fd == socket.INVALID_SOCKET
            return FAIL
        uword sent = 0
        uword t0 = socket.jiffies()
        repeat {
            uword n = socket.send(fd, tx_at(sent), min_uw(socket.MAX_SEND, 1024))
            if n == socket.SOCKET_ERROR
                break
            sent += n
            if socket.jiffies() - t0 > 10 * 60 {
                det("still sending after 10 s, ")
                detn(sent)
                det(" bytes")
                return FAIL
            }
            if sent > 8192
                sys.wait(10)            ; slower: give the reset time to arrive
        }
        ubyte err = socket.errno
        detn(sent)
        det(" bytes sent, then ")
        det(socket.strerror(err))
        det(" after ")
        detn(socket.jiffies() - t0)
        det(" jif")
        if sent < 2000
            return FAIL
        if not socket.close(fd) {
            det(", close: ")
            det_errno()
            return FAIL
        }
        return PASS
    }

    ; recv_line cuts long lines off at maxlen and drops the rest, without
    ; losing the next line; a line of exactly maxlen is kept whole
    sub t_longline() -> ubyte {
        ubyte fd = open_ok("longline 1000")
        if fd == socket.INVALID_SOCKET
            return FAIL
        uword n = socket.recv_line(fd, rxbuf, 255)
        if n != 255 or rxbuf[255] != 0 or rxbuf[0] != $41 or rxbuf[254] != $41 {
            det("1000 -> ")
            detn(n)
            return FAIL
        }
        if socket.recv_line(fd, line, len(line) - 1) != 5 or strings.compare(line, iso:"SHORT") != 0 {
            det("next line after 1000: ")
            det_ascii(line)
            return FAIL
        }
        void socket.close(fd)
        fd = open_ok("longline 99")
        if fd == socket.INVALID_SOCKET
            return FAIL
        n = socket.recv_line(fd, line, 99)
        if n != 99 or line[98] != $41 {
            det("99 -> ")
            detn(n)
            return FAIL
        }
        if socket.recv_line(fd, line, 99) != 5 or strings.compare(line, iso:"SHORT") != 0 {
            det("next line after 99: ")
            det_ascii(line)
            return FAIL
        }
        det("1000 -> 255, 99 -> 99")
        return PASS
    }

    uword[] udp_sizes = [1, 12, 512, 892]

    sub t_udp() -> ubyte {
        if not have_udp()
            return SKIP
        ubyte fd = socket.create(socket.SOCK_DGRAM)
        if not socket.connect(fd, cfg.server, cfg.port) {
            det("connect: ")
            det_errno()
            return FAIL
        }
        ubyte i
        ubyte lost = 0
        for i in 0 to len(udp_sizes) - 1 {
            uword size = udp_sizes[i]
            bool ok = false
            repeat 3 {
                if socket.send(fd, txbuf, size) != size {
                    det("send ")
                    detn(size)
                    det(": ")
                    det_errno()
                    return FAIL
                }
                uword n = socket.recv_wait(fd, rxbuf, socket.MAX_RECV)
                if n == size {
                    chk_pat = 0
                    chk_errors = 0
                    check_pattern(rxbuf, n)
                    if chk_errors == 0 {
                        ok = true
                        break
                    }
                }
                lost++
            }
            if not ok {
                det("size ")
                detn(size)
                det(" no echo ")
                det_errno()
                return FAIL
            }
        }
        det("4 sizes, retries ")
        detn(lost)
        return PASS
    }

    ; send and receive at the same time through the echo service
    sub t_bidir(uword total) -> ubyte {
        ; bytes in flight at most.  Each window costs a round trip, so a
        ; small one measures latency (X16 Calypso: 1 KB gave 39 KB/s, 2 KB
        ; 76 KB/s, 4 KB and up about 95 KB/s)
        const uword WINDOW = 4096
        ubyte fd = open_ok("echo")
        if fd == socket.INVALID_SOCKET
            return FAIL
        uword sent = 0
        uword got = 0
        chk_pat = 0
        chk_errors = 0
        uword t0 = socket.jiffies()
        uword last = t0
        while got < total {
            if sent < total and sent - got < WINDOW {
                uword chunk = min_uw(min_uw(total - sent, 512), WINDOW - (sent - got))
                uword s = socket.send(fd, tx_at(sent), chunk)
                if s == socket.SOCKET_ERROR {
                    det("send: ")
                    det_errno()
                    return FAIL
                }
                sent += s
            }
            uword n = socket.recv(fd, rxbuf, socket.MAX_RECV)
            if n == socket.SOCKET_ERROR {
                if socket.errno != socket.EWOULDBLOCK {
                    det("recv: ")
                    det_errno()
                    return FAIL
                }
                if socket.jiffies() - last > socket.timeout {
                    det("stalled at ")
                    detn(got)
                    return FAIL
                }
            } else if n == 0 {
                det("closed at ")
                detn(got)
                return FAIL
            } else {
                check_pattern(rxbuf, n)
                got += n
                last = socket.jiffies()
            }
        }
        uword jiffies = socket.jiffies() - t0
        det_rate(sent + got, jiffies)
        if chk_errors != 0 {
            det(" bad ")
            detn(chk_errors)
            return FAIL
        }
        return PASS
    }

    ; ------------------------------------------------------------------
    ; udp tests (server commands are datagrams starting "U:")
    ; ------------------------------------------------------------------

    ; a UDP socket to the server, on local port lport (0 = any)
    ; does the driver have UDP?  Asked once; without it the UDP tests skip
    ubyte udp_known         ; 0 not asked yet, 1 yes, 2 no
    sub have_udp() -> bool {
        if udp_known == 0 {
            udp_known = 1
            ubyte fd = socket.create(socket.SOCK_DGRAM)
            if fd != socket.INVALID_SOCKET {
                if not socket.connect(fd, cfg.server, cfg.port) and socket.errno == socket.EOPNOTSUPP
                    udp_known = 2
                void socket.close(fd)
            }
        }
        if udp_known == 2 {
            det("no udp in this driver")
            return false
        }
        return true
    }

    sub udp_open(uword host, uword lport) -> ubyte {
        ubyte fd = socket.create(socket.SOCK_DGRAM)
        if fd == socket.INVALID_SOCKET {
            det("create: ")
            det_errno()
            return fd
        }
        if lport != 0 and not socket.bind(fd, lport) {
            det("bind: ")
            det_errno()
            void socket.close(fd)
            return socket.INVALID_SOCKET
        }
        trace(" udp connect fd", fd)
        if not socket.connect(fd, host, cfg.port) {
            det("connect: ")
            det_errno()
            trace(" udp connect failed, errno", socket.errno)
            ubyte err = socket.errno
            void socket.close(fd)
            socket.errno = err          ; keep the reason for the caller
            return socket.INVALID_SOCKET
        }
        return fd
    }

    ; send an ascii command datagram: cmd (iso text) and up to two numbers
    ; ($ffff = leave out)
    sub udp_cmd(ubyte fd, uword cmd, uword n1, uword n2, uword n3) -> bool {
        void strings.copy(cmd, msg)
        if n1 != $ffff {
            void strings.append(msg, iso:" ")
            void strings.append(msg, conv.str_uw(n1))
        }
        if n2 != $ffff {
            void strings.append(msg, iso:" ")
            void strings.append(msg, conv.str_uw(n2))
        }
        if n3 != $ffff {
            void strings.append(msg, iso:" ")
            void strings.append(msg, conv.str_uw(n3))
        }
        ubyte n = strings.length(msg)
        if socket.send(fd, msg, n) != n {
            det("send cmd: ")
            det_errno()
            return false
        }
        return true
    }

    ; recv, waiting up to jiffies for a datagram
    sub udp_wait(ubyte fd, uword buf, uword jiffies) -> uword {
        uword t0 = socket.jiffies()
        repeat {
            uword n = socket.recv(fd, buf, socket.MAX_RECV)
            if n != socket.SOCKET_ERROR or socket.errno != socket.EWOULDBLOCK
                return n
            if socket.jiffies() - t0 >= jiffies {
                socket.errno = socket.ETIMEDOUT
                return socket.SOCKET_ERROR
            }
        }
    }

    ; true if buf holds n pattern bytes starting at stream offset 'first'
    sub pattern_ok(uword buf, uword n, ubyte first) -> bool {
        chk_pat = first
        chk_errors = 0
        check_pattern(buf, n)
        return chk_errors == 0
    }

    ; three datagrams queued up must come out as three reads
    sub t_udp_bounds() -> ubyte {
        if not have_udp()
            return SKIP
        ubyte fd = udp_open(cfg.server, 0)
        if fd == socket.INVALID_SOCKET
            return FAIL
        if not udp_cmd(fd, iso:"U:SEND", 3, 20, $ffff)
            return FAIL
        sys.wait(30)            ; let all three arrive first
        ubyte i
        for i in 0 to 2 {
            uword n = udp_wait(fd, rxbuf, 60)
            if n == socket.SOCKET_ERROR {
                det("datagram ")
                detn(i)
                det(": ")
                det_errno()
                return FAIL
            }
            if n != 20 or not pattern_ok(rxbuf, n, i) {
                det("datagram ")
                detn(i)
                det(" got ")
                detn(n)
                det(" bytes, first ")
                detn(rxbuf[0])
                return FAIL
            }
        }
        n = socket.recv(fd, rxbuf, socket.MAX_RECV)
        if n != socket.SOCKET_ERROR or socket.errno != socket.EWOULDBLOCK {
            det("extra read: ")
            detn(n)
            det(" ")
            det_errno()
            return FAIL
        }
        det("3 x 20")
        return PASS
    }

    ; a datagram larger than the read: the first TRUNC_READ bytes, the rest gone
    sub t_udp_trunc() -> ubyte {
        if not have_udp()
            return SKIP
        const uword TRUNC_READ = 500
        ubyte fd = udp_open(cfg.server, 0)
        if fd == socket.INVALID_SOCKET
            return FAIL
        if not udp_cmd(fd, iso:"U:SEND", 1, 1400, $ffff)
            return FAIL
        uword n
        uword t0 = socket.jiffies()
        repeat {
            n = socket.recv(fd, rxbuf, TRUNC_READ)
            if n != socket.SOCKET_ERROR or socket.errno != socket.EWOULDBLOCK
                break
            if socket.jiffies() - t0 >= 120 {
                socket.errno = socket.ETIMEDOUT
                break
            }
        }
        if n == socket.SOCKET_ERROR {
            det("no datagram: ")
            det_errno()
            det(" ")
            det_ascii(socket.driver_status())
            return FAIL
        }
        bool reported = socket.errno == socket.EMSGSIZE
        detn(n)
        det(" of 1400")
        if reported
            det(", truncation reported")
        else
            det(", not reported")
        if n != TRUNC_READ or not pattern_ok(rxbuf, n, 0) {
            det(", bad data")
            return FAIL
        }
        ; the rest must not show up as another datagram
        sys.wait(10)
        n = socket.recv(fd, rxbuf, socket.MAX_RECV)
        if n != socket.SOCKET_ERROR {
            det(", rest came as ")
            detn(n)
            return FAIL
        }
        if socket.errno != socket.EWOULDBLOCK {
            det(", then ")
            det_errno()
            return FAIL
        }
        ; the socket still works
        if socket.send(fd, txbuf, 12) != 12 or udp_wait(fd, rxbuf, 120) != 12 {
            det(", echo after: ")
            det_errno()
            return FAIL
        }
        return PASS
    }

    ; The largest datagram that needs no IP fragments on a 1500 byte MTU
    ; (1472 bytes) arrives whole when it fits MAX_RECV (UCI with
    ; socket_features.BIG_READS), else cut to MAX_RECV with EMSGSIZE.
    sub t_udp_whole() -> ubyte {
        if not have_udp()
            return SKIP
        const uword SIZE = 1472
        ubyte fd = udp_open(cfg.server, 0)
        if fd == socket.INVALID_SOCKET
            return FAIL
        if not udp_cmd(fd, iso:"U:SEND", 1, SIZE, $ffff)
            return FAIL
        uword n = udp_wait(fd, rxbuf, 120)
        if n == socket.SOCKET_ERROR {
            det("no datagram: ")
            det_errno()
            return FAIL
        }
        bool cut = socket.errno == socket.EMSGSIZE
        detn(n)
        det(" of ")
        detn(SIZE)
        if cut
            det(", cut off")
        if not pattern_ok(rxbuf, n, 0) {
            det(", bad data")
            return FAIL
        }
        if socket.MAX_RECV >= SIZE and nettest_platform.read_limit() < SIZE {
            ; the firmware takes smaller reads only (Ultimate 3.14e)
            det(", reads limited to ")
            detn(nettest_platform.read_limit())
            return SKIP
        }
        if socket.MAX_RECV >= SIZE {
            if n == SIZE and not cut
                return PASS
        } else {
            if n == socket.MAX_RECV and cut
                return PASS
        }
        return FAIL
    }

    ; a connected UDP socket takes datagrams only from its peer's port
    sub t_udp_wrongport() -> ubyte {
        if not have_udp()
            return SKIP
        if nettest_platform.SKIP_UDP_PEER {
            det("the network hardware cannot tell a peer's ports apart")
            return SKIP
        }
        ubyte fd = udp_open(cfg.server, 0)
        if fd == socket.INVALID_SOCKET
            return FAIL
        if not udp_cmd(fd, iso:"U:OTHER", 16, $ffff, $ffff)
            return FAIL
        uword n = udp_wait(fd, rxbuf, 120)
        if n == socket.SOCKET_ERROR {
            det("nothing: ")
            det_errno()
            return FAIL
        }
        rxbuf[min_uw(n, 9)] = 0
        det_ascii(rxbuf)
        if strings.startswith(rxbuf, iso:"WRONGPORT") {
            det(" accepted from another port")
            return FAIL
        }
        if not strings.startswith(rxbuf, iso:"RIGHTPORT")
            return FAIL
        return PASS
    }

    ; sending to a port nobody listens on: what does the next recv say?
    sub t_udp_closed() -> ubyte {
        if not have_udp()
            return SKIP
        ubyte fd = socket.create(socket.SOCK_DGRAM)
        if not socket.connect(fd, cfg.server, cfg.port + 3) {
            det("connect: ")
            det_errno()
            return FAIL
        }
        if socket.send(fd, txbuf, 8) != 8 {
            det("send: ")
            det_errno()
            return FAIL
        }
        uword n = udp_wait(fd, rxbuf, 60)
        if n != socket.SOCKET_ERROR {
            det("got data ")
            detn(n)
            return FAIL
        }
        det("recv ")
        det_errno()
        n = socket.send(fd, txbuf, 8)
        det(", 2nd send ")
        if n == socket.SOCKET_ERROR
            det_errno()
        else
            det("ok")
        return PASS
    }

    ; three UDP sockets at once, each gets its own echo
    uword[] udp_multi_sizes = [10, 300, 700]

    sub t_udp_multi() -> ubyte {
        if not have_udp()
            return SKIP
        if nettest_platform.SKIP_UDP_PEER {
            det("the network hardware cannot tell a peer's ports apart")
            return SKIP
        }
        ubyte[3] fds
        ubyte i
        for i in 0 to 2 {
            fds[i] = udp_open(cfg.server, 0)
            if fds[i] == socket.INVALID_SOCKET
                return FAIL
        }
        for i in 0 to 2 {
            uword size = udp_multi_sizes[i]
            if socket.send(fds[i], tx_at(i), size) != size {
                det("send ")
                detn(i)
                det(": ")
                det_errno()
                return FAIL
            }
        }
        for i in 2 downto 0 {
            uword n = udp_wait(fds[i], rxbuf, 120)
            if n != udp_multi_sizes[i] or not pattern_ok(rxbuf, n, i) {
                det("socket ")
                detn(i)
                det(" got ")
                detn(n)
                det(" ")
                det_errno()
                return FAIL
            }
        }
        det("10/300/700")
        return PASS
    }

    ; bind() to a chosen local port; then a socket for any host
    sub t_udp_local() -> ubyte {
        if not have_udp()
            return SKIP
        uword lport = cfg.port + 6
        ubyte fd = udp_open(cfg.server, lport)
        if fd == socket.INVALID_SOCKET {
            if socket.errno == socket.EOPNOTSUPP {
                det(" ")
                det_ascii(socket.driver_status())
                return SKIP
            }
            return FAIL
        }
        if socket.sock_port[fd] != lport {
            det("bound to ")
            detn(socket.sock_port[fd])
            return FAIL
        }
        if not udp_cmd(fd, iso:"U:WHO", $ffff, $ffff, $ffff)
            return FAIL
        uword n = udp_wait(fd, rxbuf, 120)
        if n == socket.SOCKET_ERROR {
            det("who: ")
            det_errno()
            return FAIL
        }
        rxbuf[min_uw(n, 20)] = 0
        det_ascii(rxbuf)
        void strings.copy(iso:"PORT ", tmp)
        void strings.append(tmp, conv.str_uw(lport))
        if strings.compare(rxbuf, tmp) != 0
            return FAIL

        ; any host: takes a datagram the server sends on its own
        uword aport = cfg.port + 7
        ubyte afd = udp_open(iso:"0.0.0.0", aport)
        if afd == socket.INVALID_SOCKET {
            det(", any host ")
            det_ascii(socket.driver_status())
            return FAIL
        }
        if not udp_cmd(fd, iso:"U:TO", aport, 32, $ffff)
            return FAIL
        n = udp_wait(afd, rxbuf, 120)
        if n != 32 or not pattern_ok(rxbuf, n, 0) {
            det(", any host got ")
            detn(n)
            det(" ")
            det_errno()
            return FAIL
        }
        det(", any host ok")
        return PASS
    }

    ; A stream of datagrams, gap ms apart: how many arrive, in order?  With
    ; no gap the server sends faster than we read, so some are lost: that
    ; is UDP, and only bad data fails the test.
    sub t_udp_burst(ubyte gap) -> ubyte {
        if not have_udp()
            return SKIP
        const ubyte COUNT = 64
        const uword SIZE = 512
        ubyte fd = udp_open(cfg.server, 0)
        if fd == socket.INVALID_SOCKET
            return FAIL
        if not udp_cmd(fd, iso:"U:SEND", COUNT, SIZE, gap)
            return FAIL
        ubyte got = 0
        ubyte disorder = 0
        ubyte bad = 0
        ubyte expect = 0
        uword t0 = socket.jiffies()
        uword tlast = t0
        repeat {
            uword n = udp_wait(fd, rxbuf, 90)
            if n == socket.SOCKET_ERROR
                break
            tlast = socket.jiffies()
            got++
            ubyte seq = rxbuf[0]
            if seq != expect
                disorder++
            expect = seq + 1
            if n != SIZE or not pattern_ok(rxbuf, n, seq)
                bad++
            if got == COUNT
                break
        }
        detn(got)
        det("/")
        detn(COUNT)
        det(" gaps ")
        detn(disorder)
        det(" bad ")
        detn(bad)
        det(", ")
        det_rate((got as uword) * SIZE, tlast - t0)
        if got == 0 or bad != 0
            return FAIL
        return PASS
    }

    ; listen, have the server connect back, accept
    sub t_listen() -> ubyte {
        uword port = cfg.port + 2
        ubyte lfd = socket.create(socket.SOCK_STREAM)
        if not socket.listen(lfd, port) {
            det_errno()
            det(" ")
            det_ascii(socket.driver_status())
            if socket.errno == socket.EOPNOTSUPP
                return SKIP
            return FAIL
        }
        ubyte cfd = open_ok(cmd_num("connectback", port))
        if cfd == socket.INVALID_SOCKET
            return FAIL
        ; with one connection (mega-ip) the server's connection back needs
        ; it: the server connects back without the command connection
        if socket.MAX_CONNECTIONS == 1
            void socket.close(cfd)
        uword t0 = socket.jiffies()
        ubyte fd
        repeat {
            fd = socket.accept(lfd)
            if fd != socket.INVALID_SOCKET
                break
            if socket.errno != socket.EWOULDBLOCK {
                det("accept: ")
                det_errno()
                return FAIL
            }
            if socket.jiffies() - t0 > 10 * 60 {
                det("no connection")
                return FAIL
            }
        }
        if socket.recv_line(fd, line, len(line) - 1) == socket.SOCKET_ERROR {
            det("no hello: ")
            det_errno()
            return FAIL
        }
        det_ascii(line)
        if not strings.startswith(line, iso:"HELLO")
            return FAIL
        return PASS
    }
}
