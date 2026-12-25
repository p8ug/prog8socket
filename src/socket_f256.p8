;
; Socket library: driver for the Foenix F256K and F256 Jr. under the
; TinyCore MicroKernel (the F256K2's WizFi360 is not the kernel's: that is
; socket_wizfi.p8).  p8c (p8p8) only: it needs p8p8's f256 library
; (f256.poll and its on_net hook).
;
; NOT RUN ON A MACHINE YET (2026-12): written from the kernel's sources.
;
; The kernel has a small TCP and UDP stack of its own, over SLIP to a
; Wi-Fi module (an ESP8266 that routes) or a serial line; the machine's
; DIP switches turn it on.  A socket is a block of the program's memory
; that the kernel's calls work on:
;   - every TCP and UDP packet that arrives is an event.  f256.poll()
;     hands it to this driver (f256.on_net) while it is the current
;     event; the driver asks the kernel which socket it is for
;     (Net.Match) and takes its data (Recv, which also acknowledges it)
;     into a ring of the connection's.  So data is taken in whenever the
;     program calls the library, or anything else that polls (txt.waitkey,
;     diskio).  A program that does neither for long loses nothing: what
;     is not acknowledged is sent again by the other side
;   - a packet has at most 256 bytes: TCP segments carry up to 208 bytes,
;     a UDP datagram up to 228 (a larger one that is sent to us never
;     arrives)
;   - the kernel sends nothing again by itself.  A socket holds up to 128
;     bytes that are not acknowledged yet; the driver sends them again
;     every second until they are (poll()), and send() takes what there
;     is room for (often 0: send_all() waits)
;   - the kernel's address is fixed (the Wi-Fi module does DHCP for
;     itself and translates), and it has no resolver: this driver looks
;     names up itself, by UDP (socket_features.F256_DNS, F256_DNS_SERVER)
;   - listen() and accept(): EOPNOTSUPP (the kernel's Accept is not
;     written yet)
;   - when the peer closes, the kernel closes our side too: no half-close
;   - nothing tells whether there is a network: init() always succeeds,
;     and a connect() without one times out
;

%import socket_base
%import socket_features

socket {
    %option ignore_unused

    str driver_name = "f256"

    const ubyte MAX_CONNECTIONS = socket_features.F256_SOCKETS
    ; what a socket's send queue holds
    const uword MAX_SEND = 128
    const uword RING = 512
    const uword MAX_RECV = RING - 1
    const ubyte MAX_DATAGRAM = 228

    ; the kernel's socket block: an IP header, a TCP or UDP header, and for
    ; TCP the send queue and the connection's state
    const uword SOCK_SIZE = 256
    const ubyte AT_SRC_IP = 12
    const ubyte AT_PENDING = 168            ; bytes in the send queue
    const ubyte AT_STATE = 188
    const ubyte TCP_CLOSED = 0
    const ubyte TCP_SYN_SENT = 4
    const ubyte TCP_ESTABLISHED = 8

    uword fk_socks = memory("f256_socks", MAX_CONNECTIONS * SOCK_SIZE, 0)
    uword fk_rings = memory("f256_rings", MAX_CONNECTIONS * RING, 0)
    ubyte[256] fk_packet                    ; one packet's data, on its way into a ring

    ubyte[MAX_CONNECTIONS] fk_kind          ; 0 free, SOCK_STREAM, SOCK_DGRAM
    uword[MAX_CONNECTIONS] fk_head          ; ring: where the next byte goes
    uword[MAX_CONNECTIONS] fk_tail          ;       where the next one comes from
    uword[MAX_CONNECTIONS] fk_sent          ; when the send queue last went out (jiffies)
    uword[MAX_CONNECTIONS] fk_local         ; the slot's local port

    ubyte[4] fk_dns                         ; the DNS server
    ubyte[4] fk_address
    uword fk_port = 0                       ; the next local port
    uword fk_query = 0                      ; the last DNS query's id

    ; diagnostics (driver_stats())
    uword fk_packets                        ; packets taken in
    uword fk_dropped                        ; packets left for the peer to send again (ring full)
    uword fk_unknown                        ; packets for no socket of ours
    uword fk_resent                         ; send queues sent again
    ubyte fk_last                           ; the kernel's state of the socket last looked at

    str info_buffer = "f256 microkernel tcp/udp"
    str status_buffer = "state ???"
    str stats_buffer = "?" * 64

    sub init() -> bool {
        ubyte s
        for s in 0 to MAX_CONNECTIONS - 1
            fk_kind[s] = 0
        long server = socket_features.F256_DNS_SERVER
        if server == 0
            server = $08080808
        fk_dns[0] = lsb(server >> 24)
        fk_dns[1] = lsb(server >> 16)
        fk_dns[2] = lsb(server >> 8)
        fk_dns[3] = lsb(server)
        fk_port = 49152 + (jiffies() & $0fff)
        f256.on_net = &net_event
        errno = EOK
        return true
    }

    sub driver_info() -> uword {
        return info_buffer
    }

    ; the kernel's state of the socket last used (0 closed, 4 connecting, 8 connected)
    sub driver_status() -> uword {
        status_buffer[6] = 0
        void strings.append(status_buffer, conv.str_ub(fk_last))
        return status_buffer
    }

    sub driver_stats() -> uword {
        stats_buffer[0] = 0
        stat("pk ", fk_packets)
        stat(" drop ", fk_dropped)
        stat(" unk ", fk_unknown)
        stat(" resent ", fk_resent)
        return stats_buffer
    }

    sub stat(uword name, uword value) {
        uword text = conv.str_uw(value)
        if strings.length(stats_buffer) + strings.length(name) + strings.length(text) < len(stats_buffer) {
            void strings.append(stats_buffer, name)
            void strings.append(stats_buffer, text)
        }
    }

    ; Our address, as the kernel puts it into a socket it sets up (it has no
    ; call to ask for it).
    sub local_ip(uword ip4) -> bool {
        f256.args.net.socket = &fk_packet
        f256.args.net.src_port = 0
        f256.args.net.dest_port = 0
        f256.net.udp.Init()
        ubyte i
        for i in 0 to 3
            ip4[i] = fk_packet[AT_SRC_IP + i]
        errno = EOK
        return true
    }

    ; set_option()'s: this driver has no options
    sub apply_options(ubyte fd) {
        sock_opts[fd] = 0
    }

    ; UDP: the local port connect() will use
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
        if not parse_ip(host, &fk_address) {
            if not socket_features.F256_DNS or not resolve(host, &fk_address) {
                errno = EHOSTUNREACH
                return false
            }
        }
        ubyte slot = free_slot()
        if slot == $ff {
            errno = EMFILE
            return false
        }
        if sock_type[fd] == SOCK_DGRAM {
            if sock_port[fd] == 0
                sock_port[fd] = next_port()
            open_udp(slot, &fk_address, sock_port[fd], port)
            sock_handle[fd] = slot
            sock_state[fd] = STATE_CONNECTED
            errno = EOK
            return true
        }
        ; TCP: the kernel sends the SYN once; send it again every two
        ; seconds until the answer comes
        uword t0 = jiffies()
        repeat {
            open_tcp(slot, &fk_address, port)
            uword tried = jiffies()
            repeat {
                poll()
                fk_last = kernel_state(slot)
                if fk_last == TCP_ESTABLISHED {
                    sock_handle[fd] = slot
                    sock_state[fd] = STATE_CONNECTED
                    fk_sent[slot] = jiffies()
                    errno = EOK
                    return true
                }
                if fk_last == TCP_CLOSED {
                    ; a reset: nothing listens there
                    fk_kind[slot] = 0
                    errno = ECONNREFUSED
                    return false
                }
                if jiffies() - t0 >= timeout {
                    fk_kind[slot] = 0
                    errno = ETIMEDOUT
                    return false
                }
                if jiffies() - tried >= 120
                    break
            }
        }
    }

    ; send up to MAX_SEND bytes (a datagram: up to MAX_DATAGRAM): the number
    ; taken (0: none now), or SOCKET_ERROR
    sub send(ubyte fd, uword buf, uword size) -> uword {
        if not valid_fd(fd)
            return SOCKET_ERROR
        if sock_state[fd] != STATE_CONNECTED {
            ; also after the peer closed: no half-close
            errno = ENOTCONN
            return SOCKET_ERROR
        }
        poll()
        ubyte slot = sock_handle[fd]
        if sock_type[fd] == SOCK_DGRAM {
            if size > MAX_DATAGRAM {
                errno = EMSGSIZE
                return SOCKET_ERROR
            }
            f256.args.net.socket = sock_of(slot)
            f256.args.net.buf = buf
            f256.args.net.buflen = lsb(size)
            if f256.net.udp.Send() {
                ; the kernel has no packet buffer free now
                errno = EOK
                return 0
            }
            errno = EOK
            return size
        }
        fk_last = kernel_state(slot)
        if fk_last != TCP_ESTABLISHED {
            errno = ECONNRESET
            return SOCKET_ERROR
        }
        if size > MAX_SEND
            size = MAX_SEND
        if size == 0 {
            errno = EOK
            return 0
        }
        f256.args.net.socket = sock_of(slot)
        f256.args.net.buf = buf
        f256.args.net.buflen = lsb(size)
        bool failed = f256.net.tcp.Send()
        ubyte taken = f256.args.net.accepted
        errno = EOK
        if failed
            return 0
        if taken != 0
            fk_sent[slot] = jiffies()
        return taken
    }

    ; Never waits.  Returns the number of bytes received, 0 when the peer
    ; closed (or an empty datagram), or SOCKET_ERROR with errno EWOULDBLOCK
    ; when there is no data yet.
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
        poll()
        ubyte slot = sock_handle[fd]
        uword n = 0
        if fk_head[slot] != fk_tail[slot] {
            errno = EOK
            if sock_type[fd] == SOCK_DGRAM {
                ; one datagram: its length, then its bytes
                ubyte length = ring_get(slot)
                while length != 0 {
                    ubyte b = ring_get(slot)
                    if n < size {
                        buf[n] = b
                        n++
                    } else
                        errno = EMSGSIZE
                    length--
                }
                return n
            }
            if size > MAX_RECV
                size = MAX_RECV
            while n < size and fk_head[slot] != fk_tail[slot] {
                buf[n] = ring_get(slot)
                n++
            }
            return n
        }
        if sock_type[fd] == SOCK_STREAM {
            fk_last = kernel_state(slot)
            if fk_last != TCP_ESTABLISHED {
                sock_state[fd] = STATE_EOF
                errno = EOK
                return 0
            }
        }
        errno = EWOULDBLOCK
        return SOCKET_ERROR
    }

    ; Close the socket.  The fd is always freed.
    sub close(ubyte fd) -> bool {
        if not valid_fd(fd)
            return false
        ubyte slot = sock_handle[fd]
        if slot != $ff and (sock_state[fd] == STATE_CONNECTED or sock_state[fd] == STATE_EOF) {
            if sock_type[fd] == SOCK_STREAM and kernel_state(slot) == TCP_ESTABLISHED {
                ; what is still in the send queue goes first (up to the
                ; timeout), then our FIN; the peer's answer closes the
                ; kernel's socket (two seconds for it)
                uword t0 = jiffies()
                while sock_of(slot)[AT_PENDING] != 0 and kernel_state(slot) == TCP_ESTABLISHED
                        and jiffies() - t0 < timeout
                    poll()
                f256.args.net.socket = sock_of(slot)
                void f256.net.tcp.Close()
                t0 = jiffies()
                while kernel_state(slot) == TCP_ESTABLISHED and jiffies() - t0 < 120
                    poll()
            }
            fk_kind[slot] = 0
        }
        free_fd(fd)
        errno = EOK
        return true
    }

    sub listen(ubyte fd, uword port) -> bool {
        if valid_fd(fd)
            errno = EOPNOTSUPP
        return false
    }

    sub accept(ubyte fd) -> ubyte {
        if valid_fd(fd)
            errno = EOPNOTSUPP
        return INVALID_SOCKET
    }

    ; ------------------------------------------------------------------
    ; inside
    ; ------------------------------------------------------------------

    ; Take in what arrived, keep the clock counting, and send again what
    ; waits too long for its acknowledgement.
    sub poll() {
        f256.poll_all()
        uword now = jiffies()
        ubyte s
        for s in 0 to MAX_CONNECTIONS - 1 {
            if fk_kind[s] == SOCK_STREAM and now - fk_sent[s] >= 60 {
                uword sock = sock_of(s)
                if sock[AT_STATE] == TCP_ESTABLISHED and sock[AT_PENDING] != 0 {
                    ; a send of no bytes sends the queue
                    f256.args.net.socket = sock
                    f256.args.net.buf = &fk_packet
                    f256.args.net.buflen = 0
                    void f256.net.tcp.Send()
                    fk_resent++
                }
                fk_sent[s] = now
            }
        }
    }

    ; f256.poll() calls this for a TCP or UDP event, while its packet is
    ; the current event.
    sub net_event() {
        ubyte s
        bool failed
        ubyte state
        ubyte wanted = SOCK_STREAM
        if f256.event.type == f256.event.net.UDP
            wanted = SOCK_DGRAM
        for s in 0 to MAX_CONNECTIONS - 1 {
            if fk_kind[s] == wanted {
                f256.args.net.socket = sock_of(s)
                if not f256.net.Match() {
                    ; (a TCP segment has up to 208 bytes, a datagram 228 and its length)
                    if ring_free(s) < 230 {
                        ; not taken, so not acknowledged: the peer sends it again
                        fk_dropped++
                        return
                    }
                    fk_packets++
                    f256.args.net.buf = &fk_packet
                    f256.args.net.buflen = 255
                    if wanted == SOCK_STREAM {
                        failed, state = f256.net.tcp.Recv()
                        ring_put(s, f256.args.net.accepted)
                    } else {
                        if not f256.net.udp.Recv() {
                            ring_put_byte(s, f256.args.net.buflen)
                            ring_put(s, f256.args.net.buflen)
                        }
                    }
                    return
                }
            }
        }
        fk_unknown++
        if wanted == SOCK_STREAM
            void f256.net.tcp.Reject()
    }

    sub sock_of(ubyte slot) -> uword {
        return fk_socks + (slot as uword) * SOCK_SIZE
    }

    sub kernel_state(ubyte slot) -> ubyte {
        return sock_of(slot)[AT_STATE]
    }

    sub free_slot() -> ubyte {
        ubyte s
        for s in 0 to MAX_CONNECTIONS - 1 {
            if fk_kind[s] == 0
                return s
        }
        return $ff
    }

    ; the next ephemeral port (49152-65535) that no open slot holds: the
    ; counter comes back round every 16384 connections, and a port still
    ; in use (a long lived connection) would give the same four-tuple
    sub next_port() -> uword {
        repeat {
            fk_port++
            if fk_port < 49152
                fk_port = 49152
            if not port_in_use(fk_port)
                return fk_port
        }
    }

    sub port_in_use(uword port) -> bool {
        ubyte s
        for s in 0 to MAX_CONNECTIONS - 1 {
            if fk_kind[s] != 0 and fk_local[s] == port
                return true
        }
        return false
    }

    sub open_udp(ubyte slot, uword ip4, uword local, uword remote) {
        fk_head[slot] = 0
        fk_tail[slot] = 0
        f256.args.net.socket = sock_of(slot)
        f256.args.net.src_port = local
        fk_local[slot] = local
        f256.args.net.dest_port = remote
        ubyte i
        for i in 0 to 3
            f256.args.net.dest_ip[i] = ip4[i]
        f256.net.udp.Init()
        fk_kind[slot] = SOCK_DGRAM
    }

    ; a new connection: the kernel sets the socket up and sends the SYN
    sub open_tcp(ubyte slot, uword ip4, uword remote) {
        fk_head[slot] = 0
        fk_tail[slot] = 0
        f256.args.net.socket = sock_of(slot)
        fk_local[slot] = next_port()
        f256.args.net.src_port = fk_local[slot]
        f256.args.net.dest_port = remote
        ubyte i
        for i in 0 to 3
            f256.args.net.dest_ip[i] = ip4[i]
        f256.net.tcp.Open()
        fk_kind[slot] = SOCK_STREAM
    }

    ; ---- the rings ----

    sub ring_free(ubyte slot) -> uword {
        return (fk_tail[slot] - fk_head[slot] - 1) & (RING - 1)
    }

    sub ring_put_byte(ubyte slot, ubyte value) {
        uword ring = fk_rings + (slot as uword) * RING
        ring[fk_head[slot]] = value
        fk_head[slot] = (fk_head[slot] + 1) & (RING - 1)
    }

    ; count bytes of fk_packet (the caller has seen that there is room)
    sub ring_put(ubyte slot, ubyte count) {
        uword ring = fk_rings + (slot as uword) * RING
        uword head = fk_head[slot]
        ubyte i = 0
        while i != count {
            ring[head] = fk_packet[i]
            head = (head + 1) & (RING - 1)
            i++
        }
        fk_head[slot] = head
    }

    sub ring_get(ubyte slot) -> ubyte {
        uword ring = fk_rings + (slot as uword) * RING
        ubyte value = ring[fk_tail[slot]]
        fk_tail[slot] = (fk_tail[slot] + 1) & (RING - 1)
        return value
    }

    ; ---- addresses and names ----

    ; "a.b.c.d" into ip4: false when the text is anything else
    sub parse_ip(uword p, uword ip4) -> bool {
        ubyte part
        for part in 0 to 3 {
            uword value = 0
            ubyte digits = 0
            while @(p) >= '0' and @(p) <= '9' {
                value = value * 10 + (@(p) - '0')
                digits++
                p++
                if value > 255
                    return false
            }
            if digits == 0
                return false
            ip4[part] = lsb(value)
            if part != 3 {
                if @(p) != '.'
                    return false
                p++
            }
        }
        return @(p) == 0
    }

    ; A host name to its address, by a DNS query to fk_dns: three tries of
    ; two seconds.  Uses one connection while it asks.
    sub resolve(uword host, uword ip4) -> bool {
        ubyte slot = free_slot()
        if slot == $ff
            return false
        ubyte[128] query
        fk_query += jiffies() | 1
        query[0] = msb(fk_query)
        query[1] = lsb(fk_query)
        query[2] = 1                ; recursion wanted
        query[3] = 0
        query[4] = 0
        query[5] = 1                ; one question
        ubyte i
        for i in 6 to 11
            query[i] = 0
        ; the name as labels: a length, then the letters
        ubyte at = 12
        repeat {
            ubyte start = at
            at++
            while @(host) != 0 and @(host) != '.' {
                if at >= 120
                    return false
                query[at] = @(host)
                at++
                host++
            }
            query[start] = at - start - 1
            if @(host) == 0
                break
            host++
        }
        query[at] = 0
        query[at + 1] = 0
        query[at + 2] = 1           ; an address (A)
        query[at + 3] = 0
        query[at + 4] = 1           ; of the Internet
        at += 5
        bool found = false
        open_udp(slot, &fk_dns, next_port(), 53)
        repeat 3 {
            f256.args.net.socket = sock_of(slot)
            f256.args.net.buf = &query
            f256.args.net.buflen = at
            void f256.net.udp.Send()
            uword t0 = jiffies()
            while not found and jiffies() - t0 < 120 {
                f256.poll_all()
                if fk_head[slot] != fk_tail[slot]
                    found = answer(slot, ip4)
            }
            if found
                break
        }
        fk_kind[slot] = 0
        return found
    }

    ; One datagram from the slot's ring, as a DNS answer to our query: the
    ; first address in it into ip4.
    sub answer(ubyte slot, uword ip4) -> bool {
        ubyte length = ring_get(slot)
        ubyte i
        for i in 0 to length - 1
            fk_packet[i] = ring_get(slot)
        if length < 12 or fk_packet[0] != msb(fk_query) or fk_packet[1] != lsb(fk_query)
            return false
        if fk_packet[3] & 15 != 0       ; the server's error code
            return false
        ubyte answers = fk_packet[7]
        ; over the question: its name, type and class
        ubyte at = skip_name(12) + 4
        while answers != 0 and at + 10 < length {
            at = skip_name(at)
            ubyte kind = fk_packet[at + 1]
            ubyte size = fk_packet[at + 9]
            at += 10
            if kind == 1 and fk_packet[at - 10] == 0 and size == 4 and at + 4 <= length {
                for i in 0 to 3
                    ip4[i] = fk_packet[at + i]
                return true
            }
            at += size
            answers--
        }
        return false
    }

    ; the index after a name in fk_packet: labels up to a 0, or a pointer
    sub skip_name(ubyte at) -> ubyte {
        repeat {
            ubyte n = fk_packet[at]
            if n == 0
                return at + 1
            if n >= $c0
                return at + 2
            if at + n >= 250
                return 250
            at += n + 1
        }
    }
}
