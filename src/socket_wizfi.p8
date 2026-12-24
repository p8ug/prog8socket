;
; Socket library: driver for a WIZnet WizFi360 Wi-Fi module, driven with
; its AT commands over a UART (the Wildbits/Foenix F256K2's, at $DD80).
; The port is socket_wizfi_port (socket_wizfi_port_platform.p8 of the
; target).  p8c (p8p8) only so far: the F256 is its only target.
;
; WizFi360 specifics:
;   - several connections (AT+CIPMUX=1): link ids 0-4, which are this
;     driver's slots.  AT+CIPSTART=id,"TCP"|"UDP",host,port opens one (the
;     module looks names up itself), AT+CIPSEND=id,n and then n bytes
;     after its "> " prompt send, AT+CIPCLOSE=id closes
;   - push model: what arrives comes on its own, "+IPD,id,len:" and len
;     bytes, in between the replies to commands (and "id,CLOSED" lines).
;     There is no passive receive mode (AT+CIPRECVMODE: the module does
;     not have it), and on the K2 nothing holds the module back: what
;     does not fit in the port's FIFO (2047 bytes, 0.17 s at 115200) is
;     lost.  So every call of the library empties the FIFO (pump()) into
;     the connections' rings (WIZFI_RING bytes each), and a program must
;     call it often enough while data comes: recv(), send() and
;     available() all do.  What does not fit in a ring is dropped too
;     (`drop` in driver_stats())
;   - UDP: each datagram is kept whole in the ring (with its length), so
;     recv() gives one datagram, cut to the buffer with EMSGSIZE.  One
;     larger than the ring is cut to it
;   - no half-close (when the peer closes, the module closes too), no
;     listen() yet
;   - init() closes what an earlier program left open (AT+CIPCLOSE=5),
;     and waits up to `timeout` for the module to be on the Wi-Fi.  Which
;     network it joins is saved in the module (AT+CWJAP_DEF), not here
;

%import socket_base
%import socket_wizfi_port_platform
%import socket_features

socket {
    %option ignore_unused

    str driver_name = "wizfi360"

    ; connections open at once: socket_features.WIZFI_SOCKETS, 1 to 5
    ; (the module's link ids 0-4)
    const ubyte MAX_CONNECTIONS = socket_features.WIZFI_SOCKETS
    ; a connection's receive ring (power of 2)
    const uword WZ_RING = socket_features.WIZFI_RING
    ; largest single send() (AT+CIPSEND takes up to 2048: half, so that an
    ; echo of a whole send fits in the default ring while send() waits for
    ; its SEND OK) / recv()
    const uword MAX_SEND = 1024
    const uword MAX_RECV = WZ_RING - 3

    uword wz_rings = memory("wizfi_rings", MAX_CONNECTIONS * WZ_RING, 256)
    ubyte[MAX_CONNECTIONS] wz_fd                ; $ff: slot free
    uword[MAX_CONNECTIONS] wz_head              ; next byte written
    uword[MAX_CONNECTIONS] wz_tail              ; next byte read
    bool[MAX_CONNECTIONS] wz_closed             ; "id,CLOSED" seen
    bool[MAX_CONNECTIONS] wz_up                 ; "id,CONNECT" seen
    bool[MAX_CONNECTIONS] wz_udp                ; datagrams: a length before each
    uword wz_next_port                          ; UDP: the next local port to use

    ; what the pump is doing: lines, or the bytes of a +IPD
    ubyte wz_slot                               ; the +IPD's slot ($ff: none of ours)
    uword wz_left                               ; its bytes still to come
    uword wz_record                             ; UDP: where its length goes in the ring
    uword wz_fill                               ; UDP: where its next byte goes (the
                                                ; ring's head moves on when it is whole)
    uword wz_kept                               ; UDP: its bytes put in the ring
    bool wz_in_data

    ; the line being read, and the last whole one (ascii)
    ubyte[100] wz_line
    ubyte wz_line_n
    ubyte wz_seg                                ; where the line's last part starts
    ubyte[100] wz_last
    ; the first line of a reply that is not its result (AT+GMR)
    str wz_info = "?" * 63
    str wz_cmd = "?" * 100
    str info_buffer = "?" * 63
    str stats_buffer = "?" * 64
    ubyte[255] wz_buf

    ; the reply to the command in progress
    ubyte wz_result
    bool wz_prompt                              ; "> ": AT+CIPSEND wants the bytes
    bool wz_dns_fail
    bool wz_no_ip

    const ubyte R_NONE = 0
    const ubyte R_OK = 1
    const ubyte R_ERROR = 2
    const ubyte R_SEND_OK = 3
    const ubyte R_SEND_FAIL = 4
    const ubyte R_BUSY = 5
    const ubyte R_TIMEOUT = 6

    ; diagnostics (driver_stats())
    uword wz_ipds
    uword wz_dropped                            ; bytes no ring had room for
    uword wz_busy                               ; commands sent again ("busy")
    uword wz_lines

    ; ------------------------------------------------------------------
    ; API
    ; ------------------------------------------------------------------

    sub init() -> bool {
        ubyte s
        for s in 0 to MAX_CONNECTIONS - 1
            wz_fd[s] = $ff
        wz_in_data = false
        wz_line_n = 0
        wz_seg = 0
        wz_last[0] = 0
        ; local ports for UDP: the module gives every link the same one
        wz_next_port = 50000 + (jiffies() & 4095)
        void socket_wizfi_port.init()
        ; an earlier program's AT+CIPSEND may still wait for its bytes:
        ; give it what it waits for (it then sends them), then AT
        if not modem_ok() {
            repeat MAX_SEND
                put(0)
            drain(30)
            if not modem_ok() {
                errno = ENODEV
                return false
            }
        }
        void command(iso:"ATE0", 60)
        void command(iso:"AT+CIPMODE=0", 60)
        ; what an earlier program left open: in either mode
        void command(iso:"AT+CIPCLOSE=5", 120)
        void command(iso:"AT+CIPCLOSE", 120)
        if command(iso:"AT+CIPMUX=1", 60) != R_OK
                or command(iso:"AT+CIPDINFO=0", 60) != R_OK {
            errno = EIO
            return false
        }
        wz_info[0] = 0
        info_buffer[0] = 0
        if command(iso:"AT+GMR", 60) == R_OK
            void strings.copy(wz_info, info_buffer)
        ; on the Wi-Fi?  STATUS:5 is not (yet: after a reset the module
        ; joins its saved network within a few seconds)
        uword t0 = jiffies()
        while wifi_status() == 5 and jiffies() - t0 < timeout {
            uword t1 = jiffies()
            while jiffies() - t1 < 30
                pump()
        }
        void ask_ip()
        errno = EOK
        return true
    }

    ; the module's identification (ascii), e.g. "AT version:1.1.2.0(Apr 12
    ; 2023 08:08:36)", and the speed
    str info_full = "?" * 80
    sub driver_info() -> uword {
        void strings.copy(info_buffer, info_full)
        void strings.append(info_full, iso:" ")
        void strings.append(info_full, socket_wizfi_port.speed_name)
        return info_full
    }

    ; the last line the module sent (ascii)
    sub driver_status() -> uword {
        return &wz_last
    }

    sub driver_stats() -> uword {
        stats_buffer[0] = 0
        stat(iso:"ipd ", wz_ipds)
        stat(iso:" drop ", wz_dropped)
        stat(iso:" busy ", wz_busy)
        stat(iso:" stall ", socket_wizfi_port.stalls)
        stat(iso:" lines ", wz_lines)
        return stats_buffer
    }

    sub stat(uword name, uword value) {
        uword text = conv.str_uw(value)
        if strings.length(stats_buffer) + strings.length(name) + strings.length(text) < len(stats_buffer) {
            void strings.append(stats_buffer, name)
            void strings.append(stats_buffer, text)
        }
    }

    ; our address (AT+CIFSR), asked again while it is 0.0.0.0
    ubyte[4] wz_ip
    sub local_ip(uword ip4) -> bool {
        if wz_ip[0] == 0 and not ask_ip() {
            errno = EIO
            return false
        }
        ubyte i
        for i in 0 to 3
            ip4[i] = wz_ip[i]
        errno = EOK
        return true
    }

    sub ask_ip() -> bool {
        wz_ip[0] = 0
        return command(iso:"AT+CIFSR", 60) == R_OK and wz_ip[0] != 0
    }

    ; set_option()'s: this driver has no options
    sub apply_options(ubyte fd) {
        sock_opts[fd] = 0
    }

    ; UDP: the local port for connect() (0: the module picks one)
    sub bind(ubyte fd, uword port) -> bool {
        if not valid_fd(fd)
            return false
        if sock_type[fd] != SOCK_DGRAM {
            errno = EOPNOTSUPP
            return false
        }
        if sock_state[fd] != STATE_CREATED {
            errno = EISCONN
            return false
        }
        sock_port[fd] = port
        errno = EOK
        return true
    }

    sub connect(ubyte fd, uword host, uword port) -> bool {
        if not valid_fd(fd)
            return false
        if sock_state[fd] != STATE_CREATED {
            errno = EISCONN
            return false
        }
        ubyte slot = free_slot()
        if slot == $ff {
            errno = EMFILE
            return false
        }
        bool udp = sock_type[fd] == SOCK_DGRAM
        ; "0.0.0.0": datagrams from anyone (UDP mode 2: the peer may change)
        bool any = udp and strings.compare(host, iso:"0.0.0.0") == 0
        wz_head[slot] = 0
        wz_tail[slot] = 0
        wz_closed[slot] = false
        wz_up[slot] = false
        wz_udp[slot] = udp
        wz_cmd[0] = 0
        add(iso:"AT+CIPSTART=")
        add(conv.str_ub(slot))
        add(if udp iso:",\"UDP\",\"" else iso:",\"TCP\",\"")
        add(host)
        add(iso:"\",")
        add(conv.str_uw(port))
        if udp {
            if sock_port[fd] == 0 {
                sock_port[fd] = wz_next_port
                wz_next_port++
                if wz_next_port < 50000
                    wz_next_port = 50000
            }
            add(iso:",")
            add(conv.str_uw(sock_port[fd]))
            add(if any iso:",2" else iso:",0")
        }
        wz_dns_fail = false
        wz_no_ip = false
        ; the module gives up on a TCP connection itself after about 10 s
        uword wait = max(timeout, 15 * 60)
        ubyte result = command(wz_cmd, wait)
        ; the OK must be this one's: its "id,CONNECT" comes first (an OK
        ; without it is a late one, e.g. of a close that took long)
        uword t0 = jiffies()
        while result == R_OK and not wz_up[slot] {
            result = wait_result(wait - (jiffies() - t0))
            if jiffies() - t0 >= wait
                result = R_TIMEOUT
        }
        when result {
            R_OK -> {
                wz_fd[slot] = fd
                sock_handle[fd] = slot
                sock_state[fd] = STATE_CONNECTED
                errno = EOK
                return true
            }
            R_TIMEOUT -> {
                errno = ETIMEDOUT
                ; it may still connect: not with nobody to read it
                void close_link(slot)
            }
            else -> {
                if wz_no_ip
                    errno = ENETDOWN
                else if wz_dns_fail or not dotted(host)
                    errno = EHOSTUNREACH
                else
                    errno = ECONNREFUSED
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
        if sock_state[fd] != STATE_CONNECTED or wz_closed[sock_handle[fd]] {
            ; also after the peer closed: the module has no half-close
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
        wz_cmd[0] = 0
        add(iso:"AT+CIPSEND=")
        add(conv.str_ub(slot))
        add(iso:",")
        add(conv.str_uw(size))
        ; the prompt, or ERROR when the link is gone
        wz_prompt = false
        ubyte result = command_until(wz_cmd, timeout, true)
        if not wz_prompt {
            if result == R_TIMEOUT {
                ; the prompt may still come, and then the module takes
                ; what follows as the bytes: give it them (NULs), so the
                ; next command is one, and close the link
                repeat size
                    put(0)
                void wait_result(60)
                void close_link(slot)
                errno = ETIMEDOUT
            } else
                errno = ECONNRESET
            wz_closed[slot] = true
            return SOCKET_ERROR
        }
        wz_result = R_NONE
        uword i
        for i in 0 to size - 1
            put(buf[i])
        result = wait_result(timeout)
        while result == R_OK
            result = wait_result(timeout)       ; (an OK before SEND OK)
        if result == R_SEND_OK {
            errno = EOK
            return size
        }
        if result == R_TIMEOUT
            errno = ETIMEDOUT
        else
            errno = ECONNRESET
        return SOCKET_ERROR
    }

    ; Never waits.  Returns the number of bytes received, 0 when the peer
    ; closed, or SOCKET_ERROR with errno EWOULDBLOCK when there is no data
    ; yet.  UDP: one datagram, cut to size with errno EMSGSIZE.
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
        pump()
        ubyte slot = sock_handle[fd]
        uword ring = wz_rings + (slot as uword) * WZ_RING
        uword tail = wz_tail[slot]
        uword head = wz_head[slot]
        if tail == head {
            if wz_closed[slot] and not wz_udp[slot] {
                sock_state[fd] = STATE_EOF
                errno = EOK
                return 0
            }
            errno = EWOULDBLOCK
            return SOCKET_ERROR
        }
        uword n = 0
        errno = EOK
        if wz_udp[slot] {
            uword dlen = mkword(ring[(tail + 1) & (WZ_RING - 1)], ring[tail])
            tail = (tail + 2) & (WZ_RING - 1)
            uword take = dlen
            if take > size {
                take = size
                errno = EMSGSIZE
            }
            while n < take {
                buf[n] = ring[tail]
                tail = (tail + 1) & (WZ_RING - 1)
                n++
            }
            tail = (tail + dlen - take) & (WZ_RING - 1)
        } else {
            while n < size and tail != head {
                buf[n] = ring[tail]
                tail = (tail + 1) & (WZ_RING - 1)
                n++
            }
        }
        wz_tail[slot] = tail
        return n
    }

    ; Close the socket.  The fd is always freed.
    sub close(ubyte fd) -> bool {
        if not valid_fd(fd)
            return false
        bool ok = true
        errno = EOK
        if sock_state[fd] == STATE_CONNECTED or sock_state[fd] == STATE_EOF {
            ubyte slot = sock_handle[fd]
            ; ERROR when the link is gone already: closed all the same
            if not wz_closed[slot] and not close_link(slot) {
                errno = EIO
                ok = false
            }
            wz_fd[slot] = $ff
        }
        free_fd(fd)
        return ok
    }

    ; AT+CIPCLOSE=slot; false when the module did not answer.  Its OK can
    ; take seconds: what the module has received for the link is sent to
    ; us first (32 KB take 3 s at 115200).
    sub close_link(ubyte slot) -> bool {
        wz_cmd[0] = 0
        add(iso:"AT+CIPCLOSE=")
        add(conv.str_ub(slot))
        return command(wz_cmd, max(timeout, 10 * 60)) != R_TIMEOUT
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
            if wz_fd[s] == $ff
                return s
        }
        return $ff
    }

    ; room in slot's ring
    sub room(ubyte s) -> uword {
        return (wz_tail[s] - wz_head[s] - 1) & (WZ_RING - 1)
    }

    ; Everything the module sent so far: lines (replies, "id,CLOSED") and
    ; +IPD data into the rings.  Called by every call of the library.
    sub pump() {
        repeat {
            ubyte n = socket_wizfi_port.read(&wz_buf, len(wz_buf))
            if n == 0
                return
            take(n)
        }
    }

    ; n bytes from wz_buf
    sub take(ubyte n) {
        ubyte i = 0
        while i < n {
            if wz_in_data {
                ; as many as there are, at once
                uword k = n - i
                if k > wz_left
                    k = wz_left
                data(&wz_buf + i, k)
                i += lsb(k)
                continue
            }
            ubyte b = wz_buf[i]
            i++
            ubyte g = wz_seg
            if b == 10 {
                ; A +IPD can come in the middle of a line, after a CR LF
                ; ("SEND ", +IPD and its data, "OK"): a line that ends in
                ; a space goes on after it
                if wz_line_n != 0 and wz_line[wz_line_n - 1] == iso:' '
                    wz_seg = wz_line_n
                else {
                    wz_line[wz_line_n] = 0
                    if wz_line_n != 0
                        line()
                    wz_line_n = 0
                    wz_seg = 0
                }
            } else if b == 13 {
                ; (a line ends with its LF)
            } else if wz_line_n == g and (b == iso:' ') {
                ; (after the prompt)
            } else if wz_line_n == g and b == iso:'>' {
                wz_prompt = true
            } else if b == iso:':' and wz_line_n >= g + 5 and wz_line[g] == iso:'+' and wz_line[g + 1] == iso:'I'
                    and wz_line[g + 2] == iso:'P' and wz_line[g + 3] == iso:'D' {
                wz_line[wz_line_n] = 0
                ipd(g + 5)
                wz_line_n = g
            } else if wz_line_n < len(wz_line) - 1 {
                wz_line[wz_line_n] = b
                wz_line_n++
            }
        }
    }

    ; "+IPD,id,len" is in wz_line, its numbers from `at` on: its bytes
    ; come next
    sub ipd(ubyte at) {
        wz_ipds++
        uword id = number_at(&at)
        at++
        wz_left = number_at(&at)
        wz_slot = $ff
        if id < MAX_CONNECTIONS and wz_fd[lsb(id)] != $ff
            wz_slot = lsb(id)
        if wz_left == 0
            return
        wz_in_data = true
        if wz_slot != $ff and wz_udp[wz_slot] {
            ; a datagram: its length first, if it fits whole (else cut)
            if room(wz_slot) < 3 {
                wz_slot = $ff
                return
            }
            wz_record = wz_head[wz_slot]
            wz_fill = (wz_record + 2) & (WZ_RING - 1)
            wz_kept = 0
        }
    }

    ; k bytes of a +IPD's data at p
    sub data(uword p, uword k) {
        wz_left -= k
        ubyte s = wz_slot
        if s == $ff
            wz_dropped += k
        else {
            uword ring = wz_rings + (s as uword) * WZ_RING
            bool udp = wz_udp[s]
            uword head = wz_head[s]
            if udp
                head = wz_fill
            uword fit = (wz_tail[s] - head - 1) & (WZ_RING - 1)
            if k > fit {
                wz_dropped += k - fit
                k = fit
            }
            repeat k {
                ring[head] = @(p)
                head = (head + 1) & (WZ_RING - 1)
                p++
            }
            if udp {
                wz_fill = head
                wz_kept += k
                ; whole: its length, then recv() may see it
                if wz_left == 0 and wz_kept != 0 {
                    ring[wz_record] = lsb(wz_kept)
                    ring[(wz_record + 1) & (WZ_RING - 1)] = msb(wz_kept)
                    wz_head[s] = head
                }
            } else
                wz_head[s] = head
        }
        if wz_left == 0
            wz_in_data = false
    }

    ; a whole line in wz_line
    sub line() {
        wz_lines++
        void strings.copy(&wz_line, &wz_last)
        if starts(iso:"OK")
            wz_result = R_OK
        else if starts(iso:"ERROR") or starts(iso:"FAIL")
            wz_result = R_ERROR
        else if starts(iso:"SEND OK")
            wz_result = R_SEND_OK
        else if starts(iso:"SEND FAIL")
            wz_result = R_SEND_FAIL
        else if starts(iso:"busy ")
            wz_result = R_BUSY
        else if starts(iso:"DNS Fail")
            wz_dns_fail = true
        else if starts(iso:"no ip")
            wz_no_ip = true
        else if wz_line[0] >= iso:'0' and wz_line[0] <= iso:'4' and wz_line[1] == iso:',' {
            ; "id,CONNECT", "id,CLOSED", "id,CONNECT FAIL"
            ; (a late CLOSED of the link's last use comes before its CONNECT)
            ubyte s = wz_line[0] - iso:'0'
            if s < MAX_CONNECTIONS {
                if starts_at(2, iso:"CLOSED")
                    wz_closed[s] = true
                else if wz_line_n == 9 and starts_at(2, iso:"CONNECT") {
                    wz_up[s] = true
                    wz_closed[s] = false
                }
            }
        } else if starts(iso:"+CIFSR:STAIP,")
            parse_ip(13)
        else if wz_info[0] == 0 and not starts(iso:"AT+") and not starts(iso:"ATE") and not starts(iso:"Recv ")
            void strings.ncopy(&wz_line, wz_info, len(wz_info) - 1)
    }

    ; the dotted address in wz_line from `at` into wz_ip
    sub parse_ip(ubyte at) {
        ubyte i
        for i in 0 to 3 {
            uword v = number_at(&at)
            if v > 255 or (i < 3 and wz_line[at] != iso:'.') {
                wz_ip[0] = 0
                return
            }
            wz_ip[i] = lsb(v)
            at++
        }
    }

    ; ------------------------------------------------------------------
    ; the module's command line
    ; ------------------------------------------------------------------

    ; does the module answer AT?  (Twice: the first may meet a line that
    ; something before us left half sent.)
    sub modem_ok() -> bool {
        repeat 2 {
            drain(10)
            if command(iso:"AT", 30) == R_OK
                return true
        }
        return false
    }

    ; read and forget what comes for `wait` jiffies (the rings keep data)
    sub drain(ubyte wait) {
        uword t0 = jiffies()
        while jiffies() - t0 < wait
            pump()
    }

    ; one byte out, reading what comes meanwhile (a byte takes 87 us at
    ; 115200, and the FIFO must not fill)
    sub put(ubyte b) {
        if not socket_wizfi_port.can_write() {
            uword t0 = jiffies()
            while not socket_wizfi_port.can_write() {
                pump()
                if jiffies() - t0 > 60 {
                    socket_wizfi_port.stalls++
                    return
                }
            }
        }
        socket_wizfi_port.write(b)
    }

    sub send_line(uword s) {
        while @(s) != 0 {
            put(@(s))
            s++
        }
        put(13)
        put(10)
    }

    ; append to wz_cmd
    sub add(uword s) {
        void strings.append(wz_cmd, s)
    }

    sub command(uword s, uword wait) -> ubyte {
        return command_until(s, wait, false)
    }

    ; Send a command and wait for its result (R_TIMEOUT after `wait`
    ; jiffies), or (prompt) for AT+CIPSEND's "> ".  "busy": sent again.
    sub command_until(uword s, uword wait, bool prompt) -> ubyte {
        ubyte result
        repeat 10 {
            wz_result = R_NONE
            wz_info[0] = 0
            send_line(s)
            uword t0 = jiffies()
            repeat {
                pump()
                result = wz_result
                if prompt {
                    ; AT+CIPSEND: the prompt, or ERROR (the link is gone).
                    ; Its OK comes before the prompt, and a SEND OK or FAIL
                    ; can be a late one of an earlier send.  An ERROR can
                    ; be one too (seen after a link was reset by its peer:
                    ; "ERROR", then "OK" and the prompt), so after one the
                    ; prompt is waited for a moment more
                    if wz_prompt
                        return R_OK
                    if result == R_ERROR {
                        uword t1 = jiffies()
                        while not wz_prompt and jiffies() - t1 < 20
                            pump()
                        if wz_prompt
                            return R_OK
                    } else if result != R_BUSY
                        result = R_NONE
                }
                if result != R_NONE or jiffies() - t0 >= wait
                    break
            }
            if result != R_BUSY
                break
            wz_busy++
            drain(10)
        }
        if result == R_NONE
            return R_TIMEOUT
        return result
    }

    ; wait for the next result (after the bytes of AT+CIPSEND)
    sub wait_result(uword wait) -> ubyte {
        wz_result = R_NONE
        uword t0 = jiffies()
        repeat {
            pump()
            if wz_result != R_NONE
                return wz_result
            if jiffies() - t0 >= wait
                return R_TIMEOUT
        }
    }

    ; AT+CIPSTATUS's "STATUS:n" (5: not on a network), 0 when unknown
    sub wifi_status() -> ubyte {
        if command(iso:"AT+CIPSTATUS", 60) != R_OK
            return 0
        if wz_info[0] == iso:'S' and wz_info[6] == iso:':'
            return wz_info[7] - iso:'0'
        return 0
    }

    sub starts(uword prefix) -> bool {
        return starts_at(0, prefix)
    }

    sub starts_at(ubyte at, uword prefix) -> bool {
        while @(prefix) != 0 {
            if wz_line[at] != @(prefix)
                return false
            at++
            prefix++
        }
        return true
    }

    ; the number at wz_line[@(pos)], after spaces and a quote; pos moves
    ; past it
    sub number_at(uword pos) -> uword {
        ubyte i = @(pos)
        while i < wz_line_n and (wz_line[i] == iso:' ' or wz_line[i] == iso:'"')
            i++
        uword v = 0
        while i < wz_line_n and wz_line[i] >= iso:'0' and wz_line[i] <= iso:'9' {
            v = v * 10 + (wz_line[i] - iso:'0')
            i++
        }
        @(pos) = i
        return v
    }
}
