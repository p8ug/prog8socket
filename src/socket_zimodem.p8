;
; Socket library: driver for a ZiModem WiFi modem on a serial port (the
; Commander X16 serial / WiFi card; later SwiftLink style modems on the
; C64 / C128).  The design, and the protocol as seen on the card:
; docs/serial-design.md.  The serial port is socket_uart
; (socket_uart_platform.p8 of the target).
;
; ZiModem specifics:
;   - several TCP connections in ZiModem's command mode: ATC"host:port"
;     opens one (the modem looks the name up), ATTn + n bytes sends on the
;     current one (ATCn selects it), ATHn closes it
;   - pull model: with ATF3 the modem sends nothing until we send an XON,
;     then one packet "[ id size crc8 ]" CR LF and size raw bytes (or a
;     "NO CARRIER id" line before it, or an empty packet when nothing
;     waits).  So command replies never mix with data, and nothing comes
;     that there is no room for: a packet is only asked for when every
;     connection's receive ring has room for a whole one.  A program that
;     leaves one socket unread holds the others up
;   - the ESP32 leaves our CTS off with ATF3, so the UART runs without
;     automatic flow control; a packet is read in one go (the FIFO holds
;     16 bytes), and overruns are counted (driver_stats())
;   - TCP only (SOCK_DGRAM: EOPNOTSUPP), no half-close (a send after the
;     peer closed fails with ENOTCONN), no listen() yet
;   - init() uses socket_uart.base if the program set it, else the first
;     UART that answers AT with OK; ATZ there closes what a previous
;     program left open
;   - the packet's crc8 is not checked yet
;   - ZiModem's connection ids count on (ATCn, ATHn take the whole id), but
;     a packet header carries only the low byte: connect() connects anew
;     when that is in use by another open connection
;

%import socket_base
%import socket_uart_platform
%import socket_features

socket {
    %option ignore_unused

    str driver_name = "zimodem"

    ; connections open at once (each has a ZM_RING byte receive ring):
    ; socket_features.ZIMODEM_SOCKETS, 1 to 4
    const ubyte MAX_CONNECTIONS = socket_features.ZIMODEM_SOCKETS
    ; a connection's receive ring: what may wait unread on one socket while
    ; the program reads another (power of 2)
    const uword ZM_RING = 512
    ; largest single send() (one ATTn: no more than the ESP32's serial
    ; buffer holds, as nothing holds the X16 back) / recv() (a ring's worth)
    const uword MAX_SEND = 256
    const uword MAX_RECV = ZM_RING - 1
    ; the largest packet (S40): a ring needs this much room for an XON
    const ubyte ZM_PACKET = 127
    ; The speeds, slowest first.  init() finds the modem at any of them
    ; (it keeps the last ATB until switched off), sets it up at 115200,
    ; then asks for 115200 + socket_features.ZIMODEM_SPEED (0 115200,
    ; 1 230400, 2 460800, 3 921600), never written to the modem (AT&W):
    ; the next program finds it where this one left it.
    const uword ZM_BAUD = socket_uart.B115200
    uword[] zm_divisors = [socket_uart.B300, socket_uart.B1200, socket_uart.B2400, socket_uart.B4800,
                           socket_uart.B9600, socket_uart.B19200, socket_uart.B38400, socket_uart.B57600,
                           socket_uart.B115200, socket_uart.B230400, socket_uart.B460800, socket_uart.B921600]
    str[] zm_rates = [iso:"300", iso:"1200", iso:"2400", iso:"4800",
                      iso:"9600", iso:"19200", iso:"38400", iso:"57600",
                      iso:"115200", iso:"230400", iso:"460800", iso:"921600"]
    const ubyte SP_115200 = 8                   ; the index of 115200
    const ubyte SP_4800 = 3                     ; this and slower: longer waits
    ; the order find_speed() tries them in: the likeliest first
    ubyte[] zm_search = [8, 9, 11, 10, 7, 6, 5, 4, 3, 2, 1, 0]
    ubyte zm_speed                              ; the speed in use (index)
    const ubyte ZM_XON = $11

    ; receive rings, one per slot
    uword zm_rings = memory("zimodem_rings", MAX_CONNECTIONS * ZM_RING, 256)
    ubyte[MAX_CONNECTIONS] zm_fd                ; $ff: slot free
    ; ZiModem's connection ids, as the modem wrote them: they count on
    ; past 65535 (an int there), and ATCn and ATHn need only the text.
    ; Packets and NO CARRIER are matched by the low byte (zm_lo).
    const ubyte ZM_ID_LEN = 11
    ubyte[MAX_CONNECTIONS * ZM_ID_LEN] zm_id
    ubyte[MAX_CONNECTIONS] zm_lo
    uword[MAX_CONNECTIONS] zm_head              ; next byte written (0..ZM_RING-1)
    uword[MAX_CONNECTIONS] zm_tail              ; next byte read
    bool[MAX_CONNECTIONS] zm_closed             ; NO CARRIER seen
    ubyte zm_current                            ; ATTn's connection: slot + 1, 0: none

    ; the last line from the modem (ascii, CR LF taken off)
    ubyte[80] zm_line
    ubyte zm_line_n
    ; the first line of a reply that is not its result (ATI, ATI2)
    str zm_info = "?" * 63
    str zm_cmd = "?" * 100
    str info_buffer = "?" * 63
    str stats_buffer = "?" * 64

    ; diagnostics (driver_stats())
    uword zm_xons
    uword zm_packets
    uword zm_empty
    uword zm_dropped                            ; bytes for no socket of ours
    uword zm_noanswer                           ; XONs that got nothing
    uword zm_resyncs                            ; command line back in step
    uword zm_collisions                         ; connects redone (id low byte in use)

    ; reply results
    const ubyte R_TIMEOUT = 0
    const ubyte R_OK = 1
    const ubyte R_ERROR = 2
    const ubyte R_CONNECT = 3
    const ubyte R_NOCARRIER = 4

    ; ------------------------------------------------------------------
    ; API
    ; ------------------------------------------------------------------

    sub init() -> bool {
        ubyte s
        for s in 0 to MAX_CONNECTIONS - 1
            zm_fd[s] = $ff
        zm_current = 0
        if socket_uart.base == 0
            socket_uart.base = socket_features.ZIMODEM_BASE
        if socket_uart.base != 0 {
            if not try_modem(socket_uart.base) {
                errno = ENODEV
                return false
            }
        } else {
            uword at = socket_uart.find(socket_uart.SCAN_FIRST)
            while at != 0 {
                if try_modem(at)
                    break
                at = socket_uart.find(at + 8)
            }
            if at == 0 {
                errno = ENODEV
                return false
            }
        }
        ; ATZ closes the connections an earlier program left open
        if command(iso:"ATZ", 120) != R_OK
                or command(iso:"ATE0V1Q0X1S45=0S40=127", 60) != R_OK
                or command(iso:"AT&K3", 60) != R_OK
                or command(iso:"ATF3", 60) != R_OK {
            errno = EIO
            return false
        }
        ; with ATF3 the ESP32 leaves its RTS (our CTS) off
        socket_uart.auto_flow(false)
        info_buffer[0] = 0
        if command(iso:"ATI", 60) == R_OK
            void strings.copy(zm_info, info_buffer)
        ; our address now, at 115200: ATI2's answer is longer than the FIFO
        ; holds at the higher speeds
        zm_ip_ok = false
        if command(iso:"ATI2", 60) == R_OK
            zm_ip_ok = parse_ip()
        zm_speed = SP_115200
        if socket_features.ZIMODEM_SPEED != 0 and socket_features.ZIMODEM_SPEED <= 3
            void set_speed(SP_115200 + socket_features.ZIMODEM_SPEED)
        errno = EOK
        return true
    }

    ; ATB<rate>: the modem switches before it answers, so the UART switches
    ; as soon as the command is out, and OK comes at the new speed; AT must
    ; answer there too.  Otherwise the modem is looked for at every speed.
    ; True when the speed is in use.
    sub set_speed(ubyte speed) -> bool {
        void strings.copy(iso:"ATB", zm_cmd)
        void strings.append(zm_cmd, zm_rates[speed])
        send_line(zm_cmd)
        socket_uart.flush()
        socket_uart.set_divisor(zm_divisors[speed])
        if reply(60) == R_OK and command(iso:"AT", 30) == R_OK {
            zm_speed = speed
            return true
        }
        void find_speed()
        return false
    }

    ; at which speed does the modem answer AT?  (It keeps the last ATB
    ; until it is switched off, e.g. after a program that set another
    ; one.)  Sets zm_speed and the UART; false when at none (a UART
    ; without a modem costs about 4 seconds).
    sub find_speed() -> bool {
        ubyte sp
        bool flush = true
        for sp in zm_search {
            socket_uart.set_divisor(zm_divisors[sp])
            ; slow speeds: AT and OK take 100 ms each at 300 baud
            ubyte wait = 8
            if sp <= SP_4800
                wait = 30
            ; (after a stall no more: the UART is not sending)
            if flush and sp >= SP_115200
                flush = nuls()
            socket_uart.put(3)
            drain(wait / 2)
            if command(iso:"AT", wait) == R_OK {
                zm_speed = sp
                return true
            }
        }
        socket_uart.set_divisor(ZM_BAUD)
        zm_speed = SP_115200
        return false
    }

    ; the modem's identification (ascii), e.g. "Zimodem ESP32 Firmware
    ; v4.0.2", and the speed in use
    str info_full = "?" * 80
    sub driver_info() -> uword {
        void strings.copy(info_buffer, info_full)
        void strings.append(info_full, iso:" ")
        void strings.append(info_full, zm_rates[zm_speed])
        return info_full
    }

    ; the last line the modem sent (ascii)
    sub driver_status() -> uword {
        return &zm_line
    }

    sub driver_stats() -> uword {
        ; most telling first; what does not fit in 63 characters is left
        ; out (programs copy this into their own buffers)
        stats_buffer[0] = 0
        stat(iso:"pk ", zm_packets)
        stat(iso:" xon ", zm_xons)
        stat(iso:" ovr ", socket_uart.overruns)
        stat(iso:" drop ", zm_dropped)
        stat(iso:" rsync ", zm_resyncs)
        stat(iso:" stall ", socket_uart.stalls)
        stat(iso:" coll ", zm_collisions)
        stat(iso:" none ", zm_noanswer)
        return stats_buffer
    }

    sub stat(uword name, uword value) {
        uword text = conv.str_uw(value)
        if strings.length(stats_buffer) + strings.length(name) + strings.length(text) < len(stats_buffer) {
            void strings.append(stats_buffer, name)
            void strings.append(stats_buffer, text)
        }
    }

    ; our address (ATI2, asked by init())
    ubyte[4] zm_ip
    bool zm_ip_ok
    sub local_ip(uword ip4) -> bool {
        if not zm_ip_ok {
            errno = EIO
            return false
        }
        ubyte i
        for i in 0 to 3
            ip4[i] = zm_ip[i]
        errno = EOK
        return true
    }

    ; the dotted address in zm_info into zm_ip
    sub parse_ip() -> bool {
        uword p = zm_info
        ubyte i
        for i in 0 to 3 {
            uword v = 0
            ubyte digits = 0
            while @(p) >= iso:'0' and @(p) <= iso:'9' {
                v = v * 10 + (@(p) - iso:'0')
                p++
                digits++
            }
            if digits == 0 or v > 255 or (i < 3 and @(p) != iso:'.')
                return false
            zm_ip[i] = lsb(v)
            p++
        }
        return true
    }

    ; set_option()'s: this driver has no options
    sub apply_options(ubyte fd) {
        sock_opts[fd] = 0
    }

    sub bind(ubyte fd, uword port) -> bool {
        if not valid_fd(fd)
            return false
        errno = EOPNOTSUPP
        return false
    }

    sub connect(ubyte fd, uword host, uword port) -> bool {
        if not valid_fd(fd)
            return false
        if sock_state[fd] != STATE_CREATED {
            errno = EISCONN
            return false
        }
        if sock_type[fd] != SOCK_STREAM {
            errno = EOPNOTSUPP
            return false
        }
        ubyte slot = free_slot()
        if slot == $ff {
            errno = EMFILE
            return false
        }
        ubyte result
        ubyte id
        repeat {
            void strings.copy(iso:"ATC\"", zm_cmd)
            void strings.append(zm_cmd, host)
            void strings.append(zm_cmd, iso:":")
            void strings.append(zm_cmd, conv.str_uw(port))
            void strings.append(zm_cmd, iso:"\"")
            result = command(zm_cmd, timeout)
            if result != R_CONNECT
                break
            id = lsb(line_number(8))                ; "CONNECT n"
            ; packets carry the id's low byte only: an open connection 256
            ; ids older must not be mistaken for this one, so connect anew
            ; (the next id differs)
            if slot_of(id) == $ff
                break
            zm_collisions++
            void strings.copy(iso:"ATH", zm_cmd)
            void strings.append(zm_cmd, &zm_line + 8)
            void command(zm_cmd, 60)
        }
        when result {
            R_CONNECT -> {
                zm_fd[slot] = fd
                zm_lo[slot] = id
                ; the id as the modem wrote it ("CONNECT n" is still in zm_line)
                void strings.ncopy(&zm_line + 8, id_text(slot), ZM_ID_LEN - 1)
                zm_head[slot] = 0
                zm_tail[slot] = 0
                zm_closed[slot] = false
                zm_current = slot + 1
                sock_handle[fd] = slot
                sock_state[fd] = STATE_CONNECTED
                errno = EOK
                return true
            }
            R_TIMEOUT -> errno = ETIMEDOUT
            else -> {
                ; "NO ANSWER" both for a name that does not resolve and for
                ; a refused connection: a name gets EHOSTUNREACH
                if dotted(host)
                    errno = ECONNREFUSED
                else
                    errno = EHOSTUNREACH
            }
        }
        return false
    }

    ; only digits and dots: an ip address, no name
    sub dotted(uword host) -> bool {
        while @(host) != 0 {
            if @(host) != iso:'.' and (@(host) < iso:'0' or @(host) > iso:'9')
                return false
            host++
        }
        return true
    }

    ; send up to MAX_SEND bytes, returns the number sent or SOCKET_ERROR
    sub send(ubyte fd, uword buf, uword size) -> uword {
        if not valid_fd(fd)
            return SOCKET_ERROR
        if sock_state[fd] != STATE_CONNECTED or zm_closed[sock_handle[fd]] {
            ; also after the peer closed: ZiModem has no half-close
            errno = ENOTCONN
            return SOCKET_ERROR
        }
        if size > MAX_SEND
            size = MAX_SEND
        if size == 0 {
            errno = EOK
            return 0
        }
        ubyte slot = sock_handle[fd]
        if not select(slot)
            return SOCKET_ERROR
        void strings.copy(iso:"ATT", zm_cmd)
        void strings.append(zm_cmd, conv.str_uw(size))
        send_line(zm_cmd)
        ; A connection that is gone gets ERROR at once, before the modem
        ; reads the bytes: they would then be taken as commands.  So wait
        ; a moment for that first (about 3 ms).  Anything else that comes
        ; then is not the answer: the modem waits for the bytes (up to 60
        ; s after the last byte it got, swallowing commands), so send them.
        repeat 400 {
            if socket_uart.can_read() {
                if reply(30) == R_ERROR {
                    errno = ECONNRESET
                    return SOCKET_ERROR
                }
                break
            }
        }
        ; put() drops a byte it had no room for (a stall): the modem then
        ; still waits for the rest, so no use waiting for its answer
        uword stalls = socket_uart.stalls
        uword i
        trail(6)
        for i in 0 to size - 1 {
            socket_uart.put(buf[i])
            if socket_uart.stalls != stalls
                break
        }
        trail(7)
        if socket_uart.stalls == stalls and reply(timeout) == R_OK {
            errno = EOK
            return size
        }
        ; the connection went just now (the bytes may have gone to the
        ; command line), or bytes were lost: get back in step, and hang up
        ; (its server may have got the NULs as data)
        resync()
        void hang_up(slot)
        zm_closed[slot] = true
        errno = ECONNRESET
        return SOCKET_ERROR
    }

    ; Never waits.  Returns the number of bytes received, 0 when the peer
    ; closed, or SOCKET_ERROR with errno EWOULDBLOCK when there is no data
    ; yet.
    sub recv(ubyte fd, uword buf, uword size) -> uword {
        if not valid_fd(fd)
            return SOCKET_ERROR
        if sock_state[fd] == STATE_EOF {
            errno = EOK
            return 0
        }
        if sock_state[fd] != STATE_CONNECTED {
            errno = ENOTCONN
            return SOCKET_ERROR
        }
        if size == 0 {
            errno = EINVAL
            return SOCKET_ERROR
        }
        if size > MAX_RECV
            size = MAX_RECV
        ubyte slot = sock_handle[fd]
        if zm_head[slot] == zm_tail[slot] {
            if not zm_closed[slot]
                pump()
            if zm_head[slot] == zm_tail[slot] {
                if zm_closed[slot] {
                    sock_state[fd] = STATE_EOF
                    errno = EOK
                    return 0
                }
                errno = EWOULDBLOCK
                return SOCKET_ERROR
            }
        }
        uword ring = zm_rings + (slot as uword) * ZM_RING
        uword tail = zm_tail[slot]
        uword head = zm_head[slot]
        uword n = 0
        while n < size and tail != head {
            buf[n] = ring[tail]
            tail = (tail + 1) & (ZM_RING - 1)
            n++
        }
        zm_tail[slot] = tail
        errno = EOK
        return n
    }

    ; ATHn: ERROR when the connection is gone already, closed all the
    ; same.  False when the modem did not answer.
    sub hang_up(ubyte slot) -> bool {
        void strings.copy(iso:"ATH", zm_cmd)
        void strings.append(zm_cmd, id_text(slot))
        bool ok = command(zm_cmd, 60) != R_TIMEOUT
        if not ok
            resync()
        if zm_current == slot + 1
            zm_current = 0
        return ok
    }

    ; Close the socket.  The fd is always freed.
    sub close(ubyte fd) -> bool {
        if not valid_fd(fd)
            return false
        bool ok = true
        errno = EOK
        if sock_state[fd] == STATE_CONNECTED or sock_state[fd] == STATE_EOF {
            ubyte slot = sock_handle[fd]
            if not hang_up(slot) {
                errno = EIO
                ok = false
            }
            zm_fd[slot] = $ff
        }
        free_fd(fd)
        return ok
    }

    sub listen(ubyte fd, uword port) -> bool {
        if not valid_fd(fd)
            return false
        errno = EOPNOTSUPP
        return false
    }

    sub accept(ubyte fd) -> ubyte {
        if not valid_fd(fd)
            return INVALID_SOCKET
        errno = EOPNOTSUPP
        return INVALID_SOCKET
    }

    ; ------------------------------------------------------------------
    ; connections
    ; ------------------------------------------------------------------

    sub free_slot() -> ubyte {
        ubyte s
        for s in 0 to MAX_CONNECTIONS - 1 {
            if zm_fd[s] == $ff
                return s
        }
        return $ff
    }

    ; the slot of a packet's or NO CARRIER's connection id.  ZiModem counts
    ; ids on (CONNECT 277) but a packet header has only the low byte
    ; ([ 21 ...]), so only that is compared (two open connections 256 ids
    ; apart would be taken for each other)
    sub slot_of(uword id) -> ubyte {
        ubyte s
        for s in 0 to MAX_CONNECTIONS - 1 {
            if zm_fd[s] != $ff and zm_lo[s] == lsb(id)
                return s
        }
        return $ff
    }

    ; make slot's connection the current one (ATCn), for ATTn
    sub select(ubyte slot) -> bool {
        if zm_current == slot + 1
            return true
        void strings.copy(iso:"ATC", zm_cmd)
        void strings.append(zm_cmd, id_text(slot))
        if command(zm_cmd, 60) != R_OK {
            errno = ENOTCONN
            return false
        }
        zm_current = slot + 1
        return true
    }

    ; slot's connection id (text)
    sub id_text(ubyte slot) -> uword {
        return &zm_id + slot * ZM_ID_LEN
    }

    ; an XON's answer, read in one go (socket_uart.burst(): nothing holds
    ; the modem back, and at the higher speeds the FIFO fills in a few
    ; hundred cycles)
    ubyte[256] zm_buf
    ubyte zm_buf_n

    ; Ask for one packet (XON), if every open connection has room for a
    ; whole one; take it into its connection's ring.  "NO CARRIER id"
    ; lines before it mark connections closed.
    sub pump() {
        ubyte s
        bool any = false
        for s in 0 to MAX_CONNECTIONS - 1 {
            if zm_fd[s] != $ff and not zm_closed[s] {
                if ((zm_tail[s] - zm_head[s] - 1) & (ZM_RING - 1)) < ZM_PACKET
                    return                      ; no room: read that one first
                any = true
            }
        }
        if not any
            return
        ; the XON and the whole answer in one go, interrupts off
        zm_xons++
        trail(4)
        zm_buf_n = socket_uart.xon_answer(&zm_buf)
        trail(5)
        if zm_buf_n == 0 {
            zm_noanswer++
            return
        }
        ubyte i = 0
        repeat {
            ; the next line, from i up to its LF, into zm_line
            ubyte j = i
            repeat {
                if j >= zm_buf_n and not more(255, true) {
                    zm_noanswer++
                    return
                }
                if zm_buf[j] == 10
                    break
                j++
                if j == 255
                    return                      ; no line end: give up
            }
            zm_line_n = 0
            while i < j {
                if zm_buf[i] != 13 and zm_line_n < len(zm_line) - 1 {
                    zm_line[zm_line_n] = zm_buf[i]
                    zm_line_n++
                }
                i++
            }
            zm_line[zm_line_n] = 0
            i = j + 1
            if zm_line_n != 0 {
                if zm_line[0] == iso:'[' {
                    take_packet(i)
                    return
                }
                if starts(iso:"NO CARRIER") {
                    s = slot_of(line_number(10))
                    if s != $ff
                        zm_closed[s] = true
                }
            }
        }
    }

    ; more of the answer into zm_buf: up to `limit` bytes in all, or (to_lf)
    ; to the end of a line; false when none comes (or the buffer is full)
    sub more(ubyte limit, bool to_lf) -> bool {
        if zm_buf_n >= limit
            return false
        uword t0 = cbm.RDTIM16()
        while not socket_uart.can_read() {
            if cbm.RDTIM16() - t0 > 6
                return false
        }
        zm_buf_n = socket_uart.burst(&zm_buf, zm_buf_n, limit, to_lf)
        return true
    }

    ; the packet whose header is in zm_line ("[ id size crc8 ]"); its
    ; bytes start at zm_buf[at]
    sub take_packet(ubyte at) {
        ubyte i = 1
        uword id = number_at(&i)
        uword size = number_at(&i)
        if size == 0 {
            zm_empty++
            return
        }
        zm_packets++
        uword want = (at as uword) + size
        if want > 255
            want = 255
        while want > zm_buf_n {
            if not more(lsb(want), false)
                break
        }
        if (at as uword) + size > zm_buf_n
            size = zm_buf_n - at                ; cut short: keep what came
        ubyte s = slot_of(id)
        if s == $ff {
            zm_dropped += size
            return
        }
        uword ring = zm_rings + (s as uword) * ZM_RING
        uword head = zm_head[s]
        repeat size {
            ring[head] = zm_buf[at]
            head = (head + 1) & (ZM_RING - 1)
            at++
        }
        zm_head[s] = head
    }

    ; ------------------------------------------------------------------
    ; the modem's command line
    ; ------------------------------------------------------------------

    ; is there a ZiModem at this UART, at any speed?  (^C, then AT must
    ; answer OK.)  It is left at 115200.
    sub try_modem(uword at) -> bool {
        if not socket_uart.init(at, ZM_BAUD)
            return false
        ; not trusting CTS yet: an earlier program may have left ATF3 on
        socket_uart.auto_flow(false)
        if not find_speed()
            return false
        if zm_speed != SP_115200
            return set_speed(SP_115200)
        return true
    }

    ; throw away what the modem sends for `wait` jiffies
    sub drain(ubyte wait) {
        uword t0 = cbm.RDTIM16()
        while cbm.RDTIM16() - t0 < wait {
            if socket_uart.can_read()
                void socket_uart.get()
        }
    }

    ; Back in step with the modem's command line after something went
    ; wrong: let it finish, throw away what it said, until AT gives OK.
    sub resync() {
        zm_resyncs++
        if not nuls()
            return                          ; the UART is not sending
        repeat 3 {
            drain(20)
            if command(iso:"AT", 30) == R_OK
                return
            socket_uart.put(3)
        }
    }

    ; An ATTn the modem still waits for the bytes of (after a stall, or
    ; a program that stopped) swallows everything for 60 s after the last
    ; byte, AT and ^C too: MAX_SEND NULs complete any ATTn (it sends its
    ; OK or ERROR then, to be thrown away), and the command line ignores
    ; them.  find_speed() sends them only at the speeds a program leaves
    ; the modem at (115200 and up): 256 bytes take 8.5 s at 300.
    ; False at the first stall (put() had no room for about a second): the
    ; rest would stall too, over 4 minutes for all of them.
    sub nuls() -> bool {
        uword before = socket_uart.stalls
        repeat MAX_SEND {
            socket_uart.put(0)
            if socket_uart.stalls != before
                return false
        }
        return true
    }

    sub send_line(uword s) {
        trail(1)
        ubyte i = 0
        while @(s) != 0 {
            socket_uart.put(@(s))
            if i < 8 {
                @(socket_uart.TRAIL + 16 + i) = @(s)
                i++
            }
            s++
        }
        if i < 8
            @(socket_uart.TRAIL + 16 + i) = 0
        socket_uart.put(13)
    }

    ; the step the driver is at, and one more step, in the trail
    sub trail(ubyte step) {
        if socket_uart.TRAIL != 0 {
            @(socket_uart.TRAIL + 9) = step
            pokew(socket_uart.TRAIL + 10, peekw(socket_uart.TRAIL + 10) + 1)
        }
    }

    sub command(uword s, uword wait) -> ubyte {
        send_line(s)
        return reply(wait)
    }

    ; Read lines until a result: OK, ERROR, CONNECT n, NO CARRIER, BUSY,
    ; NO ANSWER (R_TIMEOUT after `wait` jiffies without one).  The first
    ; other line is kept in zm_info.
    sub reply(uword wait) -> ubyte {
        trail(2)
        defer trail(3)
        zm_info[0] = 0
        uword t0 = cbm.RDTIM16()
        repeat {
            uword left = wait - (cbm.RDTIM16() - t0)
            if cbm.RDTIM16() - t0 >= wait or not read_line(left)
                return R_TIMEOUT
            if starts(iso:"OK")
                return R_OK
            if starts(iso:"ERROR")
                return R_ERROR
            ; "CONNECT n", not "CONNECTED TO ..." (ATI)
            if starts(iso:"CONNECT") and (zm_line[7] == 0 or zm_line[7] == iso:' ')
                return R_CONNECT
            if starts(iso:"NO CARRIER") or starts(iso:"BUSY") or starts(iso:"NO ANSWER")
                return R_NOCARRIER
            if zm_info[0] == 0 and not starts(iso:"AT")
                void strings.copy(&zm_line, zm_info)
        }
    }

    ; one line (not empty) into zm_line, without CR LF; false when no line
    ; starts within `wait` jiffies or it stops for a third of a second
    sub read_line(uword wait) -> bool {
        zm_line_n = 0
        uword t0 = cbm.RDTIM16()
        repeat {
            if socket_uart.can_read() {
                ubyte b = socket_uart.get()
                t0 = cbm.RDTIM16()
                wait = 20
                if b == 10 {
                    if zm_line_n != 0 {
                        zm_line[zm_line_n] = 0
                        return true
                    }
                } else if b != 13 and zm_line_n < len(zm_line) - 1 {
                    zm_line[zm_line_n] = b
                    zm_line_n++
                }
            } else if cbm.RDTIM16() - t0 >= wait {
                zm_line[zm_line_n] = 0
                return false
            }
        }
    }

    sub starts(uword prefix) -> bool {
        ubyte i = 0
        while @(prefix + i) != 0 {
            if zm_line[i] != @(prefix + i)
                return false
            i++
        }
        return true
    }

    ; the number in zm_line from position `at` (after spaces)
    sub line_number(ubyte at) -> uword {
        return number_at(&at)
    }

    ; the number at zm_line[@(pos)] after spaces; pos moves past it
    sub number_at(uword pos) -> uword {
        ubyte i = @(pos)
        while i < zm_line_n and zm_line[i] == iso:' '
            i++
        uword v = 0
        while i < zm_line_n and zm_line[i] >= iso:'0' and zm_line[i] <= iso:'9' {
            v = v * 10 + (zm_line[i] - iso:'0')
            i++
        }
        @(pos) = i
        return v
    }
}
