;
; NETZI.BIN: the Calypso network API (net.bin, see
; https://codeberg.org/smrobtzz/x16-esp-fw doc/usage/Network API.md) for
; the Commander X16 serial / WiFi card, whose ESP32 runs ZiModem.  Any
; program written for Calypso's net.bin (Prog8, C, assembly, ...) runs on
; the card with it; the socket library's Calypso driver loads it as
; //:netzi.bin when there is no Calypso (docs/netzi.md).
;
; This is the Prog8 part, a library at $A100.  netzi_front.asm is the
; page in front of it, $A000-$A0FF: the Calypso jump table, the first call
; into start() below, and the description of the file (layout, "ZIMO",
; the socket feature bits, the capability bits).  The Makefile puts the
; two together (build/NETZI.BIN).
;
; The ZiModem side is socket_zimodem.p8's, adapted (that driver stays as
; it is, for an A/B test of the two): ZiModem's command mode, several TCP
; connections at once (ATC"host:port", ATCn, ATTn and the bytes, ATHn),
; and packets pulled one at a time with an XON (ATF3).  See
; docs/serial-design.md.
;
; How the Calypso API maps onto it:
;   - net_open takes an address and connects at once: ATC blocks until
;     CONNECT or NO ANSWER, so the first net_poll already tells.  A
;     failed open leaves the error in the socket's status: $24 refused,
;     $64 a name that did not resolve, $E4 no answer from the modem
;   - net_gethostbyname keeps the name and returns a stand-in address,
;     240.0.0.n (n: which of the kept names); net_open connects to the
;     name then (ZiModem looks names up only as it connects)
;   - received packets wait in a pool of packet slots shared by the
;     sockets (ZiModem sends the next packet of whichever connection it
;     likes, so a socket left unread must not hold the others up);
;     net_recv takes from the socket's slots, after one XON when it has
;     none; net_poll pulls a packet only when no socket has data
;     waiting, and at most once a jiffy
;   - net_send: up to MAX_SEND bytes per call (ATCn, ATTn and the bytes)
;   - net_close: ATHn
;   - TCP only (no UDP, no half-close: a send after the peer closed fails)
;
; Proposed additions to the API (not upstream's): net_init ($A015)
; finds the modem again when start() did not find it, net_info ($A018)
; gives the modem's identification.
;

%address $A100
%memtop $C000
%output library
%encoding iso

%import strings
%import conv
%import netzi_uart

main {
    ; after the jmp to start() Prog8 puts at $A100
    %jmptable (
        netzi.net_open,             ; $A103
        netzi.net_close,            ; $A106
        netzi.net_send,             ; $A109
        netzi.net_recv,             ; $A10C
        netzi.net_poll,             ; $A10F
        netzi.net_gethostbyname,    ; $A112
        netzi.net_init,             ; $A115
        netzi.net_info,             ; $A118
    )

    ; netzi_front.asm calls this once, before the first API call
    sub start() {
        netzi.startup()
    }
}

netzi {
    %option ignore_unused

    const ubyte SOCKETS = 4
    ; Received data waits in packet slots, one packet each, shared by the
    ; sockets: an XON needs one free slot.  What may wait unread on a
    ; socket while the program reads another is up to SLOTS - 1 packets
    ; (socket_zimodem has a 512 byte ring per socket).
    const ubyte SLOTS = 8
    const ubyte SLOT = 128
    ; the largest packet (S40)
    const ubyte PACKET = 127
    ; most bytes one net_send takes (one ATTn: no more than the ESP32's
    ; serial buffer holds, as nothing holds the X16 back)
    const uword MAX_SEND = 256
    ; how many names net_gethostbyname keeps (round robin), and how long
    const ubyte NAMES = 4
    const ubyte NAME_LEN = 64
    ; the stand-in address of a kept name: 240.0.0.n (240/4 is reserved)
    const ubyte NAME_NET = 240
    ; jiffies ATC (connect) and ATT (send) may take
    const uword WAIT_LONG = 5 * 60

    const ubyte SOCK_TCP = 1
    const ubyte IP_V4 = 4
    const ubyte ST_DATA = 1
    const ubyte ST_CONNECTED = 2
    const ubyte ST_REFUSED = $24        ; SOCK_STAT_ERROR + SOCK_ERR_RST
    const ubyte ST_NOHOST = $64         ; SOCK_STAT_ERROR + 3 (proposed)
    const ubyte ST_OTHER = $e4          ; SOCK_STAT_ERROR + SOCK_ERR_OTHER

    ; the speeds (see socket_zimodem.p8): the modem is looked for at every
    ; one, set up at 115200, then asked for SPEED
    uword[] divisors = [netzi_uart.B300, netzi_uart.B1200, netzi_uart.B2400, netzi_uart.B4800,
                        netzi_uart.B9600, netzi_uart.B19200, netzi_uart.B38400, netzi_uart.B57600,
                        netzi_uart.B115200, netzi_uart.B230400, netzi_uart.B460800, netzi_uart.B921600]
    str[] rates = ["300", "1200", "2400", "4800", "9600", "19200", "38400", "57600",
                   "115200", "230400", "460800", "921600"]
    const ubyte SP_115200 = 8
    const ubyte SP_4800 = 3
    const ubyte SPEED = 9               ; 230400, as socket_zimodem's default
    ubyte[] search = [8, 9, 11, 10, 7, 6, 5, 4, 3, 2, 1, 0]
    ubyte speed

    bool modem_ok

    ; per socket (0-3, the Calypso socket number)
    uword slots = memory("netzi_slots", SLOTS * SLOT, 0)
    ubyte[SLOTS] slot_len               ; bytes in the slot, 0: free
    ubyte[SLOTS] slot_off               ; the next byte to read
    ubyte[SLOTS] slot_next              ; the socket's next slot, $ff: none
    bool[SOCKETS] used                  ; connected (or was, until net_close)
    ; ZiModem's connection ids, as the modem wrote them: they count on
    ; past 65535 (an int there), and ATCn and ATHn need only the text.
    ; Packets and NO CARRIER are matched by the low byte (conn_lo).
    const ubyte ID_LEN = 11
    ubyte[SOCKETS * ID_LEN] conn_id
    ubyte[SOCKETS] conn_lo
    ubyte[SOCKETS] q_first              ; the socket's oldest slot, $ff: none
    ubyte[SOCKETS] q_last               ; its newest
    bool[SOCKETS] closed                ; NO CARRIER seen, or a send failed
    ubyte[SOCKETS] err                  ; the error bits of the status
    ubyte current                       ; ATTn's connection: socket + 1, 0: none

    ; kept names (net_gethostbyname)
    ubyte[NAMES * NAME_LEN] names
    ubyte next_name

    ubyte[64] line                      ; the last line from the modem
    ubyte line_n
    ; the command being sent (ATC"<63 byte name>:65535"): 80 bytes in the
    ; first page (netzi_front.asm), for lack of room here
    const uword cmd = $a0a0
    ; net_info: "Zimodem ... 230400" (ATI's line, up to 63 bytes, and the
    ; speed); while it is empty reply() keeps the first line of a reply
    ; that is not its result there
    str info = "?" * 71
    uword poll_jiffy                    ; the jiffy net_poll last pulled a packet in

    const ubyte R_TIMEOUT = 0
    const ubyte R_OK = 1
    const ubyte R_ERROR = 2
    const ubyte R_CONNECT = 3
    const ubyte R_NOCARRIER = 4

    ; ------------------------------------------------------------------
    ; the API.  Arguments and results in zero page ($04 on), as in
    ; net.p8; read every argument before calling anything (library
    ; routines use cx16.r0 and up, which is where they are).
    ; ------------------------------------------------------------------

    sub startup() {
        ubyte s
        for s in 0 to SOCKETS - 1 {
            used[s] = false
            q_first[s] = $ff
        }
        poll_jiffy = cbm.RDTIM16() - 1
        modem_ok = find_modem()
    }

    ; proposed: find the modem if start() did not.  res ($04): 0 ready,
    ; 1 no modem
    sub net_init() {
        if not modem_ok
            modem_ok = find_modem()
        @($04) = if modem_ok 0 else 1
    }

    ; proposed: the modem's identification (ASCII, in this bank), its
    ; address in $04-$05
    sub net_info() {
        zp04 = info
    }

    sub net_open() {
        ; the arguments first
        ubyte[4] ip4
        ubyte i
        for i in 0 to 3
            ip4[i] = @($04 + i)
        ubyte ip_ty = @($14)
        ubyte s = @($15)
        ubyte ty = @($16)
        uword port = mkword(@($18), @($17))

        if not modem_ok or s >= SOCKETS or ty != SOCK_TCP or ip_ty != IP_V4 {
            @($04) = 1
            return
        }
        if used[s]
            close_socket(s)             ; reopen: close it first
        err[s] = 0

        ; the host: a kept name (240.0.0.n) or the dotted address
        bool by_name = ip4[0] == NAME_NET and ip4[1] == 0 and ip4[2] == 0 and ip4[3] < NAMES
        ubyte result
        ubyte id
        repeat {
            ; built anew each time: the ATH below uses cmd too
            void strings.copy("ATC\"", cmd)
            if by_name
                void strings.append(cmd, &names + ip4[3] * NAME_LEN)
            else {
                for i in 0 to 3 {
                    void strings.append(cmd, conv.str_ub(ip4[i]))
                    if i != 3
                        void strings.append(cmd, ".")
                }
            }
            void strings.append(cmd, ":")
            void strings.append(cmd, conv.str_uw(port))
            void strings.append(cmd, "\"")
            result = command(cmd, WAIT_LONG)
            if result != R_CONNECT
                break
            id = lsb(line_number(8))            ; "CONNECT n"
            ; packets carry the id's low byte only: an open connection 256
            ; ids older must not be mistaken for this one, so connect anew
            if socket_of(id) == $ff
                break
            void strings.copy("ATH", cmd)
            void strings.append(cmd, &line + 8)
            void command(cmd, 60)
        }
        when result {
            R_CONNECT -> {
                used[s] = true
                conn_lo[s] = id
                ; the id as the modem wrote it ("CONNECT n" is still in line)
                void strings.ncopy(&line + 8, id_text(s), ID_LEN - 1)
                closed[s] = false
                current = s + 1
            }
            R_TIMEOUT -> {
                resync()
                err[s] = ST_OTHER
            }
            else -> {
                ; "NO ANSWER" both for a name that does not resolve and
                ; for a refused connection
                err[s] = if by_name ST_NOHOST else ST_REFUSED
            }
        }
        ; the result is in the status (net_poll)
        @($04) = 0
    }

    sub net_close() {
        ubyte s = @($04)
        if s < SOCKETS {
            if used[s]
                close_socket(s)
            err[s] = 0
        }
    }

    sub net_send() {
        ubyte s = @($04)
        uword size = zp05
        uword data = zp07
        @($04) = 1
        zp05 = 0
        if s >= SOCKETS or not used[s] or closed[s]
            return
        if size > MAX_SEND
            size = MAX_SEND
        if size == 0 {
            @($04) = 0
            return
        }
        if not select(s) {
            gone(s)
            return
        }
        void strings.copy("ATT", cmd)
        void strings.append(cmd, conv.str_uw(size))
        send_line(cmd)
        ; A connection that is gone gets ERROR at once, before the modem
        ; reads the bytes: they would then be taken as commands.  So wait
        ; a moment for that first (about 3 ms).  Anything else that comes
        ; then is not the answer: the modem waits for the bytes (up to 60
        ; s after the last byte it got, swallowing commands), so send them.
        repeat 400 {
            if netzi_uart.can_read() {
                if reply(30) == R_ERROR {
                    gone(s)
                    return
                }
                break
            }
        }
        ; (a write that stalled leaves the modem waiting for the rest)
        if netzi_uart.write(data, size) and reply(WAIT_LONG) == R_OK {
            @($04) = 0
            zp05 = size
            return
        }
        ; the connection went just now (the bytes may have gone to the
        ; command line), or bytes were lost: get back in step, and hang up
        ; (its server may have got the NULs as data)
        resync()
        hang_up(s)
        gone(s)
    }

    sub net_recv() {
        ubyte s = @($04)
        uword size = zp05
        uword data = zp07
        @($04) = 1
        zp05 = 0
        if s >= SOCKETS or not used[s]
            return
        if q_first[s] == $ff and not closed[s]
            pump()
        uword n = 0
        while n < size {
            ubyte k = q_first[s]
            if k == $ff
                break
            uword from = slots + (k as uword) * SLOT
            ubyte off = slot_off[k]
            ubyte left = slot_len[k] - off
            if (left as uword) > size - n
                left = lsb(size - n)
            repeat left {
                data[n] = from[off]
                n++
                off++
            }
            slot_off[k] = off
            if off == slot_len[k] {
                q_first[s] = slot_next[k]       ; read: free it
                slot_len[k] = 0
            }
        }
        @($04) = 0
        zp05 = n
    }

    ; the four sockets' status at $04-$07: 1 data waiting, 2 connected,
    ; the error bits after a failed open or send
    sub net_poll() {
        ubyte s
        bool waiting = false
        for s in 0 to SOCKETS - 1 {
            if used[s] and q_first[s] != $ff
                waiting = true
        }
        if not waiting and cbm.RDTIM16() != poll_jiffy {
            poll_jiffy = cbm.RDTIM16()
            pump()
        }
        for s in 0 to SOCKETS - 1 {
            ubyte st = err[s]
            if used[s] {
                if q_first[s] != $ff
                    st |= ST_DATA
                if not closed[s]
                    st |= ST_CONNECTED
            }
            @($04 + s) = st
        }
    }

    ; keep the name, return its stand-in address (ip $04-$13, type $14,
    ; res $15: 0, or 1 with type 0 when the name is too long)
    sub net_gethostbyname() {
        uword name = zp04
        uword size = zp06
        ubyte i
        for i in 4 to $14
            @(i) = 0
        if size == 0 or size >= NAME_LEN {
            @($15) = 1
            return
        }
        uword keep = &names + next_name * NAME_LEN
        for i in 0 to lsb(size) - 1
            keep[i] = name[i]
        keep[lsb(size)] = 0
        @($04) = NAME_NET
        @($07) = next_name
        @($14) = IP_V4
        @($15) = 0
        next_name = (next_name + 1) & (NAMES - 1)
    }

    ; ------------------------------------------------------------------
    ; connections
    ; ------------------------------------------------------------------

    sub close_socket(ubyte s) {
        hang_up(s)
        used[s] = false
        drop_slots(s)
    }

    ; ATHn: ERROR when the connection is gone already, closed all the same
    sub hang_up(ubyte s) {
        void strings.copy("ATH", cmd)
        void strings.append(cmd, id_text(s))
        if command(cmd, 60) == R_TIMEOUT
            resync()
        if current == s + 1
            current = 0
    }

    ; give back the slots holding socket s's unread data
    sub drop_slots(ubyte s) {
        while q_first[s] != $ff {
            slot_len[q_first[s]] = 0
            q_first[s] = slot_next[q_first[s]]
        }
    }

    ; a send failed: the connection is gone (reset, as far as we know).
    ; Sets net_send()'s result too, so call it last: sending changes
    ; cx16.r0-r3, which is where the result is.
    sub gone(ubyte s) {
        @($04) = 1
        zp05 = 0
        closed[s] = true
        err[s] = ST_REFUSED
    }

    ; the socket of a packet's or NO CARRIER's connection id, $ff for
    ; none: only the low byte is compared (a packet header has only that)
    sub socket_of(ubyte id) -> ubyte {
        ubyte s
        for s in 0 to SOCKETS - 1 {
            if used[s] and conn_lo[s] == id
                return s
        }
        return $ff
    }

    ; make socket s's connection the current one (ATCn), for ATTn
    sub select(ubyte s) -> bool {
        if current == s + 1
            return true
        void strings.copy("ATC", cmd)
        void strings.append(cmd, id_text(s))
        if command(cmd, 60) != R_OK
            return false
        current = s + 1
        return true
    }

    ; socket s's connection id (text)
    sub id_text(ubyte s) -> uword {
        return &conn_id + s * ID_LEN
    }

    ; an XON's answer, read in one go (see netzi_uart.xon_answer())
    ubyte[256] buf
    ubyte buf_n

    ; Ask for one packet (XON), if there is a free slot for it; take it
    ; into the socket's slots.  "NO CARRIER id" lines before it mark
    ; connections closed.
    sub pump() {
        ubyte s
        bool any = false
        for s in 0 to SOCKETS - 1 {
            if used[s] and not closed[s]
                any = true
        }
        if not any or free_slot() == $ff
            return
        buf_n = netzi_uart.xon_answer(&buf)
        if buf_n == 0
            return
        ubyte i = 0
        repeat {
            ; the next line, from i up to its LF, into line
            ubyte j = i
            repeat {
                if j >= buf_n and not more(255, true)
                    return
                if buf[j] == 10
                    break
                j++
                if j == 255
                    return                      ; no line end: give up
            }
            line_n = 0
            while i < j {
                if buf[i] != 13 and line_n < len(line) - 1 {
                    line[line_n] = buf[i]
                    line_n++
                }
                i++
            }
            line[line_n] = 0
            i = j + 1
            if line_n != 0 {
                if line[0] == '[' {
                    take_packet(i)
                    return
                }
                if starts("NO CARRIER") {
                    s = socket_of(lsb(line_number(10)))
                    if s != $ff
                        closed[s] = true
                }
            }
        }
    }

    ; more of the answer into buf: up to `limit` bytes in all, or (to_lf)
    ; to the end of a line; false when none comes (or buf is full)
    sub more(ubyte limit, bool to_lf) -> bool {
        if buf_n >= limit
            return false
        uword t0 = cbm.RDTIM16()
        while not netzi_uart.can_read() {
            if cbm.RDTIM16() - t0 > 6
                return false
        }
        buf_n = netzi_uart.burst(&buf, buf_n, limit, to_lf)
        return true
    }

    ; the packet whose header is in line ("[ id size crc8 ]"); its bytes
    ; start at buf[at]
    sub take_packet(ubyte at) {
        ubyte i = 1
        uword id = number_at(&i)
        uword size = number_at(&i)
        if size == 0
            return
        uword want = (at as uword) + size
        if want > 255
            want = 255
        while want > buf_n {
            if not more(lsb(want), false)
                break
        }
        if (at as uword) + size > buf_n
            size = buf_n - at                   ; cut short: keep what came
        ubyte s = socket_of(lsb(id))
        if s == $ff or size == 0
            return                              ; for no socket of ours
        if size > PACKET
            size = PACKET
        ubyte k = free_slot()                   ; pump() saw one
        uword into = slots + (k as uword) * SLOT
        ubyte w = 0
        repeat lsb(size) {
            into[w] = buf[at]
            w++
            at++
        }
        slot_len[k] = lsb(size)
        slot_off[k] = 0
        slot_next[k] = $ff
        if q_first[s] == $ff
            q_first[s] = k
        else
            slot_next[q_last[s]] = k
        q_last[s] = k
    }

    ; a free packet slot, $ff for none
    sub free_slot() -> ubyte {
        ubyte k
        for k in 0 to SLOTS - 1 {
            if slot_len[k] == 0
                return k
        }
        return $ff
    }

    ; ------------------------------------------------------------------
    ; the modem
    ; ------------------------------------------------------------------

    ; Find the ZiModem and set it up: ATZ (closes what an earlier program
    ; left open), quiet packets, pull mode, then SPEED.  The identification
    ; goes into info.  Looked for first at the UART the loader names (at
    ; uart_addr), then at every UART at the speeds it is usually left at
    ; (quick: a UART without a modem costs about 0.4 s), and only then at
    ; every speed (about 4.6 s a UART).
    sub find_modem() -> bool {
        uword at = uart_addr
        if at == 0 or not try_modem(at) {
            quick = true
            repeat {
                at = netzi_uart.find(netzi_uart.SCAN_FIRST)
                while at != 0 and not try_modem(at)
                    at = netzi_uart.find(at + 8)
                if at != 0 or not quick
                    break
                quick = false
            }
        }
        if at == 0 {
            info[0] = 0                         ; (what a search kept)
            return false
        }
        if command("ATZ", 120) != R_OK
                or command("ATE0V1Q0X1S45=0S40=127", 60) != R_OK
                or command("AT&K3", 60) != R_OK
                or command("ATF3", 60) != R_OK
            return false
        ; with ATF3 the ESP32 leaves its RTS (our CTS) off
        netzi_uart.auto_flow(false)
        info[0] = 0
        void command("ATI", 60)                 ; (its line goes into info)
        speed = SP_115200
        void set_speed(SPEED)
        void strings.append(info, " ")
        void strings.append(info, rates[speed])
        current = 0
        return true
    }

    ; The UART the loader names (proposed): its address, put at $A0F0-$A0F1
    ; before the first call (from the settings in NET.CFG), 0 for none.
    &uword uart_addr = $a0f0
    ; the arguments and results in $04-$08 (the jump table's), as words
    &uword zp04 = $04
    &uword zp05 = $05
    &uword zp06 = $06
    &uword zp07 = $07
    ; find_speed() tries only the speeds the modem is usually left at: on
    ; for find_modem()'s first search of every UART, and after it found the
    ; modem in that search (set_speed() only moves it to those speeds)
    bool quick

    ; is there a ZiModem at this UART (at any speed, or with quick at the
    ; speeds it is usually left at)?  It is left at 115200.
    sub try_modem(uword at) -> bool {
        if not netzi_uart.init(at, netzi_uart.B115200)
            return false
        ; not trusting CTS yet: an earlier program may have left ATF3 on
        netzi_uart.auto_flow(false)
        if not find_speed()
            return false
        if speed != SP_115200
            return set_speed(SP_115200)
        return true
    }

    ; ATB<rate>: the modem switches before it answers, so the UART switches
    ; as soon as the command is out, and OK comes at the new speed
    sub set_speed(ubyte sp) -> bool {
        void strings.copy("ATB", cmd)
        void strings.append(cmd, rates[sp])
        send_line(cmd)
        netzi_uart.flush()
        netzi_uart.set_divisor(divisors[sp])
        if reply(60) == R_OK and command("AT", 30) == R_OK {
            speed = sp
            return true
        }
        void find_speed()
        return false
    }

    ; at which speed does the modem answer AT?  Sets speed and the UART;
    ; false when at none (a UART without a modem costs about 4.6 seconds;
    ; with quick only 115200 and 230400 are tried, about 0.4 seconds)
    sub find_speed() -> bool {
        ubyte sp
        bool flush = true
        for sp in search {
            netzi_uart.set_divisor(divisors[sp])
            ubyte wait = 8
            if sp <= SP_4800
                wait = 30
            ; (after a stall no more: the UART is not sending)
            if flush and sp >= SP_115200
                flush = nuls()
            void netzi_uart.put(3)
            drain(wait / 2)
            if command("AT", wait) == R_OK {
                speed = sp
                return true
            }
            if quick and sp == SPEED
                break                       ; (search: 115200, then SPEED)
        }
        netzi_uart.set_divisor(netzi_uart.B115200)
        speed = SP_115200
        return false
    }

    ; throw away what the modem sends for `wait` jiffies
    sub drain(ubyte wait) {
        uword t0 = cbm.RDTIM16()
        while cbm.RDTIM16() - t0 < wait {
            if netzi_uart.can_read()
                void netzi_uart.get()
        }
    }

    ; back in step with the modem's command line after something went
    ; wrong: let it finish, throw away what it said, until AT gives OK
    sub resync() {
        if not nuls()
            return                          ; the UART is not sending
        repeat 3 {
            drain(20)
            if command("AT", 30) == R_OK
                return
            void netzi_uart.put(3)
        }
    }

    ; An ATTn the modem still waits for the bytes of (after a stall, or
    ; a program that stopped) swallows everything for 60 s after the last
    ; byte, AT and ^C too: MAX_SEND NULs complete any ATTn (it sends its
    ; OK or ERROR then, to be thrown away), and the command line ignores
    ; them.  find_speed() sends them only at the speeds a program leaves
    ; the modem at (115200 and up): 256 bytes take 8.5 s at 300.
    ; False at the first stall (no room to send for about a second): the
    ; rest would stall too, over 4 minutes for all of them.
    sub nuls() -> bool {
        repeat MAX_SEND {
            if not netzi_uart.put(0)
                return false
        }
        return true
    }

    sub send_line(uword text) {
        while @(text) != 0 {
            void netzi_uart.put(@(text))
            text++
        }
        void netzi_uart.put(13)
    }

    sub command(uword text, uword wait) -> ubyte {
        send_line(text)
        return reply(wait)
    }

    ; Read lines until a result: OK, ERROR, CONNECT n, NO CARRIER, BUSY,
    ; NO ANSWER (R_TIMEOUT after `wait` jiffies without one).  The first
    ; other line goes into info while that is empty.
    sub reply(uword wait) -> ubyte {
        uword t0 = cbm.RDTIM16()
        repeat {
            uword left = wait - (cbm.RDTIM16() - t0)
            if cbm.RDTIM16() - t0 >= wait or not read_line(left)
                return R_TIMEOUT
            if starts("OK")
                return R_OK
            if starts("ERROR")
                return R_ERROR
            ; "CONNECT n", not "CONNECTED TO ..." (ATI)
            if starts("CONNECT") and (line[7] == 0 or line[7] == ' ')
                return R_CONNECT
            if starts("NO CARRIER") or starts("BUSY") or starts("NO ANSWER")
                return R_NOCARRIER
            if info[0] == 0 and not starts("AT")
                void strings.copy(&line, info)
        }
    }

    ; one line (not empty) into line, without CR LF; false when no line
    ; starts within `wait` jiffies or it stops for a third of a second
    sub read_line(uword wait) -> bool {
        line_n = 0
        uword t0 = cbm.RDTIM16()
        repeat {
            if netzi_uart.can_read() {
                ubyte b = netzi_uart.get()
                t0 = cbm.RDTIM16()
                wait = 20
                if b == 10 {
                    if line_n != 0 {
                        line[line_n] = 0
                        return true
                    }
                } else if b != 13 and line_n < len(line) - 1 {
                    line[line_n] = b
                    line_n++
                }
            } else if cbm.RDTIM16() - t0 >= wait {
                line[line_n] = 0
                return false
            }
        }
    }

    sub starts(uword prefix) -> bool {
        ubyte i = 0
        while @(prefix + i) != 0 {
            if line[i] != @(prefix + i)
                return false
            i++
        }
        return true
    }

    ; the number in line from position `at` (after spaces)
    sub line_number(ubyte at) -> uword {
        return number_at(&at)
    }

    ; the number at line[@(pos)] after spaces; pos moves past it (line
    ; ends with a 0)
    sub number_at(uword pos) -> uword {
        ubyte i = @(pos)
        while line[i] == ' '
            i++
        uword v = conv.str2uword(&line + i)
        @(pos) = i + cx16.r15L              ; (the digits it took)
        return v
    }
}
