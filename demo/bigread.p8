;
; bigread - does the Ultimate's firmware answer a READ_SOCKET of more than
; one reply block (892 bytes) with Data More blocks?
;
; C64 / C128 only: it calls the UCI layer (socket_uci_hw) directly, past
; socket.recv()'s MAX_RECV cap.  Talks to tools/nettestd.py like nettest:
; 'C64U_HOST=<address> make run-bigread'.
;
; For each read it reports the firmware's status, the length in the reply
; header, the bytes that arrived, how many Data More blocks the driver
; followed and how many bytes did not fit its buffer, and whether the bytes
; are the server's pattern (byte k of a stream or datagram is k % 251).
; After a TCP read the rest of the stream is read with recv(), to see that
; nothing was lost.
;

%zeropage basicsafe
%import textio
%import conv
%import strings
%import socket_platform
%import nettest_config

main {
    const ubyte PAT = 251
    const uword WAIT = 60               ; jiffies for the data to be queued
    const uword BENCH_KB = 256          ; per timed download
    const uword ONE_BLOCK = socket_uci_hw.DATA_QUEUE_SZ - 4     ; 892

    ubyte passed
    ubyte failed
    ubyte logfd = socket.INVALID_SOCKET
    uword rxbuf = memory("rxbuf", 4096, 256)

    str line   = "?" * 100
    str msg    = "?" * 160
    str detail = "?" * 120

    sub start() {
        txt.lowercase()
        txt.print("bigread: reads over one uci block\n")
        if not socket.init() {
            txt.print("no network hardware\n")
            return
        }
        defer socket.close_all()
        logfd = open_cmd("ping")

        tcp_read("tcp 1400 buffer", 1400, 1400, false)
        tcp_read("tcp 1400 direct", 1400, 1400, true)
        tcp_read("tcp 1472 buffer", 2000, 1472, false)
        too_big()
        udp_read("udp 1400 buffer", 1400, 1472, false)
        udp_read("udp 1472 direct", 1472, 1472, true)
        bench("warm-up", 892, 64)
        bench("bench 892", 892, BENCH_KB)
        bench("bench 1472", 1472, BENCH_KB)
        bench("bench 892 again", 892, BENCH_KB)
        bench("bench 1472 again", 1472, BENCH_KB)

        txt.print("\npassed ")
        txt.print_ub(passed)
        txt.print(" failed ")
        txt.print_ub(failed)
        txt.nl()
        void strings.copy("log ", msg)
        void strings.append(msg, socket.driver_stats())
        log_send()
        void strings.copy("done ", msg)
        void strings.append(msg, conv.str_ub(passed))
        void strings.append(msg, " ")
        void strings.append(msg, conv.str_ub(failed))
        void strings.append(msg, " 0")
        log_send()
        if logfd != socket.INVALID_SOCKET
            void socket.recv_line(logfd, line, len(line) - 1)
    }

    ; The server sends 'total' bytes on a TCP connection; one READ_SOCKET
    ; asks for 'ask' of them, the rest is read with recv().
    sub tcp_read(uword name, uword total, uword ask, bool direct) {
        detail[0] = 0
        void strings.copy("source ", msg)
        void strings.append(msg, conv.str_uw(total))
        ubyte fd = open_cmd(msg)
        if fd == socket.INVALID_SOCKET or not strings.startswith(line, iso:"OK") {
            det("no source")
            report(name, false)
            return
        }
        sys.wait(WAIT)
        uword got = big_read(socket.sock_handle[fd], ask, direct)
        if got == $ffff {
            report(name, false)
            void socket.close(fd)
            return
        }
        ; the rest of the stream must follow on
        uword rest = 0
        uword bad = 0
        repeat {
            uword n = socket.recv_wait(fd, rxbuf, socket.MAX_RECV)
            if n == socket.SOCKET_ERROR or n == 0
                break
            bad += check(rxbuf, n, got + rest)
            rest += n
        }
        void socket.close(fd)
        det(" rest ")
        detn(rest)
        if bad != 0 {
            det(" bad ")
            detn(bad)
        }
        report(name, got > ONE_BLOCK and got + rest == total and bad == 0)
    }

    ; a read of 1473 bytes is refused (status 82, out of range)
    sub too_big() {
        detail[0] = 0
        ubyte fd = open_cmd("source 2000")
        if fd == socket.INVALID_SOCKET {
            det("no source")
            report("tcp 1473 refused", false)
            return
        }
        sys.wait(WAIT)
        void big_read(socket.sock_handle[fd], 1473, true)
        ubyte st = socket_uci_hw.status_code
        ; the connection still works
        uword n = socket.recv_wait(fd, rxbuf, socket.MAX_RECV)
        det(" then ")
        detn(n)
        void socket.close(fd)
        report("tcp 1473 refused", st == socket_uci_hw.S_OUT_OF_RANGE and n != 0 and n != socket.SOCKET_ERROR)
    }

    ; download 'kb' KB with READ_SOCKETs of up to 'ask' bytes, straight into
    ; rxbuf, without looking at the data (the other tests check it)
    sub bench(uword name, uword ask, uword kb) {
        detail[0] = 0
        long want = (kb as long) * 1024
        void strings.copy("source ", msg)
        void strings.append(msg, conv.str_l(want))
        ubyte fd = open_cmd(msg)
        if fd == socket.INVALID_SOCKET {
            det("no source")
            report(name, false)
            return
        }
        ubyte handle = socket.sock_handle[fd]
        long total = 0
        uword reads = 0
        uword empty = 0
        uword t0 = cbm.RDTIM16()
        repeat {
            uword n = socket_uci_hw.read_socket_into(handle, rxbuf, ask)
            reads++
            when socket_uci_hw.status_code {
                0 -> {
                    if n == $ffff
                        empty++
                    else
                        total += n
                }
                socket_uci_hw.S_NO_DATA -> empty++
                else -> break
            }
            if total == want
                break
        }
        uword jiffies = cbm.RDTIM16() - t0
        void socket.close(fd)
        if jiffies == 0
            jiffies = 1
        det(conv.str_l(total))
        det(" in ")
        detn(jiffies)
        det(" jif, ")
        det(conv.str_l(total * 60 / jiffies))
        det(" b/s, reads ")
        detn(reads)
        det(" empty ")
        detn(empty)
        report(name, total == want)
    }

    ; The server sends one datagram of 'size' bytes; one READ_SOCKET asks
    ; for 'ask' bytes.
    sub udp_read(uword name, uword size, uword ask, bool direct) {
        detail[0] = 0
        ubyte fd = socket.create(socket.SOCK_DGRAM)
        if fd == socket.INVALID_SOCKET or not socket.connect(fd, cfg.server, cfg.port) {
            det("udp: ")
            det(socket.strerror(socket.errno))
            report(name, false)
            return
        }
        void strings.copy(iso:"U:SEND 1 ", msg)
        void strings.append(msg, conv.str_uw(size))
        void socket.send(fd, msg, strings.length(msg))
        sys.wait(WAIT)
        uword got = big_read(socket.sock_handle[fd], ask, direct)
        void socket.close(fd)
        report(name, got == size)
    }

    ; One READ_SOCKET of 'ask' bytes, into the driver's buffer or straight
    ; into rxbuf.  Returns the payload bytes that arrived (pattern checked
    ; from offset 0), or $ffff; the numbers go to the detail text.
    sub big_read(ubyte handle, uword ask, bool direct) -> uword {
        uword more0 = socket_uci_hw.count_more
        uword drop0 = socket_uci_hw.count_dropped
        uword hdr
        uword got
        uword buf
        if direct {
            hdr = socket_uci_hw.read_socket_into(handle, rxbuf, ask)
            got = socket_uci_hw.payload_len
            buf = rxbuf
        } else {
            hdr = socket_uci_hw.read_socket(handle, ask)
            got = 0
            if socket_uci_hw.data_len >= 2
                got = socket_uci_hw.data_len - 2
            buf = socket_uci_hw.data + 2
        }
        if socket_uci_hw.data_len >= 2
            hdr = mkword(socket_uci_hw.data[1], socket_uci_hw.data[0])
        det("st ")
        detn(socket_uci_hw.status_code)
        det(" hdr ")
        detn(hdr)
        det(" got ")
        detn(got)
        det(" more ")
        detn(socket_uci_hw.count_more - more0)
        det(" drop ")
        detn(socket_uci_hw.count_dropped - drop0)
        if socket_uci_hw.data_len < 2 or hdr == $ffff
            return $ffff
        uword bad = check(buf, got, 0)
        if bad != 0 {
            det(" bad ")
            detn(bad)
        }
        return got
    }

    ; bytes of buf[0..n) that are not the pattern from stream offset 'at'
    sub check(uword buf, uword n, uword at) -> uword {
        ubyte p = (at % PAT) as ubyte
        uword bad = 0
        if n == 0
            return 0
        uword i
        for i in 0 to n - 1 {
            if buf[i] != p
                bad++
            p++
            if p == PAT
                p = 0
        }
        return bad
    }

    sub report(uword name, bool ok) {
        txt.print(name)
        if ok {
            passed++
            txt.print(": pass ")
        } else {
            failed++
            txt.print(": FAIL ")
        }
        txt.print(detail)
        txt.nl()
        void strings.copy("result ", msg)
        void strings.append(msg, name)
        if ok
            void strings.append(msg, " pass ")
        else
            void strings.append(msg, " fail ")
        void strings.append(msg, detail)
        log_send()
    }

    sub det(uword text) {
        if strings.length(detail) + strings.length(text) < len(detail) - 1
            void strings.append(detail, text)
    }

    sub detn(uword value) {
        det(conv.str_uw(value))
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

    ; connect, send a command line, read the reply into 'line'
    sub open_cmd(uword cmd) -> ubyte {
        ubyte fd = socket.create(socket.SOCK_STREAM)
        if fd == socket.INVALID_SOCKET
            return fd
        if not socket.connect(fd, cfg.server, cfg.port) or not send_line(fd, cmd)
                or socket.recv_line(fd, line, len(line) - 1) == socket.SOCKET_ERROR {
            void socket.close(fd)
            return socket.INVALID_SOCKET
        }
        return fd
    }
}
