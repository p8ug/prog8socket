;
; xmemtest - p8p8's xmem and xstream (the REU shared by name) with the
; socket library: a download received into a stream in the REU, read back
; and checked, timed against the same download into main memory only.
;
; Results go to tools/nettestd.py like nettest's (RESULT lines, then DONE),
; so tools/c64u_nettest.sh runs it:
;
;   C64U_HOST=192.168.1.64 make run-xmemtest
;
; demo/xmemtestovl.p8 is the same with the download and check code in an
; overlay, so the overlays and the stream share the REU.
;
; "kept region" leaves a counter in a kept region (xmem.keep): it is 1 on
; the first run after the REU was empty and goes up by one each run, also
; over a reset.
;
%zeropage basicsafe
%import textio
%import conv
%import strings
%import xmem
%import xstream
%import socket_platform
%import nettest_config

main {
    const ubyte PASS = 0
    const ubyte FAIL = 1
    const ubyte SKIP = 2
    const long DOWNLOAD = 262144        ; bytes, 4 REU banks
    const long STREAM_SIZE = 393216

    str detail = "?" * 100
    str msg = "?" * 160
    str line = "?" * 80
    ubyte logfd = socket.INVALID_SOCKET
    ubyte passed
    ubyte failed
    ubyte skipped
    bool have_reu
    bool have_stream

    ubyte[xstream.STATE] download
    ; recv() and 1k stream blocks (an if, not max(): p8c does not fold max() yet)
    const uword RXBUF_SZ = if socket.MAX_RECV > 1024 socket.MAX_RECV else 1024
    uword rxbuf = memory("rxbuf", RXBUF_SZ, 0)

    sub start() {
        txt.lowercase()
        txt.print("xmemtest: xmem and xstream with sockets\n\n")
        detail[0] = 0
        if not socket.init() {
            txt.print("no network\n")
            return
        }
        defer socket.close_all()
        logfd = open_cmd("ping")
        if logfd == socket.INVALID_SOCKET
            txt.print("(no server: results on screen only)\n")

        run("reu found", t_init())
        run("kept region", t_kept())
        run("stream open", t_open())
        run("stream bounds", t_bounds())
        void xwork.download(false)          ; warm-up: a new connection starts slowly
        detail[0] = 0
        run("download, main only", xwork.download(false))
        run("download to stream", xwork.download(true))
        run("download, main only again", xwork.download(false))
        run("stream read back", xwork.verify())
        run("stream read at offset", xwork.verify_at(65530))
        run("stream past 64k bank", xwork.verify_at(131070))

        void strings.copy("done ", msg)
        void strings.append(msg, conv.str_ub(passed))
        void strings.append(msg, " ")
        void strings.append(msg, conv.str_ub(failed))
        void strings.append(msg, " ")
        void strings.append(msg, conv.str_ub(skipped))
        log_send()
        if logfd != socket.INVALID_SOCKET
            void socket.recv_line(logfd, line, len(line) - 1)
        txt.print("\npassed ")
        txt.print_ub(passed)
        txt.print(" failed ")
        txt.print_ub(failed)
        txt.nl()
    }

    ; ------------------------------------------------------------------
    ; tests
    ; ------------------------------------------------------------------

    sub t_init() -> ubyte {
        have_reu = xmem.init()
        if not have_reu {
            det("no reu")
            return FAIL
        }
        detn(xmem.size_kb())
        det(" kb, base bank ")
        detn(xmem.base_bank)
        det(", free ")
        detl(xmem.free())
        return PASS
    }

    sub t_kept() -> ubyte {
        if not have_reu
            return SKIP
        ubyte[4] counter
        long at = xmem.keep("sockruns", 256)
        if at == 0 {
            det("keep failed")
            return FAIL
        }
        bool was_found = xmem.found
        if was_found {
            xmem.fetch(&counter, at, 4)
            if xmem.region_id != 4711 or xmem.region_used != 4 {
                det("bad entry: id ")
                detn(xmem.region_id)
                return FAIL
            }
        }
        else
            pokel(&counter, 0)
        pokel(&counter, peekl(&counter) + 1)
        xmem.stash(&counter, at, 4)
        xmem.set_used("sockruns", 4, 4711)
        det("run ")
        detl(peekl(&counter))
        det(" at $")
        det(conv.str_ulhex(at))
        return PASS
    }

    sub t_open() -> ubyte {
        if not have_reu
            return SKIP
        have_stream = xstream.open(&download, "sockdl", STREAM_SIZE)
        if not have_stream {
            det("no room")
            return FAIL
        }
        long at = xmem.find("sockdl")
        det("at $")
        det(conv.str_ulhex(at))
        ; the area: the catalog ($1000 bytes), then $1000 per overlay (overlay
        ; n at n * $1000); the stream must lie behind both
        long used = ((overlay_count() as long) + 1) * $1000
        det(", catalog+overlays ")
        detl(used)
        if at < (xmem.base_bank as long) * $10000 + used {
            det(" overlaps")
            return FAIL
        }
        return PASS
    }

    sub t_bounds() -> ubyte {
        if not have_stream
            return SKIP
        ubyte errors = 0
        xstream.clear(&download)
        if xstream.read(&download, 0, rxbuf, 10) != 0
            errors++
        @(rxbuf) = 11
        @(rxbuf+1) = 22
        @(rxbuf+2) = 33
        if not xstream.append(&download, rxbuf, 3)
            errors++
        if xstream.length(&download) != 3
            errors++
        @(rxbuf) = 0
        @(rxbuf+1) = 0
        if xstream.read(&download, 1, rxbuf, 10) != 2 or @(rxbuf) != 22 or @(rxbuf+1) != 33
            errors++
        if xstream.room(&download) != STREAM_SIZE - 3
            errors++
        ; does not fit: nothing appended
        xstream.truncate(&download, 0)
        uword chunks = 0
        while xstream.append(&download, rxbuf, 1024)
            chunks++
        if chunks != lsw(STREAM_SIZE / 1024) or xstream.length(&download) != STREAM_SIZE
            errors++
        if xstream.append(&download, rxbuf, 1)
            errors++
        xstream.clear(&download)
        detn(errors)
        det(" errors")
        if errors == 0
            return PASS
        return FAIL
    }

    ; ------------------------------------------------------------------
    ; results
    ; ------------------------------------------------------------------

    sub run(str name, ubyte result) {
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
        txt.spc()
        txt.print(detail)
        txt.nl()
        void strings.copy("result ", msg)
        void strings.append(msg, name)
        when result {
            PASS -> void strings.append(msg, " pass ")
            SKIP -> void strings.append(msg, " skip ")
            else -> void strings.append(msg, " fail ")
        }
        void strings.append(msg, detail)
        log_send()
        detail[0] = 0
    }

    sub det(uword text) {
        if strings.length(detail) + strings.length(text) < len(detail) - 1
            void strings.append(detail, text)
    }

    sub detn(uword value) {
        det(conv.str_uw(value))
    }

    ; the highest overlay number of this program, 0 without overlays
    ; (p8_overlay_count: p8p8 defines it for library code, docs/TARGETS.md)
    asmsub overlay_count() -> ubyte @A {
        %asm {{
            lda  #p8_overlay_count
            rts
        }}
    }

    sub detl(long value) {
        det(conv.str_l(value))
    }

    sub det_errno() {
        det("errno ")
        detn(socket.errno)
    }

    ; bytes and jiffies as "<n> bytes, <rate> b/s"
    sub det_rate(long total, uword jiffies) {
        detl(total)
        det(" bytes, ")
        if jiffies == 0
            jiffies = 1
        detl(total * 60 / jiffies)
        det(" b/s")
    }

    sub log_send() {
        if logfd == socket.INVALID_SOCKET
            return
        if not send_line(logfd, msg) {
            void socket.close(logfd)
            logfd = socket.INVALID_SOCKET
        }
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

    sub open_cmd(uword cmd) -> ubyte {
        ubyte fd = socket.create(socket.SOCK_STREAM)
        if not socket.connect(fd, cfg.server, cfg.port) {
            void socket.close(fd)
            return socket.INVALID_SOCKET
        }
        if not send_line(fd, cmd) or socket.recv_line(fd, line, len(line) - 1) == socket.SOCKET_ERROR {
            void socket.close(fd)
            return socket.INVALID_SOCKET
        }
        return fd
    }
}

; The download and the checks: in an overlay in demo/xmemtestovl.p8.
xwork {
    ubyte phase                 ; pattern byte expected next (0-250)
    uword errors

    ; SOURCE pattern into rxbuf, and with to_stream appended to the stream
    sub download(bool to_stream) -> ubyte {
        if to_stream {
            if not main.have_stream
                return main.SKIP
            xstream.clear(&main.download)
        }
        void strings.copy("source ", main.msg)
        void strings.append(main.msg, conv.str_l(main.DOWNLOAD))
        ubyte fd = main.open_cmd(main.msg)
        if fd == socket.INVALID_SOCKET or main.line[0] != iso:'O' {
            main.det("no source")
            return main.FAIL
        }
        long total = 0
        bool full = false
        uword t0 = cbm.RDTIM16()
        repeat {
            uword got = socket.recv_wait(fd, main.rxbuf, socket.MAX_RECV)
            if got == socket.SOCKET_ERROR {
                main.det_errno()
                main.det(" ")
                break
            }
            if got == 0
                break
            if to_stream and not xstream.append(&main.download, main.rxbuf, got)
                full = true
            total += got
        }
        uword jiffies = cbm.RDTIM16() - t0
        void socket.close(fd)
        main.det_rate(total, jiffies)
        if full {
            main.det(" stream full")
            return main.FAIL
        }
        if total != main.DOWNLOAD
            return main.FAIL
        if to_stream and xstream.length(&main.download) != total {
            main.det(" length ")
            main.detl(xstream.length(&main.download))
            return main.FAIL
        }
        return main.PASS
    }

    ; the whole stream back, compared with the pattern
    sub verify() -> ubyte {
        if not main.have_stream or xstream.length(&main.download) == 0
            return main.SKIP
        phase = 0
        errors = 0
        long position = 0
        uword t0 = cbm.RDTIM16()
        repeat {
            uword got = xstream.read(&main.download, position, main.rxbuf, 1024)
            if got == 0
                break
            check(got)
            position += got
        }
        uword jiffies = cbm.RDTIM16() - t0
        main.det_rate(position, jiffies)
        main.det(", bad ")
        main.detn(errors)
        if errors == 0 and position == main.DOWNLOAD
            return main.PASS
        return main.FAIL
    }

    ; 600 bytes from position on, which crosses a 64 KB bank of the stream
    sub verify_at(long position) -> ubyte {
        if not main.have_stream or xstream.length(&main.download) <= position
            return main.SKIP
        phase = lsb(position - (position / 251) * 251)
        errors = 0
        uword got = xstream.read(&main.download, position, main.rxbuf, 600)
        check(got)
        main.detn(got)
        main.det(" bytes, bad ")
        main.detn(errors)
        if errors == 0 and got == 600
            return main.PASS
        return main.FAIL
    }

    sub check(uword count) {
        uword i
        for i in 0 to count - 1 {
            if @(main.rxbuf + i) != phase
                errors++
            phase++
            if phase == 251
                phase = 0
        }
    }
}
