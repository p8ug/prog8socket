;
; zibaud - how ZiModem's ATB changes the serial speed (docs/serial-design.md).
;
; Finds the modem at any of 115200 / 230400 / 460800 / 921600 baud (AT ->
; OK), then for each speed: ATB<rate>, what comes back at the old speed,
; the UART switched, what comes then, and whether AT answers.  Ends back
; at 115200.  Everything to the screen and to zibaud.txt on the SD card.
; Only built for the X16.
;

%import textio
%import conv
%import strings
%import filelog
%import socket_uart_platform
%zeropage basicsafe

main {
    uword[] divisors = [socket_uart.B115200, socket_uart.B230400, socket_uart.B460800, socket_uart.B921600]
    str[] rates = [iso:"115200", iso:"230400", iso:"460800", iso:"921600"]
    ubyte[200] cap
    ubyte cap_n
    ubyte[100] lbuf
    ubyte lbuf_n
    str cmd = "?" * 20

    sub start() {
        txt.lowercase()
        void filelog.start("zibaud.txt")
        say(iso:"zibaud: zimodem speed changes")
        ubyte now = find()
        if now == $ff {
            say(iso:"no modem at any speed")
            return
        }
        ubyte target
        for target in 1 to 3 {
            if not change(now, target) {
                say(iso:"-- lost it; looking again")
                now = find()
                if now == $ff
                    return
            } else
                now = target
            void change(now, 0)
            now = 0
        }
        say(iso:"done")
    }

    ; the speed the modem answers AT at ($ff: none)
    sub find() -> ubyte {
        uword at = socket_uart.find(socket_uart.SCAN_FIRST)
        while at != 0 {
            ubyte sp
            for sp in 0 to 3 {
                void socket_uart.init(at, divisors[sp])
                socket_uart.auto_flow(false)
                socket_uart.put(3)
                capture(10)
                send(iso:"AT")
                capture(15)
                if has_ok() {
                    lbuf_n = 0
                    add_str(iso:"-- modem at $")
                    add_str(conv.str_uwhex(at))
                    add_str(iso:", ")
                    add_str(rates[sp])
                    flush()
                    return sp
                }
            }
            at = socket_uart.find(at + 8)
        }
        return $ff
    }

    sub change(ubyte from, ubyte target) -> bool {
        lbuf_n = 0
        add_str(iso:"== ")
        add_str(rates[from])
        add_str(iso:" -> ")
        add_str(rates[target])
        flush()
        void strings.copy(iso:"ATB", cmd)
        void strings.append(cmd, rates[target])
        send(cmd)
        say(iso:"-- at the old speed:")
        capture(20)
        socket_uart.set_divisor(divisors[target])
        say(iso:"-- switched; anything?")
        capture(20)
        repeat 3 {
            send(iso:"AT")
            capture(15)
            if has_ok()
                return true
        }
        return false
    }

    sub send(uword s) {
        lbuf_n = 0
        add_str(iso:">> ")
        add_str(s)
        flush()
        while @(s) != 0 {
            socket_uart.put(@(s))
            s++
        }
        socket_uart.put(13)
    }

    ; what comes in `wait` jiffies, shown escaped
    sub capture(ubyte wait) {
        cap_n = 0
        uword t0 = cbm.RDTIM16()
        while cbm.RDTIM16() - t0 < wait {
            if socket_uart.can_read() {
                ubyte b = socket_uart.get()
                if cap_n < len(cap) {
                    cap[cap_n] = b
                    cap_n++
                }
            }
        }
        lbuf_n = 0
        add_str(iso:"<< ")
        add_str(conv.str_ub(cap_n))
        add_str(iso:": ")
        ubyte i
        for i in 0 to cap_n - 1 {
            if cap_n == 0
                break
            ubyte c = cap[i]
            if c >= 32 and c < 127
                add_byte(c)
            else {
                add_byte(iso:'<')
                add_str(conv.str_ubhex(c))
                add_byte(iso:'>')
            }
            if lbuf_n > 90
                break
        }
        flush()
    }

    sub has_ok() -> bool {
        ubyte i
        for i in 1 to cap_n - 1 {
            if cap_n < 2
                break
            if cap[i - 1] == iso:'O' and cap[i] == iso:'K'
                return true
        }
        return false
    }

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
}
