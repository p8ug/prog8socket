;
; Socket library: driver for a WIZnet W6100, a wired Ethernet chip with
; TCP and UDP of its own (the Wildbits/Foenix F256K2's).  How the machine
; reaches the chip is socket_w6100_port (socket_w6100_port_platform.p8 of
; the target): read and write bytes at a 16 bit address in one of its
; blocks.  p8c (p8p8) only so far: the F256 is its only target.
;
; W6100 specifics:
;   - 8 sockets of its own, each with registers and a send and a
;     receive buffer.  Sockets 0 to W6100_SOCKETS-1 are this driver's
;     connections; socket 7 asks DHCP and DNS.  The chip has 16 KB for
;     each way: every send buffer is 2 KB (its default); socket 0, the
;     first connection, receives into 8 KB, sockets 1-3 and 7 into 2 KB
;     (init(), RX_KB; with W6100_SOCKETS above 4 every socket has 2 KB).  A bigger buffer is a bigger TCP window: with 2 KB
;     a stream that was read in bursts (a video player waiting for the
;     raster) stalled for seconds at a time
;   - TCP acknowledges at once (Sn_MR's ND): with the chip's delayed
;     acknowledgement a sender with a small window waits for it
;   - no DHCP and no DNS in the chip: init() asks a DHCP server over UDP
;     when the chip has no address yet (after power on), and connect()
;     looks names up with the DNS server DHCP named (or 8.8.8.8).  The
;     address stays in the chip until it is powered off, so a later
;     program skips DHCP; the DNS server is kept in the chip too, in
;     SLDIPR (the socket-less commands' address, which this driver does
;     not use otherwise)
;   - the chip has no MAC address of its own: w6_mac is written to it when
;     it has none (set w6_mac before init() for another one)
;   - UDP: one datagram per recv(), from the connected peer only (others
;     are dropped: `skip` in driver_stats()); "0.0.0.0" takes them from
;     anyone and sends to the last one it got one from
;   - TCP: the peer's close is a half-close (send() still works); listen()
;     with one listener at a time
;

%import socket_base
%import socket_w6100_port_platform
%import socket_features

socket {
    %option ignore_unused

    str driver_name = "w6100"

    ; connections open at once: socket_features.W6100_SOCKETS, 1 to 7
    const ubyte MAX_CONNECTIONS = socket_features.W6100_SOCKETS
    ; a socket's buffers in the chip
    const uword MAX_SEND = 2048
    const uword MAX_RECV = 2048
    ; the largest datagram send() sends (Ethernet's, no fragments)
    const uword MAX_DATAGRAM = 1472

    ; the chip socket of DHCP and DNS
    const ubyte SVC = 7

    ; common registers
    const uword CIDR = $0000
    const uword VER = $0002
    const uword PHYSR = $3000
    const uword SHAR = $4120
    const uword GAR = $4130
    const uword SUBR = $4134
    const uword SIPR = $4138
    const uword SLDIPR = $418c
    const uword NETLCKR = $41f5
    ; socket registers
    const uword Sn_MR = $0000
    const uword Sn_CR = $0010
    const uword Sn_IR = $0020
    const uword Sn_IRCLR = $0028
    const uword Sn_SR = $0030
    const uword Sn_PORTR = $0114
    const uword Sn_DIPR = $0120
    const uword Sn_DPORTR = $0140
    const uword Sn_TX_FSR = $0204
    const uword Sn_TX_WR = $020c
    const uword Sn_RX_RSR = $0224
    const uword Sn_RX_RD = $0228

    const ubyte MR_TCP4 = $01
    const ubyte MR_UDP4 = $02
    const ubyte MR_ND = $20                 ; TCP: no delayed acknowledgement
    const uword Sn_RX_BSR = $0220
    ; each socket's receive buffer in KB (16 together): socket 0 takes the
    ; room of 4-6 when they are not connections, otherwise all have 2
    ubyte[8] RX_KB = [8, 2, 2, 2, 0, 0, 0, 2]
    ubyte[8] RX_KB_EVEN = [2, 2, 2, 2, 2, 2, 2, 2]
    const ubyte CR_OPEN = $01
    const ubyte CR_LISTEN = $02
    const ubyte CR_CONNECT = $04
    const ubyte CR_DISCON = $08
    const ubyte CR_CLOSE = $10
    const ubyte CR_SEND = $20
    const ubyte CR_RECV = $40
    const ubyte IR_SENDOK = $10
    const ubyte IR_TIMEOUT = $08
    const ubyte SR_CLOSED = $00
    const ubyte SR_INIT = $13
    const ubyte SR_LISTEN = $14
    const ubyte SR_ESTABLISHED = $17
    const ubyte SR_CLOSE_WAIT = $1c
    const ubyte SR_UDP = $22

    ; the MAC address the chip gets when it has none (locally administered)
    ubyte[6] w6_mac = [$02, $f2, $56, $4b, $32, $01]

    ubyte[8] w6_fd                  ; $ff: free, $fe: the listener's
    bool[8] w6_udp
    bool[8] w6_any                  ; UDP to "0.0.0.0": from anyone
    bool[8] w6_sending              ; a SEND whose SENDOK has not come yet
    ubyte[8 * 4] w6_peer            ; UDP: the peer's address
    uword[8] w6_peer_port
    uword w6_next_port

    ubyte w6_lfd = $ff              ; the listening fd
    ubyte w6_lslot = $ff            ; its chip socket, listening
    uword w6_lport

    ubyte[4] w6_dns
    ubyte[8] w6_tmp
    ; a datagram's header: info (2), address (4), port (2)
    ubyte[8] w6_hdr
    uword w6_pkt = memory("w6100_pkt", 600, 0)
    uword w6_xid

    ; diagnostics (driver_stats())
    uword w6_skipped                ; datagrams not from the peer
    uword w6_dhcp_ms

    str info_buffer = "?" * 63
    str status_buffer = "?" * 40
    str stats_buffer = "?" * 64

    ; ------------------------------------------------------------------
    ; API
    ; ------------------------------------------------------------------

    sub init() -> bool {
        ubyte s
        for s in 0 to 7 {
            w6_fd[s] = $ff
            w6_sending[s] = false
        }
        w6_lfd = $ff
        w6_lslot = $ff
        w6_next_port = 49152 + (jiffies() & 4095)
        void socket_w6100_port.init()
        if socket_w6100_port.read_byte(CIDR, 0) != $61 {
            errno = ENODEV
            return false
        }
        ; what an earlier program left open; the receive buffers' sizes
        for s in 0 to 7 {
            command(s, CR_CLOSE)
            socket_w6100_port.write_byte(Sn_RX_BSR, sreg_block(s), if MAX_CONNECTIONS <= 4 RX_KB[s] else RX_KB_EVEN[s])
        }
        get(SHAR, 0, 6)
        if (w6_tmp[0] | w6_tmp[1] | w6_tmp[2] | w6_tmp[3] | w6_tmp[4] | w6_tmp[5]) == 0 {
            socket_w6100_port.write_byte(NETLCKR, 0, $3a)
            socket_w6100_port.write(SHAR, 0, &w6_mac, 6)
            socket_w6100_port.write_byte(NETLCKR, 0, $c5)
        }
        ; the cable
        uword t0 = jiffies()
        while not link_up() {
            if jiffies() - t0 >= timeout {
                errno = ENETDOWN
                return false
            }
        }
        get(SIPR, 0, 4)
        if w6_tmp[0] == 0 {
            if not dhcp() {
                errno = ENETDOWN
                return false
            }
        }
        get(SLDIPR, 0, 4)
        for s in 0 to 3
            w6_dns[s] = w6_tmp[s]
        if w6_dns[0] == 0 {
            w6_dns[0] = 8
            w6_dns[1] = 8
            w6_dns[2] = 8
            w6_dns[3] = 8
        }
        errno = EOK
        return true
    }

    sub link_up() -> bool {
        return socket_w6100_port.read_byte(PHYSR, 0) & 1 != 0
    }

    ; "w6100 4661 100m full", or "... link down"
    sub driver_info() -> uword {
        info_buffer[0] = 0
        void strings.append(info_buffer, iso:"w6100 ")
        get(VER, 0, 2)
        void strings.append(info_buffer, conv.str_ubhex(w6_tmp[0]))
        void strings.append(info_buffer, conv.str_ubhex(w6_tmp[1]))
        ubyte phy = socket_w6100_port.read_byte(PHYSR, 0)
        if phy & 1 == 0
            void strings.append(info_buffer, iso:" link down")
        else {
            void strings.append(info_buffer, if phy & 2 != 0 iso:" 10m" else iso:" 100m")
            void strings.append(info_buffer, if phy & 4 != 0 iso:" half" else iso:" full")
        }
        return info_buffer
    }

    ; the state of the chip sockets 0-3 (Sn_SR), e.g. "sr 17 00 00 00"
    sub driver_status() -> uword {
        status_buffer[0] = 0
        void strings.append(status_buffer, iso:"sr")
        ubyte s
        for s in 0 to min(MAX_CONNECTIONS, 4) - 1 {
            void strings.append(status_buffer, iso:" ")
            void strings.append(status_buffer, conv.str_ubhex(sreg(s, Sn_SR)))
        }
        return status_buffer
    }

    sub driver_stats() -> uword {
        stats_buffer[0] = 0
        stat(iso:"skip ", w6_skipped)
        stat(iso:" stuck ", socket_w6100_port.stuck)
        stat(iso:" dhcp ", w6_dhcp_ms)
        return stats_buffer
    }

    sub stat(uword name, uword value) {
        uword text = conv.str_uw(value)
        if strings.length(stats_buffer) + strings.length(name) + strings.length(text) < len(stats_buffer) {
            void strings.append(stats_buffer, name)
            void strings.append(stats_buffer, text)
        }
    }

    sub local_ip(uword ip4) -> bool {
        get(SIPR, 0, 4)
        ubyte i
        for i in 0 to 3
            ip4[i] = w6_tmp[i]
        if w6_tmp[0] == 0 {
            errno = ENETDOWN
            return false
        }
        errno = EOK
        return true
    }

    ; set_option()'s: this driver has no options
    sub apply_options(ubyte fd) {
        sock_opts[fd] = 0
    }

    ; the local port for connect() (0: one is picked)
    sub bind(ubyte fd, uword port) -> bool {
        if not valid_fd(fd)
            return false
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
        ubyte[4] ip
        if not parse_ip(host, &ip) {
            if not resolve(host, &ip) {
                errno = EHOSTUNREACH
                return false
            }
        }
        if sock_port[fd] == 0
            sock_port[fd] = next_port()
        w6_udp[slot] = udp
        w6_any[slot] = udp and (ip[0] | ip[1] | ip[2] | ip[3]) == 0
        w6_sending[slot] = false
        ubyte i
        for i in 0 to 3
            w6_peer[slot * 4 + i] = ip[i]
        w6_peer_port[slot] = port
        if not open(slot, if udp MR_UDP4 else MR_TCP4, sock_port[fd]) {
            errno = EIO
            return false
        }
        set_peer(slot, &ip, port)
        if not udp {
            command(slot, CR_CONNECT)
            uword t0 = jiffies()
            repeat {
                ubyte sr = sreg(slot, Sn_SR)
                if sr == SR_ESTABLISHED or sr == SR_CLOSE_WAIT {
                    ; the connection's own pointers (CONNECT set them)
                    w6_txwr[slot] = sreg16(slot, Sn_TX_WR)
                    break
                }
                if sr == SR_CLOSED {
                    if sreg(slot, Sn_IR) & IR_TIMEOUT != 0
                        errno = ETIMEDOUT
                    else
                        errno = ECONNREFUSED
                    return false
                }
                if jiffies() - t0 >= max(timeout, 2 * 60) {
                    command(slot, CR_CLOSE)
                    errno = ETIMEDOUT
                    return false
                }
            }
        }
        w6_fd[slot] = fd
        sock_handle[fd] = slot
        sock_state[fd] = STATE_CONNECTED
        errno = EOK
        return true
    }

    ; Sends up to MAX_SEND bytes (a datagram: up to MAX_DATAGRAM, whole),
    ; returns the number sent or SOCKET_ERROR
    sub send(ubyte fd, uword buf, uword size) -> uword {
        if not valid_fd(fd)
            return SOCKET_ERROR
        if sock_state[fd] != STATE_CONNECTED and sock_state[fd] != STATE_EOF {
            errno = ENOTCONN
            return SOCKET_ERROR
        }
        ubyte slot = sock_handle[fd]
        if size == 0 {
            errno = EOK
            return 0
        }
        if w6_udp[slot] {
            if size > MAX_DATAGRAM {
                errno = EMSGSIZE
                return SOCKET_ERROR
            }
            if w6_any[slot] and w6_peer[slot * 4] == 0 {
                ; nobody sent us one yet
                errno = ENOTCONN
                return SOCKET_ERROR
            }
            put_data(slot, buf, size)
            if not sent(slot) {
                errno = EHOSTUNREACH
                return SOCKET_ERROR
            }
            errno = EOK
            return size
        }
        if size > MAX_SEND
            size = MAX_SEND
        ; the last SEND must be done before the next
        if w6_sending[slot] and not sent(slot) {
            errno = ECONNRESET
            return SOCKET_ERROR
        }
        ; room in the chip's buffer
        uword t0 = jiffies()
        uword room
        repeat {
            ubyte sr = sreg(slot, Sn_SR)
            if sr != SR_ESTABLISHED and sr != SR_CLOSE_WAIT {
                errno = ECONNRESET
                return SOCKET_ERROR
            }
            room = sreg16(slot, Sn_TX_FSR)
            if room != 0
                break
            if jiffies() - t0 >= timeout {
                errno = ETIMEDOUT
                return SOCKET_ERROR
            }
        }
        if size > room
            size = room
        put_data(slot, buf, size)
        w6_sending[slot] = true
        errno = EOK
        return size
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
        ubyte slot = sock_handle[fd]
        if w6_udp[slot]
            return recv_udp(slot, buf, size)
        uword n = sreg16(slot, Sn_RX_RSR)
        if n == 0 {
            ubyte sr = sreg(slot, Sn_SR)
            if sr != SR_CLOSE_WAIT and sr != SR_CLOSED {
                errno = EWOULDBLOCK
                return SOCKET_ERROR
            }
            ; the last bytes and the FIN may have come between the two
            ; reads: the end only when there is still nothing
            n = sreg16(slot, Sn_RX_RSR)
            if n == 0 {
                sock_state[fd] = STATE_EOF
                errno = EOK
                return 0
            }
        }
        if n > size
            n = size
        uword ptr = sreg16(slot, Sn_RX_RD)
        read_data(ptr, rx_block(slot), buf, n)
        set16(slot, Sn_RX_RD, ptr + n)
        command(slot, CR_RECV)
        errno = EOK
        return n
    }

    ; recv(), the bytes to a 24-bit address of the flat memory instead of
    ; a buffer: the F256K2 in the 65816's native mode only (p8p8's f256flat
    ; target), where they go from the chip's FIFO straight there.  On f256
    ; SOCKET_ERROR with errno EINVAL.
    sub recv_far(ubyte fd, long dest, uword size) -> uword {
        if not socket_w6100_fifo.far() {
            errno = EINVAL
            return SOCKET_ERROR
        }
        w6_far_dest = dest
        w6_far = true
        uword n = recv(fd, 0, size)
        w6_far = false
        return n
    }

    long w6_far_dest
    bool w6_far

    ; received bytes from the chip's receive buffer to buf, or to
    ; w6_far_dest for recv_far()
    sub read_data(uword ptr, ubyte block, uword buf, uword n) {
        if w6_far
            socket_w6100_port.read_far(ptr, block, lsw(w6_far_dest), lsb(msw(w6_far_dest)), n)
        else
            socket_w6100_port.read(ptr, block, buf, n)
    }

    ; one datagram from the peer (or anyone, w6_any)
    sub recv_udp(ubyte slot, uword buf, uword size) -> uword {
        repeat {
            uword dlen = next_datagram(slot)
            if dlen == $ffff {
                errno = EWOULDBLOCK
                return SOCKET_ERROR
            }
            uword port = mkword(w6_hdr[6], w6_hdr[7])
            ubyte i
            if w6_any[slot] {
                set_peer(slot, &w6_hdr + 2, port)
                for i in 0 to 3
                    w6_peer[slot * 4 + i] = w6_hdr[2 + i]
            } else if port != w6_peer_port[slot] or not from_peer(slot) {
                drop_datagram(slot, dlen)
                w6_skipped++
                continue
            }
            errno = EOK
            uword n = dlen
            if n > size {
                n = size
                errno = EMSGSIZE
            }
            if n != 0
                read_data(w6_rd, rx_block(slot), buf, n)
            drop_datagram(slot, dlen)
            return n
        }
    }

    sub from_peer(ubyte slot) -> bool {
        ubyte i
        for i in 0 to 3 {
            if w6_hdr[2 + i] != w6_peer[slot * 4 + i]
                return false
        }
        return true
    }

    ; Close the socket.  The fd is always freed.
    sub close(ubyte fd) -> bool {
        if not valid_fd(fd)
            return false
        errno = EOK
        if sock_state[fd] == STATE_LISTENING {
            if w6_lslot != $ff {
                command(w6_lslot, CR_CLOSE)
                w6_fd[w6_lslot] = $ff
            }
            w6_lslot = $ff
            w6_lfd = $ff
        } else if sock_state[fd] == STATE_CONNECTED or sock_state[fd] == STATE_EOF {
            ubyte slot = sock_handle[fd]
            if not w6_udp[slot] {
                ; the FIN, after what is still to send
                command(slot, CR_DISCON)
                uword t0 = jiffies()
                while sreg(slot, Sn_SR) != SR_CLOSED and jiffies() - t0 < 60 { }
            }
            command(slot, CR_CLOSE)
            w6_fd[slot] = $ff
        }
        free_fd(fd)
        return true
    }

    sub listen(ubyte fd, uword port) -> bool {
        if not valid_fd(fd)
            return false
        if sock_state[fd] != STATE_CREATED or sock_type[fd] != SOCK_STREAM or port == 0 {
            errno = EINVAL
            return false
        }
        if w6_lfd != $ff {
            errno = EADDRINUSE
            return false
        }
        w6_lfd = fd
        w6_lport = port
        sock_port[fd] = port
        sock_state[fd] = STATE_LISTENING
        if not arm_listen() {
            sock_state[fd] = STATE_CREATED
            w6_lfd = $ff
            errno = EMFILE
            return false
        }
        errno = EOK
        return true
    }

    ; a free chip socket listening on w6_lport
    sub arm_listen() -> bool {
        if w6_lslot != $ff
            return true
        ubyte s = free_slot()
        if s == $ff
            return false
        w6_udp[s] = false
        w6_sending[s] = false
        if not open(s, MR_TCP4, w6_lport)
            return false
        command(s, CR_LISTEN)
        w6_fd[s] = $fe
        w6_lslot = s
        return true
    }

    ; Never waits: a new socket for a connection the listener took in, or
    ; EWOULDBLOCK
    sub accept(ubyte fd) -> ubyte {
        if not valid_fd(fd)
            return INVALID_SOCKET
        if sock_state[fd] != STATE_LISTENING {
            errno = EINVAL
            return INVALID_SOCKET
        }
        errno = EWOULDBLOCK
        if w6_lslot == $ff {
            void arm_listen()
            return INVALID_SOCKET
        }
        ubyte s = w6_lslot
        ubyte sr = sreg(s, Sn_SR)
        if sr == SR_CLOSED {
            ; a connection that came and went: listen again
            w6_fd[s] = $ff
            w6_lslot = $ff
            void arm_listen()
            return INVALID_SOCKET
        }
        if sr != SR_ESTABLISHED and sr != SR_CLOSE_WAIT
            return INVALID_SOCKET
        ubyte newfd = create(SOCK_STREAM)
        if newfd == INVALID_SOCKET
            return INVALID_SOCKET       ; it waits until there is one
        w6_fd[s] = newfd
        w6_txwr[s] = sreg16(s, Sn_TX_WR)
        w6_lslot = $ff
        sock_handle[newfd] = s
        sock_port[newfd] = w6_lport
        sock_state[newfd] = STATE_CONNECTED
        void arm_listen()
        errno = EOK
        return newfd
    }

    ; ------------------------------------------------------------------
    ; the chip
    ; ------------------------------------------------------------------

    ; the blocks (the SPI frame's control byte: BSB << 3)
    sub sreg_block(ubyte s) -> ubyte {
        return s << 5 | $08
    }
    sub tx_block(ubyte s) -> ubyte {
        return s << 5 | $10
    }
    sub rx_block(ubyte s) -> ubyte {
        return s << 5 | $18
    }

    ; n bytes of a register (block 0: common) into w6_tmp
    sub get(uword addr, ubyte block, ubyte n) {
        socket_w6100_port.read(addr, block, &w6_tmp, n)
    }

    sub sreg(ubyte s, uword addr) -> ubyte {
        return socket_w6100_port.read_byte(addr, sreg_block(s))
    }

    ; a 16 bit socket register, read until two reads agree (the chip may
    ; change it between its two bytes)
    sub sreg16(ubyte s, uword addr) -> uword {
        uword value = 0
        repeat 8 {
            get(addr, sreg_block(s), 2)
            value = mkword(w6_tmp[0], w6_tmp[1])
            get(addr, sreg_block(s), 2)
            if value == mkword(w6_tmp[0], w6_tmp[1])
                break
        }
        return value
    }

    sub set16(ubyte s, uword addr, uword value) {
        w6_tmp[0] = msb(value)
        w6_tmp[1] = lsb(value)
        socket_w6100_port.write(addr, sreg_block(s), &w6_tmp, 2)
    }

    ; a command, and the wait until the chip took it
    sub command(ubyte s, ubyte c) {
        socket_w6100_port.write_byte(Sn_CR, sreg_block(s), c)
        repeat 2000 {
            if sreg(s, Sn_CR) == 0
                return
        }
    }

    ; the chip socket closed, then opened as TCP or UDP on a local port
    sub open(ubyte s, ubyte mode, uword port) -> bool {
        command(s, CR_CLOSE)
        socket_w6100_port.write_byte(Sn_IRCLR, sreg_block(s), $ff)
        socket_w6100_port.write_byte(Sn_MR, sreg_block(s), if mode == MR_TCP4 mode | MR_ND else mode)
        set16(s, Sn_PORTR, port)
        command(s, CR_OPEN)
        ubyte want = if mode == MR_UDP4 SR_UDP else SR_INIT
        repeat 200 {
            if sreg(s, Sn_SR) == want {
                w6_txwr[s] = sreg16(s, Sn_TX_WR)
                return true
            }
        }
        return false
    }

    sub set_peer(ubyte s, uword ip4, uword port) {
        socket_w6100_port.write(Sn_DIPR, sreg_block(s), ip4, 4)
        set16(s, Sn_DPORTR, port)
    }

    ; n bytes into the socket's send buffer, and SEND.  Where they go is
    ; kept here (w6_txwr, from Sn_TX_WR when the socket opened)
    uword[8] w6_txwr
    sub put_data(ubyte s, uword buf, uword n) {
        uword ptr = w6_txwr[s]
        socket_w6100_port.write(ptr, tx_block(s), buf, n)
        ptr += n
        w6_txwr[s] = ptr
        set16(s, Sn_TX_WR, ptr)
        command(s, CR_SEND)
    }

    ; the SEND done: SENDOK, or false on a timeout (TCP: no ACK; UDP: no
    ; ARP answer) or when the socket closed
    sub sent(ubyte s) -> bool {
        w6_sending[s] = false
        uword t0 = jiffies()
        repeat {
            ubyte ir = sreg(s, Sn_IR)
            if ir & IR_SENDOK != 0 {
                socket_w6100_port.write_byte(Sn_IRCLR, sreg_block(s), IR_SENDOK)
                return true
            }
            if ir & IR_TIMEOUT != 0 {
                socket_w6100_port.write_byte(Sn_IRCLR, sreg_block(s), IR_TIMEOUT)
                return false
            }
            if sreg(s, Sn_SR) == SR_CLOSED or jiffies() - t0 >= timeout
                return false
        }
    }

    ; The next datagram's header into w6_hdr and where its data starts
    ; into w6_rd; its length, $ffff when there is none.  Sn_RX_RD is
    ; written only with the RECV that follows (done_datagram()): read back
    ; before it, the chip gave the old value.
    uword w6_rd
    sub next_datagram(ubyte s) -> uword {
        if sreg16(s, Sn_RX_RSR) < 8
            return $ffff
        uword ptr = sreg16(s, Sn_RX_RD)
        socket_w6100_port.read(ptr, rx_block(s), &w6_hdr, 8)
        w6_rd = ptr + 8
        return mkword(w6_hdr[0] & 7, w6_hdr[1])
    }

    ; past the datagram of next_datagram()
    sub drop_datagram(ubyte s, uword dlen) {
        set16(s, Sn_RX_RD, w6_rd + dlen)
        command(s, CR_RECV)
    }

    sub free_slot() -> ubyte {
        ubyte s
        for s in 0 to MAX_CONNECTIONS - 1 {
            if w6_fd[s] == $ff
                return s
        }
        return $ff
    }

    ; the next ephemeral port (49152-65535) that no open socket holds: the
    ; counter comes back round every 16384 connections, and a port still
    ; in use (a long lived connection, the listener) would give the same
    ; four-tuple, and the connect would time out
    sub next_port() -> uword {
        repeat {
            w6_next_port++
            if w6_next_port < 49152
                w6_next_port = 49152
            if not port_in_use(w6_next_port)
                return w6_next_port
        }
    }

    sub port_in_use(uword port) -> bool {
        if w6_lfd != $ff and w6_lport == port
            return true
        ubyte s
        for s in 0 to 7 {
            ubyte fd = w6_fd[s]
            if fd < $fe and sock_port[fd] == port
                return true
        }
        return false
    }

    ; "a.b.c.d" (ascii) into ip4
    sub parse_ip(uword p, uword ip4) -> bool {
        ubyte part
        for part in 0 to 3 {
            uword value = 0
            ubyte digits = 0
            while @(p) >= iso:'0' and @(p) <= iso:'9' {
                value = value * 10 + (@(p) - iso:'0')
                digits++
                p++
                if value > 255
                    return false
            }
            if digits == 0
                return false
            ip4[part] = lsb(value)
            if part != 3 {
                if @(p) != iso:'.'
                    return false
                p++
            }
        }
        return @(p) == 0
    }

    ; ------------------------------------------------------------------
    ; DHCP and DNS, on chip socket SVC
    ; ------------------------------------------------------------------

    ; one datagram to ip4:port from w6_pkt, and the wait for SENDOK
    sub svc_send(uword ip4, uword port, uword n) -> bool {
        set_peer(SVC, ip4, port)
        put_data(SVC, w6_pkt, n)
        return sent(SVC)
    }

    ; a datagram from port into w6_pkt within `wait` jiffies: its length
    ; (cut to the buffer), 0 when none came
    sub svc_recv(uword port, uword wait) -> uword {
        uword t0 = jiffies()
        repeat {
            uword dlen = next_datagram(SVC)
            if dlen != $ffff {
                uword n = min(dlen, 600)
                if mkword(w6_hdr[6], w6_hdr[7]) == port and n != 0 {
                    socket_w6100_port.read(w6_rd, rx_block(SVC), w6_pkt, n)
                    drop_datagram(SVC, dlen)
                    return n
                }
                drop_datagram(SVC, dlen)
            }
            if jiffies() - t0 >= wait
                return 0
        }
    }

    ubyte[4] broadcast = [255, 255, 255, 255]
    ubyte[4] dh_ip                  ; offered
    ubyte[4] dh_server
    ubyte[4] dh_mask
    ubyte[4] dh_router
    ubyte[4] dh_dns
    ubyte dh_type

    ; An address from a DHCP server: DISCOVER, OFFER, REQUEST, ACK, three
    ; tries of two seconds each.  The address, mask, router and DNS server
    ; go into the chip.
    sub dhcp() -> bool {
        uword t0 = jiffies()
        if not open(SVC, MR_UDP4, 68)
            return false
        w6_xid += jiffies() | 1
        bool ok = false
        repeat 3 {
            dh_build(1)
            if not svc_send(&broadcast, 67, 300)
                continue
            if not dh_wait(2)
                continue
            dh_build(3)
            if not svc_send(&broadcast, 67, 300)
                continue

            if dh_wait(5) {
                ok = true
                break
            }
        }
        command(SVC, CR_CLOSE)
        if not ok
            return false
        socket_w6100_port.write_byte(NETLCKR, 0, $3a)
        socket_w6100_port.write(SIPR, 0, &dh_ip, 4)
        socket_w6100_port.write(SUBR, 0, &dh_mask, 4)
        socket_w6100_port.write(GAR, 0, &dh_router, 4)
        socket_w6100_port.write(SLDIPR, 0, &dh_dns, 4)
        socket_w6100_port.write_byte(NETLCKR, 0, $c5)
        w6_dhcp_ms = (jiffies() - t0) * 16
        return true
    }

    ; a DHCP message of the type (1 DISCOVER, 3 REQUEST) in w6_pkt, padded
    ; to 300 bytes
    sub dh_build(ubyte kind) {
        sys.memset(w6_pkt, 300, 0)
        w6_pkt[0] = 1               ; a request
        w6_pkt[1] = 1               ; Ethernet
        w6_pkt[2] = 6
        w6_pkt[4] = msb(w6_xid)
        w6_pkt[5] = lsb(w6_xid)
        w6_pkt[6] = $f2
        w6_pkt[7] = $56
        w6_pkt[10] = $80            ; answer by broadcast: we have no address
        get(SHAR, 0, 6)
        ubyte i
        for i in 0 to 5
            w6_pkt[28 + i] = w6_tmp[i]
        w6_pkt[236] = 99            ; the magic cookie
        w6_pkt[237] = 130
        w6_pkt[238] = 83
        w6_pkt[239] = 99
        uword at = 240
        w6_pkt[at] = 53             ; the message type
        w6_pkt[at + 1] = 1
        w6_pkt[at + 2] = kind
        at += 3
        if kind == 3 {
            w6_pkt[at] = 50         ; the address offered
            w6_pkt[at + 1] = 4
            w6_pkt[at + 6] = 54     ; from this server
            w6_pkt[at + 7] = 4
            for i in 0 to 3 {
                w6_pkt[at + 2 + i] = dh_ip[i]
                w6_pkt[at + 8 + i] = dh_server[i]
            }
            at += 12
        }
        w6_pkt[at] = 55             ; asking for: mask, router, DNS
        w6_pkt[at + 1] = 3
        w6_pkt[at + 2] = 1
        w6_pkt[at + 3] = 3
        w6_pkt[at + 4] = 6
        w6_pkt[at + 5] = 255
    }

    ; the answer to dh_build(1) (an OFFER: true) or (3) (an ACK: true, a
    ; NAK: false), within seconds
    sub dh_wait(ubyte seconds) -> bool {
        uword t0 = jiffies()
        while jiffies() - t0 < (seconds as uword) * 60 {
            uword n = svc_recv(67, 30)
            if n < 244 or w6_pkt[0] != 2 or w6_pkt[4] != msb(w6_xid) or w6_pkt[5] != lsb(w6_xid)
                continue
            dh_type = 0
            ubyte i
            for i in 0 to 3
                dh_ip[i] = w6_pkt[16 + i]
            uword at = 240
            while at + 1 < n {
                ubyte opt = w6_pkt[at]
                if opt == 255
                    break
                if opt == 0 {
                    at++
                    continue
                }
                ubyte size = w6_pkt[at + 1]
                uword v = w6_pkt + at + 2
                when opt {
                    53 -> dh_type = v[0]
                    54 -> copy4(v, &dh_server)
                    1 -> copy4(v, &dh_mask)
                    3 -> copy4(v, &dh_router)
                    6 -> copy4(v, &dh_dns)
                }
                at += size + 2
            }
            if dh_type == 2 or dh_type == 5
                return true
            if dh_type == 6
                return false
        }
        return false
    }

    sub copy4(uword src, uword dest) {
        dest[0] = src[0]
        dest[1] = src[1]
        dest[2] = src[2]
        dest[3] = src[3]
    }

    ; A host name to its address, by a DNS query to w6_dns: three tries of
    ; two seconds.
    sub resolve(uword host, uword ip4) -> bool {
        w6_xid += jiffies() | 1
        w6_pkt[0] = msb(w6_xid)
        w6_pkt[1] = lsb(w6_xid)
        w6_pkt[2] = 1               ; recursion wanted
        w6_pkt[3] = 0
        w6_pkt[4] = 0
        w6_pkt[5] = 1               ; one question
        ubyte i
        for i in 6 to 11
            w6_pkt[i] = 0
        ; the name as labels: a length, then the letters
        ubyte at = 12
        repeat {
            ubyte start = at
            at++
            while @(host) != 0 and @(host) != iso:'.' {
                if at >= 250
                    return false
                w6_pkt[at] = @(host)
                at++
                host++
            }
            if at == start + 1
                return false
            w6_pkt[start] = at - start - 1
            if @(host) == 0
                break
            host++
        }
        w6_pkt[at] = 0
        w6_pkt[at + 1] = 0
        w6_pkt[at + 2] = 1          ; an address (A)
        w6_pkt[at + 3] = 0
        w6_pkt[at + 4] = 1          ; of the Internet
        uword qlen = at + 5
        if not open(SVC, MR_UDP4, next_port())
            return false
        bool found = false
        ubyte id0 = w6_pkt[0]
        ubyte id1 = w6_pkt[1]
        ubyte[255] query
        sys.memcopy(w6_pkt, &query, lsb(qlen))
        repeat 3 {
            sys.memcopy(&query, w6_pkt, lsb(qlen))
            if not svc_send(&w6_dns, 53, qlen)
                continue
            uword t0 = jiffies()
            while jiffies() - t0 < 120 {
                uword n = svc_recv(53, 30)
                if n >= 12 and w6_pkt[0] == id0 and w6_pkt[1] == id1 {
                    found = answer(n, ip4)
                    break
                }
            }
            if found
                break
        }
        command(SVC, CR_CLOSE)
        return found
    }

    ; the DNS answer of n bytes in w6_pkt: its first address into ip4
    sub answer(uword n, uword ip4) -> bool {
        if w6_pkt[3] & 15 != 0       ; the server's error code
            return false
        ubyte answers = w6_pkt[7]
        ; over the question: its name, type and class
        uword at = skip_name(12) + 4
        while answers != 0 and at + 10 < n {
            at = skip_name(at)
            ubyte kind = w6_pkt[at + 1]
            ubyte size = w6_pkt[at + 9]
            at += 10
            if kind == 1 and w6_pkt[at - 10] == 0 and size == 4 and at + 4 <= n {
                copy4(w6_pkt + at, ip4)
                return true
            }
            at += size
            answers--
        }
        return false
    }

    ; the index after a name in w6_pkt: labels up to a 0, or a pointer
    sub skip_name(uword at) -> uword {
        repeat {
            ubyte n = w6_pkt[at]
            if n == 0
                return at + 1
            if n >= $c0
                return at + 2
            if at + n >= 590
                return 590
            at += n + 1
        }
    }
}
