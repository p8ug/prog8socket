;
; ziprobe - what the ZiModem on the X16 serial card really says, before the
; ZiModem driver is written (docs/serial-design.md, "First experiments").
;
; Needs tools/nettestd.py on the host built in (make SERVER=... PORT=...):
;     python3 tools/nettestd.py --port 6464
; It runs a fixed list of experiments and records every byte the modem
; sends back, as text: printable bytes as they are, CR as <cr>, LF as <lf>
; (and a new line), anything else as <xx>.  Each capture also says how
; many bytes came and how many jiffies the first one took.  All of it goes
; to the screen and to ziprobe.txt on the SD card (caly download
; ziprobe.txt).  After the list it is a small terminal: what you type goes
; to the modem (RETURN sends CR), what comes back is shown the same way;
; F1 sends an XON, STOP quits.
;
; It does not parse any reply: the point is to see them.  Only built for
; the X16 (socket_uart_platform.p8).
;

%import textio
%import conv
%import strings
%import filelog
%import nettest_config
%import socket_uart_platform
%zeropage basicsafe

main {
    const uword CAP_SZ = 4096
    uword cap = memory("ziprobe_cap", CAP_SZ, 0)
    uword cap_n
    uword cap_first                         ; jiffies to the first byte
    ; packet payloads taken out of captures (binary tests)
    const uword PAY_SZ = 1024
    uword pay = memory("ziprobe_pay", PAY_SZ, 0)
    uword pay_n
    uword pk_i                              ; parser position in cap
    ubyte[100] lbuf                         ; a line of the dump (ascii)
    ubyte lbuf_n
    str hostport = "?" * 40                 ; host:port (ascii)
    str cmd = "?" * 80                      ; a command being built (ascii)

    const ubyte XON = $11

    sub start() {
        txt.lowercase()
        void filelog.start("ziprobe.txt")
        say(iso:"ziprobe: zimodem on the x16 serial card (run 4)")
        uword modem = find_modem()
        if modem == 0 {
            say(iso:"no uart answers AT with OK")
            return
        }
        conv_hex(iso:"zimodem at $", modem)
        void socket_uart.init(modem, socket_uart.B115200)
        ; CTS is not trusted until ZiModem is back in RTS/CTS mode: a
        ; previous run may have left it in XON/XOFF mode
        socket_uart.auto_flow(false)
        void strings.copy(cfg.server, hostport)
        void strings.append(hostport, iso:":")
        void strings.append(hostport, conv.str_uw(cfg.port))

        hello()
        connect_one()
        send_forms()
        packets_and_close()
        two_connections()
        pull_mode()
        send_sizes()
        binary_push()
        binary_pull()
        finish()
        terminal()
    }

    ; --- finding the modem ------------------------------------------------

    ; every UART in the expansion I/O area; the first that answers AT with
    ; OK at 115200 baud is the modem
    sub find_modem() -> uword {
        head(iso:"0 uarts")
        uword modem = 0
        uword at = socket_uart.find(socket_uart.SCAN_FIRST)
        while at != 0 {
            conv_hex(iso:"uart at $", at)
            if modem == 0 and answers_at(at)
                modem = at
            at = socket_uart.find(at + 8)
        }
        return modem
    }

    sub answers_at(uword at) -> bool {
        void socket_uart.init(at, socket_uart.B115200)
        socket_uart.auto_flow(false)
        socket_uart.put(3)
        capture(20, 30)
        at_wait(iso:"AT", 20, 60)
        uword i
        for i in 1 to cap_n - 1 {
            if cap_n < 2
                break
            if cap[i - 1] == iso:'O' and cap[i] == iso:'K'
                return true
        }
        return false
    }

    sub conv_hex(uword s, uword value) {
        lbuf_n = 0
        add_str(s)
        add_str(conv.str_uwhex(value))
        flush()
    }

    ; --- the experiments -------------------------------------------------

    sub hello() {
        head(iso:"1 hello: ctrl-c, ATZ, identity, settings")
        show_cts()
        socket_uart.put(3)
        capture(30, 120)
        at_wait(iso:"ATZ", 30, 300)
        at(iso:"ATI")
        at(iso:"ATI5")
        at(iso:"ATS40?")
        at(iso:"ATS45?")
    }

    ; RTS/CTS flow control and packets on (the X16 build of ZiModem starts
    ; with packets held back, and ATF0 does not let them go; AT&K3 does)
    sub rtscts() {
        at(iso:"AT&K3")
        show_cts()
        if socket_uart.cts() {
            socket_uart.auto_flow(true)
            say(iso:"-- auto rts/cts on")
        } else
            say(iso:"-- cts is off: auto rts/cts stays off")
    }

    sub connect_one() {
        head(iso:"2 setup (AT&K3), connect in command mode")
        at(iso:"ATE0V1Q0X1S45=0")
        rtscts()
        connect()
        at(iso:"ATC0")
    }

    sub send_forms() {
        head(iso:"3 sending: ATT\"PING\", ATT5 PING<lf>, ATT6 PING<cr><lf> (3 PONGs?)")
        at(iso:"ATT\"PING\"")
        att_raw(iso:"PING\x0a", 5)
        capture(30, 180)
        att_raw(iso:"PING\x0d\x0a", 6)
        capture(30, 180)
    }

    sub packets_and_close() {
        head(iso:"4 300 bytes in packets, then the server closes")
        at_wait(iso:"ATT\"SOURCE 300\"", 60, 600)
        at(iso:"ATC0")
    }

    sub two_connections() {
        head(iso:"5 two connections: HOLD on one, SOURCE on the other")
        connect()
        send_cmd(iso:"ATT\"HOLD 1500\"")
        connect()
        send_cmd(iso:"ATT\"SOURCE 300\"")
        capture(120, 900)
        at(iso:"ATC0")
    }

    sub pull_mode() {
        head(iso:"6 pull mode (ATF3): one XON, one packet?")
        socket_uart.auto_flow(false)
        at(iso:"ATF3")
        show_cts()
        connect()
        at_wait(iso:"ATT\"SOURCE 600\"", 60, 180)
        say(iso:"-- no XON yet, anything?")
        capture(30, 120)
        repeat 10 {
            say(iso:"-- XON")
            socket_uart.put(XON)
            capture(10, 60)
        }
        at(iso:"ATC0")
        say(iso:"-- XON for the listing?")
        socket_uart.put(XON)
        capture(10, 60)
        rtscts()
    }

    sub send_sizes() {
        head(iso:"7 ATTn sizes into an ECHO connection: 200, then 600")
        connect()
        at_wait(iso:"ATT\"ECHO\"", 30, 180)
        att_fill(iso:'x', 200)
        capture(60, 300)
        att_fill(iso:'y', 600)
        capture(60, 600)
        at(iso:"ATH")
    }

    ; ATT256 with every byte value into an ECHO connection: what comes back?
    sub binary_push() {
        head(iso:"9 binary echo, rts/cts (AT&K3): ATT256 of 0..255")
        connect()
        at_wait(iso:"ATT\"ECHO\"", 30, 180)
        att_pattern(256)
        pay_n = 0
        capture_quiet(60, 600)
        extract()
        check_pattern()
        at(iso:"ATH")
    }

    sub binary_pull() {
        head(iso:"10 binary echo, pull (ATF3): ATT256 of 0..255, XON per packet")
        connect()
        at_wait(iso:"ATT\"ECHO\"", 30, 180)
        socket_uart.auto_flow(false)
        at(iso:"ATF3")
        att_pattern(256)
        capture(30, 120)                    ; the OK
        pay_n = 0
        repeat 6 {
            socket_uart.put(XON)
            capture_quiet(10, 60)
            extract()
        }
        check_pattern()
        rtscts()
        at(iso:"ATH")
    }

    ; ATTn, then bytes 0, 1, 2, ... (low byte of the index)
    sub att_pattern(uword n) {
        void strings.copy(iso:"ATT", cmd)
        void strings.append(cmd, conv.str_uw(n))
        send_cmd(cmd)
        uword i
        for i in 0 to n - 1
            socket_uart.put(lsb(i))
    }

    ; capture, but show only the byte count (extract() shows the rest)
    sub capture_quiet(ubyte idle, uword most) {
        quiet = true
        capture(idle, most)
        quiet = false
    }
    bool quiet

    ; take the packets' payloads out of cap into pay; show the other lines
    ; (OK, NO CARRIER, packet headers)
    sub extract() {
        pk_i = 0
        while pk_i < cap_n {
            if cap[pk_i] == iso:'[' {
                uword start = pk_i
                pk_i++
                void pk_num()               ; id
                uword size = pk_num()
                void pk_num()               ; crc8
                skip_line()
                show_range(start, pk_i)
                repeat size {
                    if pk_i >= cap_n
                        break
                    if pay_n < PAY_SZ {
                        pay[pay_n] = cap[pk_i]
                        pay_n++
                    }
                    pk_i++
                }
            } else {
                uword start2 = pk_i
                skip_line()
                show_range(start2, pk_i)
            }
        }
    }

    ; a decimal number after spaces
    sub pk_num() -> uword {
        while pk_i < cap_n and cap[pk_i] == iso:' '
            pk_i++
        uword v = 0
        while pk_i < cap_n and cap[pk_i] >= iso:'0' and cap[pk_i] <= iso:'9' {
            v = v * 10 + (cap[pk_i] - iso:'0')
            pk_i++
        }
        return v
    }

    ; to just after the next LF
    sub skip_line() {
        while pk_i < cap_n {
            pk_i++
            if cap[pk_i - 1] == 10
                break
        }
    }

    sub show_range(uword from, uword upto) {
        lbuf_n = 0
        add_str(iso:"   ")
        while from < upto {
            ubyte b = cap[from]
            if b == 13
                add_str(iso:"<cr>")
            else if b == 10
                add_str(iso:"<lf>")
            else if b >= 32 and b < 127
                add_byte(b)
            else {
                add_byte(iso:'<')
                add_str(conv.str_ubhex(b))
                add_byte(iso:'>')
            }
            from++
        }
        flush()
    }

    ; pay should be 0, 1, 2, ... 255: say which values are missing or extra
    sub check_pattern() {
        conv_line(iso:"payload bytes: ", pay_n)
        ubyte expect = 0
        uword got = 0
        uword problems = 0
        uword i
        for i in 0 to pay_n - 1 {
            if pay_n == 0
                break
            ubyte b = pay[i]
            if b == expect {
                expect++
                got++
            } else {
                problems++
                lbuf_n = 0
                if b > expect {
                    add_str(iso:"missing ")
                    add_str(conv.str_ubhex(expect))
                    if b - 1 != expect {
                        add_str(iso:"..")
                        add_str(conv.str_ubhex(b - 1))
                    }
                    expect = b + 1
                    got++
                } else {
                    add_str(iso:"extra ")
                    add_str(conv.str_ubhex(b))
                }
                add_str(iso:" at ")
                add_str(conv.str_uw(i))
                flush()
                if problems > 20
                    break
            }
        }
        if got == 256 and pay_n == 256
            say(iso:"binary: all 256 values came back in order")
        else
            conv_line(iso:"binary: in order: ", got)
    }

    sub finish() {
        head(iso:"8 all closed?")
        at(iso:"ATC0")
        conv_line(iso:"uart overruns: ", socket_uart.overruns)
        conv_line(iso:"uart stalls (cts off 1 s): ", socket_uart.stalls)
        show_cts()
        head(iso:"done")
    }

    sub show_cts() {
        say(if socket_uart.cts() iso:"-- cts on" else iso:"-- cts off")
    }

    ; --- sending ----------------------------------------------------------

    sub send_str(uword s) {
        while @(s) != 0 {
            socket_uart.put(@(s))
            s++
        }
    }

    ; a command line (CR at the end), logged, without waiting for a reply
    sub send_cmd(uword s) {
        lbuf_n = 0
        add_str(iso:">> ")
        add_str(s)
        flush()
        send_str(s)
        socket_uart.put(13)
    }

    ; a command and its reply (up to 3 s, ends after 1/3 s of quiet)
    sub at(uword s) {
        at_wait(s, 20, 180)
    }

    sub at_wait(uword s, ubyte idle, uword most) {
        send_cmd(s)
        capture(idle, most)
    }

    ; ATC"host:port" to nettestd
    sub connect() {
        void strings.copy(iso:"ATC\"", cmd)
        void strings.append(cmd, hostport)
        void strings.append(cmd, iso:"\"")
        at_wait(cmd, 30, 600)
    }

    ; ATTn, then n bytes from data (no reply read here)
    sub att_raw(uword data, uword n) {
        void strings.copy(iso:"ATT", cmd)
        void strings.append(cmd, conv.str_uw(n))
        send_cmd(cmd)
        repeat n {
            socket_uart.put(@(data))
            data++
        }
    }

    ; ATTn, then n copies of ch
    sub att_fill(ubyte ch, uword n) {
        void strings.copy(iso:"ATT", cmd)
        void strings.append(cmd, conv.str_uw(n))
        send_cmd(cmd)
        repeat n
            socket_uart.put(ch)
    }

    ; --- receiving ----------------------------------------------------------

    ; take what the modem sends: wait up to `most` jiffies for the first
    ; byte, stop after `idle` jiffies without one; then show it
    sub capture(ubyte idle, uword most) {
        cap_n = 0
        cap_first = $ffff
        uword t0 = cbm.RDTIM16()
        uword last = t0
        uword now
        repeat {
            if socket_uart.can_read() {
                ubyte b = socket_uart.get()
                now = cbm.RDTIM16()
                if cap_n < CAP_SZ {
                    cap[cap_n] = b
                    cap_n++
                }
                if cap_first == $ffff
                    cap_first = now - t0
                last = now
            } else {
                now = cbm.RDTIM16()
                if cap_first != $ffff and now - last >= idle
                    break
                if now - t0 >= most
                    break
            }
        }
        dump()
    }

    sub dump() {
        if quiet {
            conv_line(iso:"<< bytes: ", cap_n)
            return
        }
        lbuf_n = 0
        add_str(iso:"<< ")
        add_str(conv.str_uw(cap_n))
        add_str(iso:" bytes")
        if cap_first != $ffff {
            add_str(iso:", first after ")
            add_str(conv.str_uw(cap_first))
            add_str(iso:" jif")
        }
        flush()
        uword i
        for i in 0 to cap_n - 1 {
            if cap_n == 0
                break                       ; (0 to $ffff otherwise)
            ubyte b = cap[i]
            if b == 13
                add_str(iso:"<cr>")
            else if b == 10 {
                add_str(iso:"<lf>")
                flush()
            } else if b >= 32 and b < 127
                add_byte(b)
            else {
                add_byte('<')
                add_str(conv.str_ubhex(b))
                add_byte('>')
            }
            if lbuf_n > 72
                flush()
        }
        if lbuf_n != 0
            flush()
    }

    ; --- output: lines are ascii; the screen gets them as petscii -----------

    sub add_byte(ubyte b) {
        if lbuf_n < len(lbuf) - 1 {
            lbuf[lbuf_n] = b
            lbuf_n++
        }
    }

    sub add_str(uword s) {
        while @(s) != 0 {
            add_byte(@(s))
            s++
        }
    }

    sub flush() {
        lbuf[lbuf_n] = 0
        say(&lbuf)
        lbuf_n = 0
    }

    sub say(uword s) {
        uword p = s
        while @(p) != 0 {
            ubyte c = @(p)
            if c >= $61 and c <= $7a
                c -= $20
            else if c >= $41 and c <= $5a
                c += $80
            txt.chrout(c)
            p++
        }
        txt.nl()
        void filelog.line(s)
    }

    sub head(uword s) {
        lbuf_n = 0
        add_str(iso:"== ")
        add_str(s)
        flush()
    }

    sub conv_line(uword s, uword value) {
        lbuf_n = 0
        add_str(s)
        add_str(conv.str_uw(value))
        flush()
    }

    ; --- the terminal ---------------------------------------------------------

    sub terminal() {
        say(iso:"terminal: type to the modem, f1 sends xon, stop quits")
        lbuf_n = 0
        repeat {
            ubyte k = cbm.GETIN2()
            if k == 3                       ; STOP
                break
            if k == $85                     ; F1
                socket_uart.put(XON)
            else if k != 0 {
                if k >= $41 and k <= $5a
                    k += $20
                else if k >= $c1 and k <= $da
                    k -= $80
                socket_uart.put(k)
            }
            if socket_uart.can_read() {
                ; show what came as soon as it stops coming
                capture(10, 10)
            }
        }
        say(iso:"bye")
    }
}
