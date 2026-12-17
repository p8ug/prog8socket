;
; trailread - after a soak stopped: the trail it left in golden RAM, and
; the ZiModem as the soak left it, to trail.txt on the SD card.
;
; The soak (demo/soak.p8) and socket_zimodem write the trail at $0780
; (socket_uart.TRAIL), which a reset leaves alone, so this runs after
; the computer was reset too.  The trail's layout is in demo/soak.p8.
; Then the modem, without ATZ (it would close every connection): AT at
; 230400, then at 115200, on each UART until one answers; ATC0 (the
; connections still open) and ATI11 (the ESP32's free heap); ATH of the
; first one listed, and ATC0 again.  Only built for the X16.
;

%import textio
%import conv
%import strings
%import filelog
%import socket_uart_platform
%zeropage basicsafe

main {
    const uword T = socket_uart.TRAIL
    str msg = "?" * 120
    str rline = "?" * 100
    ; the id of the first connection ATC0 lists, as text: ids pass 65535
    str first_id = "?" * 11
    ; what the modem sends, kept in memory until a reply is complete:
    ; writing the file meanwhile loses bytes
    const uword RAW = 8192
    uword raw = memory("raw", RAW, 0)

    sub start() {
        txt.lowercase()
        void filelog.start("trail.txt")
        trail()
        modem()
        txt.print("trail written to trail.txt\n")
    }

    sub field(str name, uword text) {
        void strings.append(msg, name)
        void strings.append(msg, text)
    }

    sub trail() {
        ; the raw bytes, then field by field
        msg[0] = 0
        ubyte i
        for i in 0 to 23 {
            void strings.append(msg, conv.str_ubhex(@(T + i)))
            void strings.append(msg, iso:" ")
        }
        void filelog.line(msg)
        msg[0] = 0
        bool sig = @(T) == iso:'T' and @(T + 1) == iso:'R' and @(T + 2) == iso:'L'
        field(iso:"sig ", if sig iso:"ok" else iso:"missing")
        field(iso:" cycle ", conv.str_l(peekl(T + 4)))
        field(iso:" phase ", conv.str_ub(@(T + 8)))
        field(iso:" step ", conv.str_ub(@(T + 9)))
        field(iso:" steps ", conv.str_uw(peekw(T + 10)))
        field(iso:" jiffy ", conv.str_uw(peekw(T + 12)))
        field(iso:" sp $", conv.str_ubhex(@(T + 14)))
        field(iso:" kind ", conv.str_ub(@(T + 15)))
        void strings.append(msg, iso:" cmd ")
        ubyte n = strings.length(msg)
        for i in 0 to 7 {
            ubyte c = @(T + 16 + i)
            if c == 0
                break
            msg[n] = if c < 32 or c > 126 iso:'.' else c
            n++
        }
        msg[n] = 0
        void filelog.line(msg)
    }

    sub modem() {
        uword at = socket_uart.find(socket_uart.SCAN_FIRST)
        while at != 0 {
            if answers(at)
                break
            at = socket_uart.find(at + 8)
        }
        if at == 0 {
            void filelog.line(iso:"no modem answered")
            return
        }
        first_id[0] = 0
        void ask(iso:"ATC0", 120)
        void ask(iso:"ATI11", 60)
        if first_id[0] != 0 {
            void strings.copy(iso:"ATH", msg)
            void strings.append(msg, first_id)
            void ask(msg, 120)
            void ask(iso:"ATC0", 120)
        }
    }

    ; does a modem at this UART answer AT, at 230400 or 115200?  The UART
    ; is left at the speed it answered at.
    sub answers(uword at) -> bool {
        if not socket_uart.init(at, socket_uart.B230400)
            return false
        socket_uart.auto_flow(false)
        void listen(30)
        if ask(iso:"AT", 60)
            return true
        socket_uart.set_divisor(socket_uart.B115200)
        return ask(iso:"AT", 60)
    }

    ; send a command, log what comes for `jiffies`; true when OK came
    sub ask(uword cmd, uword jiffies) -> bool {
        void strings.copy(iso:"> ", rline)
        void strings.append(rline, cmd)
        void filelog.line(rline)
        while @(cmd) != 0 {
            socket_uart.put(@(cmd))
            cmd++
        }
        socket_uart.put(13)
        return listen(jiffies)
    }

    ; everything the modem sends for `jiffies`, then line by line to the
    ; file; true when OK came
    sub listen(uword jiffies) -> bool {
        uword got = 0
        uword t0 = cbm.RDTIM16()
        while cbm.RDTIM16() - t0 < jiffies {
            if socket_uart.can_read() {
                ubyte c = socket_uart.get()
                if got < RAW {
                    raw[got] = c
                    got++
                }
            }
        }
        bool ok = false
        ubyte n = 0
        uword k
        for k in 0 to got {
            ubyte c2 = if k == got 13 else raw[k]
            if c2 == 13 or c2 == 10 {
                if n != 0 {
                    rline[n] = 0
                    void filelog.line(rline)
                    if rline[0] == iso:'O' and rline[1] == iso:'K'
                        ok = true
                    ; "CONNECTED id host:port"
                    if first_id[0] == 0 and strings.startswith(rline, iso:"CONNECTED ") {
                        ubyte e = 10
                        while rline[e] >= iso:'0' and rline[e] <= iso:'9'
                            e++
                        rline[e] = 0
                        void strings.ncopy(&rline + 10, first_id, len(first_id))
                    }
                    n = 0
                }
            } else if n < 99 {
                rline[n] = if c2 < 32 or c2 > 126 iso:'.' else c2
                n++
            }
        }
        return ok
    }
}
