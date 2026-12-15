;
; Socket library: driver for the MEGA65's own Ethernet controller (the
; 45E100), with mega-ip as the TCP/IP stack: Scott Hutter's 64tass stack
; for BASIC 65 (public domain), loaded as a binary from the SD card.
;
; mega-ip specifics:
;   - ETHML.BIN, mega-ip built for bank 1 without what only BASIC uses
;     (make build/ETHML.BIN; the stock ETH.BIN for BASIC runs from bank 4
;     and is refused), is loaded from the SD card's current directory to
;     $12000 by init(), unless it is not there and mega-ip is in memory
;     already (etherload -b 12000 ETHML.BIN).
;     Its code and buffers take $12000-$195ff, in BASIC's variable space
;     (a compiled program has none): keep other data out of it.  Banks 4
;     and 5 stay the program's (mega65_fb, mega65_tiles)
;   - it runs with CPU $2000-$7fff mapped to $12000, where the program
;     itself is: a stub in $1e00-$1eff (free memory of the KERNAL's) maps
;     it in, calls it and maps the program back (the MAP that p8p8's start
;     set: nothing in the lower half, the KERNAL at $e000)
;   - one TCP connection, so MAX_CONNECTIONS is 1.  No UDP.  After the
;     peer's FIN send() goes on (half-close: mega-ip's CLOSE_WAIT).  listen()
;     (MEGAIP_LISTEN) arms mega-ip's listener whenever that connection is
;     free; accept() gives the one it takes a socket of its own, and the
;     listener is armed again once that connection, or one connect() made
;     meanwhile, is closed
;   - DHCP in init(), or a static address (socket_features.MEGAIP_*);
;     host names by DNS (MEGAIP_DNS, MEGAIP_DNS_SERVER)
;   - mega-ip counts its ARP timeout in polls, not in time: connect()
;     polls once a frame while it waits for ARP
;   - mega-ip overwrites zero page $fb-$fe (its receive-ring pointer)
;     without saving it: p8p8's P8ZP_SCRATCH_W1/W2.  Scratch may be
;     clobbered by a call, so the stub does not save them; the first
;     place to look if something is corrupted around a socket call
;     (docs/mega65.md)
;   - nothing runs in the background: recv(), send() and the waits call
;     the stack's poll, which handles what arrived and sends what is
;     queued.  Its timers count raster lines
;   - received data waits in mega-ip's 4 KB ring ($18000); send() queues
;     into its 2 KB send ring (a byte at a time, refused when it is full)
;

%import socket_base
%import socket_features
%import mega65_files

socket {
    %option ignore_unused

    str driver_name = "megaip"

    const ubyte MAX_CONNECTIONS = 1
    ; what one send() queues at most (the send ring holds 2 KB)
    const uword MAX_SEND = 1024
    const uword MAX_RECV = 1024

    ; where ETHML.BIN goes: CPU $2000 is mapped to it.  It must be $2000 in
    ; the bank of EXEC_BANK: mega-ip's DMA lists name its own buffers as
    ; that bank and their CPU address (loaded at $13000 its DMA went to
    ; $12xxx and nothing worked)
    const long MIP_LOAD = $12000
    ; the bank the build was made for (its DMA lists name it): EXEC_BANK
    const ubyte MIP_BANK = 1
    str mip_file = "ethml.bin"

    ; the entry points, at their CPU addresses while mega-ip is mapped in
    const uword MIP_INIT = $2000
    const uword MIP_SET_GATEWAY = $2003
    const uword MIP_SET_LOCAL_IP = $2006
    const uword MIP_SET_LOCAL_PORT = $2009
    const uword MIP_SET_NETMASK = $2012
    const uword MIP_DNS_RESULT = $2033
    const uword MIP_DNS_STATE = $2036
    const uword MIP_LISTEN_START = $2039
    const uword MIP_LISTEN_STOP = $203c
    const uword MIP_ACCEPT_POLL = $203f
    const uword MIP_SET_DNS = $204b
    const uword MIP_SET_REMOTE_IP = $200c
    const uword MIP_SET_REMOTE_PORT = $200f
    const uword MIP_SET_XLATE = $2015
    const uword MIP_DISCONNECT = $2021
    const uword MIP_STATUS_POLL = $2024
    const uword MIP_CONNECT_START = $2027
    const uword MIP_CONNECT_POLL = $202a
    const uword MIP_CONNECT_CANCEL = $202d
    const uword MIP_DHCP_START = $2042
    const uword MIP_DHCP_POLL = $2045
    const uword MIP_GET_LOCAL_IP = $204e
    const uword MIP_FORCE_CLOSE = $205d
    const uword MIP_ABI_INFO = $2060
    const uword MIP_TX_IDLE = $2066
    const uword MIP_SEND_BYTE = $7600
    const uword MIP_EXEC_BANK = $7609
    const uword MIP_DNS_START = $760f
    const uword MIP_RECV_BLOCK = $7621

    ; connect poll bits
    const ubyte CONN_CONNECTED = %00000001
    const ubyte CONN_FAILED = %00000010
    const ubyte CONN_ARP_WAIT = %00001000
    ; status poll events
    const ubyte EV_RST = %00000001
    const ubyte EV_PEER_FIN = %00000010
    const ubyte EV_LOCAL_CLOSE = %00000100
    const ubyte EV_TIMEWAIT_DONE = %00001000
    const ubyte EV_CONNECT_FAIL = %00010000
    const ubyte EV_TX_TIMEOUT = %00100000
    ; DHCP states
    const ubyte DHCP_BOUND = $04
    const ubyte DHCP_FAILED = $7f

    ; how long the waits wait, in jiffies
    const uword WAIT_DHCP = 15 * 60
    const uword WAIT_CONNECT = 10 * 60
    const uword WAIT_CLOSE = 2 * 60
    const uword WAIT_DNS = 10 * 60

    ; DNS states
    const ubyte DNS_DONE = $02
    const ubyte DNS_FAIL = $03
    ; the longest name mega-ip takes
    const ubyte DNS_NAME_MAX = 127

    ; a static address (0: DHCP), from socket_features
    long mip_address = socket_features.MEGAIP_ADDRESS
    long mip_gateway = socket_features.MEGAIP_GATEWAY
    long mip_netmask = socket_features.MEGAIP_NETMASK
    long mip_dns = socket_features.MEGAIP_DNS_SERVER
    ; the name being looked up, in ascii
    ubyte[DNS_NAME_MAX + 1] mip_name

    ; the local port of the last connect (mega-ip's own count goes on
    ; past 65535 to 0)
    uword mip_port

    ubyte mip_fd = $ff                          ; the socket that has the connection
    ubyte mip_lfd = $ff                         ; the listening socket
    bool mip_closed                             ; the peer closed (FIN, or the stack says closed)
    bool mip_reset                              ; RST, or sends that were never acknowledged
    bool mip_down                               ; no connection left at all (not only the peer's FIN)
    ubyte mip_ret_x                             ; X, Y and Z of the last call
    ubyte mip_ret_y
    ubyte mip_ret_z

    str info_buffer = "?" * 40
    str status_buffer = "?" * 40
    str stats_buffer = "?" * 64

    ; diagnostics (driver_stats())
    uword mip_polls
    uword mip_events
    uword mip_full                              ; sends the full send ring refused

    ; ------------------------------------------------------------------
    ; API
    ; ------------------------------------------------------------------

    sub init() -> bool {
        mip_fd = $ff
        mip_lfd = $ff
        copy_stub()
        ; from the SD card, or already in memory (etherload -b 12000 ETHML.BIN)
        info_buffer[0] = 0
        if not mega65_files.load(mip_file, MIP_LOAD) and not mip_loaded() {
            errno = ENODEV
            return false
        }
        ; a build for another place (the stock ETH.BIN, for bank 4, says 0
        ; here) would have its DMA write there.  $80: the ML-only build.
        if mipcall(MIP_EXEC_BANK, 0, 0, 0, 0) != MIP_BANK | $80 {
            void strings.copy(iso:"ethml.bin is not mega-ip ml for bank 1", info_buffer)
            errno = ENODEV
            return false
        }
        ; The hypervisor sets the MAC address from the SD card's config
        ; sector; one that holds none (Xemu's, as a rule) leaves it 0, and
        ; mega-ip sends with it.  Then a locally administered one: 02 "M65"
        ; and two random bytes.
        ubyte i
        ubyte any = 0
        for i in 0 to 5
            any |= @($d6e9 + i)
        if any == 0 {
            @($d6e9) = $02
            @($d6ea) = iso:'M'
            @($d6eb) = iso:'6'
            @($d6ec) = iso:'5'
            @($d6ed) = random()
            @($d6ee) = random()
        }
        void mipcall(MIP_INIT, 0, 0, 0, 0)
        void mipcall(MIP_SET_XLATE, 0, 0, 0, 0)    ; bytes as they are
        ; mega-ip's local ports count up from 49153 on every load: a program
        ; run again would use the ones of its last run, which the server may
        ; still keep (TIME_WAIT), and a connect would fail.  A random start
        ; in 49152-65535; connect() takes the next one each time.
        mip_port = mkword($c0 | (random() & $3f), random())
        info_buffer[0] = 0
        void strings.copy(iso:"mega-ip abi ", info_buffer)
        ubyte major = mipcall(MIP_ABI_INFO, 0, 0, 0, 0)
        void strings.append(info_buffer, conv.str_ub(major))
        void strings.append(info_buffer, iso:".")
        void strings.append(info_buffer, conv.str_ub(mip_ret_x))
        if mip_address != 0 {
            set_ip(MIP_SET_LOCAL_IP, mip_address)
            set_ip(MIP_SET_GATEWAY, mip_gateway)
            set_ip(MIP_SET_NETMASK, mip_netmask)
            if mip_dns != 0
                set_ip(MIP_SET_DNS, mip_dns)
        } else {
            ; an address by DHCP
            void mipcall(MIP_DHCP_START, 0, 0, 0, 0)
            uword t0 = jiffies()
            repeat {
                ubyte state = mipcall(MIP_DHCP_POLL, 0, 0, 0, 0)
                if state == DHCP_BOUND
                    break
                if state == DHCP_FAILED or jiffies() - t0 >= WAIT_DHCP {
                    errno = ENETDOWN
                    return false
                }
            }
        }
        errno = EOK
        return true
    }

    ; one of the address setters, with an address as a long (first byte the msb)
    sub set_ip(uword entry, long ip) {
        void mipcall(entry, msb(msw(ip)), lsb(msw(ip)), msb(lsw(ip)), lsb(lsw(ip)))
    }

    ; a byte of the hardware random number generator ($d7ef), once it has
    ; one ready ($d7fe bit 7 clear; it may not be at once on the machine)
    sub random() -> ubyte {
        ubyte tries = 255
        while @($d7fe) & $80 != 0 and tries != 0
            tries--
        return @($d7ef) ^ @($d7fa)
    }

    ; mega-ip's jump tables are there: jmp at the first and last BASIC
    ; entries and at the first ML one
    sub mip_loaded() -> bool {
        return @(MIP_LOAD) == $4c and @(MIP_LOAD + MIP_TX_IDLE - MIP_INIT) == $4c and @(MIP_LOAD + MIP_SEND_BYTE - MIP_INIT) == $4c
    }

    sub driver_info() -> uword {
        return info_buffer
    }

    sub driver_status() -> uword {
        ubyte st = mipcall(MIP_STATUS_POLL, 0, 0, 0, 0)
        status_buffer[0] = 0
        void strings.copy(iso:"poll ", status_buffer)
        void strings.append(status_buffer, conv.str_ub(st))
        return status_buffer
    }

    sub driver_stats() -> uword {
        stats_buffer[0] = 0
        stat(iso:"polls ", mip_polls)
        stat(iso:" events ", mip_events)
        stat(iso:" full ", mip_full)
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
        ip4[0] = mipcall(MIP_GET_LOCAL_IP, 0, 0, 0, 0)
        ip4[1] = mip_ret_x
        ip4[2] = mip_ret_y
        ip4[3] = mip_ret_z
        errno = EOK
        return true
    }

    ; a dotted address (ascii) into ip4
    sub parse_ip(uword p, uword ip4) -> bool {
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
            ip4[i] = lsb(v)
            p++
        }
        return @(p - 1) == 0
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
        if mip_fd != $ff {
            errno = EMFILE
            return false
        }
        if socket_features.MEGAIP_LISTEN and mip_lfd != $ff
            void mipcall(MIP_LISTEN_STOP, 0, 0, 0, 0)
        if connect_to(fd, host, port)
            return true
        arm_listen()
        return false
    }

    sub connect_to(ubyte fd, uword host, uword port) -> bool {
        ubyte[4] ip
        if not parse_ip(host, &ip) {
            if socket_features.MEGAIP_DNS {
                if not resolve(host, &ip)
                    return false
            } else {
                errno = EHOSTUNREACH
                return false
            }
        }
        void mipcall(MIP_SET_REMOTE_IP, ip[0], ip[1], ip[2], ip[3])
        void mipcall(MIP_SET_REMOTE_PORT, msb(port), lsb(port), 0, 0)
        mip_closed = false
        mip_reset = false
        mip_down = false
        ; the next local port, 49152-65535; mega-ip's connect start adds 1
        mip_port++
        if mip_port < $c000
            mip_port = $c000
        void mipcall(MIP_SET_LOCAL_PORT, msb(mip_port - 1), lsb(mip_port - 1), 0, 0)
        ubyte st = mipcall(MIP_CONNECT_START, 0, 0, 0, 0)
        uword t0 = jiffies()
        while st & (CONN_CONNECTED | CONN_FAILED) == 0 {
            if jiffies() - t0 >= WAIT_CONNECT {
                void mipcall(MIP_CONNECT_CANCEL, 0, 0, 0, 0)
                void mipcall(MIP_FORCE_CLOSE, 0, 0, 0, 0)
                errno = ETIMEDOUT
                return false
            }
            ; mega-ip counts its ARP timeout in polls (15 polls, 8 tries),
            ; not in time: one poll a frame while it waits for the reply,
            ; or it gives up long before the reply can come
            if st & CONN_ARP_WAIT != 0
                mega65.wait_frame()
            st = mipcall(MIP_CONNECT_POLL, 0, 0, 0, 0)
        }
        if st & CONN_CONNECTED != 0 {
            mip_fd = fd
            sock_handle[fd] = 0
            sock_state[fd] = STATE_CONNECTED
            errno = EOK
            return true
        }
        void mipcall(MIP_FORCE_CLOSE, 0, 0, 0, 0)
        errno = ECONNREFUSED
        return false
    }

    ; A host name (petscii) to its address by DNS (MEGAIP_DNS), into ip4.
    ; Waits up to WAIT_DNS; EHOSTUNREACH when the name is not found.
    sub resolve(uword host, uword ip4) -> bool {
        uword n = strings.length(host)
        ; a static address with no DNS server and no gateway: mega-ip's own
        ; server (8.8.8.8) is out of reach
        if n == 0 or n > DNS_NAME_MAX or
                (mip_address != 0 and mip_dns == 0 and mip_gateway == 0) {
            errno = EHOSTUNREACH
            return false
        }
        to_ascii(host, mip_name)
        ; mega-ip copies the name from bank 0 by DMA
        if mipcall(MIP_DNS_START, lsb(&mip_name), msb(&mip_name), 0, lsb(n)) == 0 {
            errno = EHOSTUNREACH
            return false
        }
        uword t0 = jiffies()
        repeat {
            ; one poll a frame: the query waits for ARP first, which mega-ip
            ; counts in polls (see connect())
            mega65.wait_frame()
            void mipcall(MIP_STATUS_POLL, 0, 0, 0, 0)
            when mipcall(MIP_DNS_STATE, 0, 0, 0, 0) {
                DNS_DONE -> {
                    ip4[0] = mipcall(MIP_DNS_RESULT, 0, 0, 0, 0)
                    ip4[1] = mip_ret_x
                    ip4[2] = mip_ret_y
                    ip4[3] = mip_ret_z
                    return true
                }
                DNS_FAIL -> {
                    errno = EHOSTUNREACH
                    return false
                }
            }
            if jiffies() - t0 >= WAIT_DNS {
                errno = ETIMEDOUT
                return false
            }
        }
    }

    ; run the stack once: what arrived, timers, what is queued
    sub poll() {
        mip_polls++
        note_status(mipcall(MIP_STATUS_POLL, 0, 0, 0, 0))
    }

    ; what mega-ip's status poll returned: the connection closed or reset
    sub note_status(ubyte st) {
        if st == 0
            return
        mip_events++
        if st == 1 or st & (EV_PEER_FIN | EV_LOCAL_CLOSE | EV_TIMEWAIT_DONE) != 0
            mip_closed = true
        ; the peer's FIN alone leaves the connection open for sending
        ; (CLOSE_WAIT): half-close
        if st == 1 or st & (EV_LOCAL_CLOSE | EV_TIMEWAIT_DONE) != 0
            mip_down = true
        if st & (EV_RST | EV_TX_TIMEOUT | EV_CONNECT_FAIL) != 0 {
            mip_closed = true
            mip_reset = true
            mip_down = true
        }
    }

    ; queue up to MAX_SEND bytes, returns the number queued or SOCKET_ERROR
    sub send(ubyte fd, uword buf, uword size) -> uword {
        if not valid_fd(fd)
            return SOCKET_ERROR
        ; after the peer's FIN (STATE_EOF) sending goes on: half-close
        if (sock_state[fd] != STATE_CONNECTED and sock_state[fd] != STATE_EOF) or fd != mip_fd {
            errno = ENOTCONN
            return SOCKET_ERROR
        }
        poll()
        if mip_reset {
            errno = ECONNRESET
            return SOCKET_ERROR
        }
        if mip_down {
            errno = ENOTCONN
            return SOCKET_ERROR
        }
        if size > MAX_SEND
            size = MAX_SEND
        uword done = send_buf(buf, size)
        if done < size
            mip_full++
        poll()
        errno = EOK
        return done
    }

    ; Never waits.  Returns the number of bytes received, 0 when the peer
    ; closed, or SOCKET_ERROR with errno EWOULDBLOCK when there is no data yet.
    sub recv(ubyte fd, uword buf, uword size) -> uword {
        if not valid_fd(fd)
            return SOCKET_ERROR
        if sock_state[fd] == STATE_EOF {
            errno = EOK
            return 0
        }
        if sock_state[fd] != STATE_CONNECTED or fd != mip_fd {
            errno = ENOTCONN
            return SOCKET_ERROR
        }
        if size == 0 {
            errno = EINVAL
            return SOCKET_ERROR
        }
        poll()
        uword done = 0
        while done < size {
            ubyte chunk = 255
            if size - done < 255
                chunk = lsb(size - done)
            ubyte n = mipcall(MIP_RECV_BLOCK, lsb(buf + done), msb(buf + done), 0, chunk)
            done += n
            if n < chunk
                break
        }
        if done != 0 {
            errno = EOK
            return done
        }
        if mip_reset {
            errno = ECONNRESET
            return SOCKET_ERROR
        }
        if mip_closed {
            sock_state[fd] = STATE_EOF
            errno = EOK
            return 0
        }
        errno = EWOULDBLOCK
        return SOCKET_ERROR
    }

    ; Close the socket: what is queued goes out, then the FIN.  The fd is
    ; always freed.
    sub close(ubyte fd) -> bool {
        if not valid_fd(fd)
            return false
        if fd == mip_fd {
            mip_fd = $ff
            if not mip_reset {
                void mipcall(MIP_DISCONNECT, 0, 0, 0, 0)
                uword t0 = jiffies()
                repeat {
                    ubyte st = mipcall(MIP_STATUS_POLL, 0, 0, 0, 0)
                    if st == 1 or st & (EV_LOCAL_CLOSE | EV_TIMEWAIT_DONE | EV_RST | EV_TX_TIMEOUT) != 0
                        break
                    if jiffies() - t0 >= WAIT_CLOSE
                        break
                }
            }
            void mipcall(MIP_FORCE_CLOSE, 0, 0, 0, 0)
            mip_closed = false
            mip_reset = false
            mip_down = false
            arm_listen()
        }
        if socket_features.MEGAIP_LISTEN and fd == mip_lfd {
            mip_lfd = $ff
            if mip_fd == $ff
                void mipcall(MIP_LISTEN_STOP, 0, 0, 0, 0)
        }
        free_fd(fd)
        errno = EOK
        return true
    }

    ; Listen on a TCP port (MEGAIP_LISTEN): one listening socket, and
    ; while mega-ip's one connection is in use (by connect() or a socket
    ; from accept()) nothing is taken in
    sub listen(ubyte fd, uword port) -> bool {
        if not valid_fd(fd)
            return false
        if not socket_features.MEGAIP_LISTEN {
            errno = EOPNOTSUPP
            return false
        }
        if sock_state[fd] != STATE_CREATED or sock_type[fd] != SOCK_STREAM or port == 0 {
            errno = EINVAL
            return false
        }
        if mip_lfd != $ff {
            errno = EADDRINUSE
            return false
        }
        mip_lfd = fd
        sock_port[fd] = port
        sock_state[fd] = STATE_LISTENING
        arm_listen()
        errno = EOK
        return true
    }

    ; the listener on, when there is a listening socket and the
    ; connection is free
    sub arm_listen() {
        if not socket_features.MEGAIP_LISTEN or mip_lfd == $ff or mip_fd != $ff
            return
        mip_closed = false
        mip_reset = false
        mip_down = false
        void mipcall(MIP_LISTEN_START, msb(sock_port[mip_lfd]), lsb(sock_port[mip_lfd]), 0, 0)
    }

    ; Never waits: runs the stack once, then a new socket for a connection
    ; mega-ip took in, or EWOULDBLOCK
    sub accept(ubyte fd) -> ubyte {
        if not valid_fd(fd)
            return INVALID_SOCKET
        if not socket_features.MEGAIP_LISTEN {
            errno = EOPNOTSUPP
            return INVALID_SOCKET
        }
        if sock_state[fd] != STATE_LISTENING {
            errno = EINVAL
            return INVALID_SOCKET
        }
        errno = EWOULDBLOCK
        if mip_fd != $ff
            return INVALID_SOCKET
        ubyte st = mipcall(MIP_STATUS_POLL, 0, 0, 0, 0)
        ubyte acc = mipcall(MIP_ACCEPT_POLL, 0, 0, 0, 0)
        if acc & 2 != 0 {
            ; the listener could not start (a connection was in the way)
            void mipcall(MIP_FORCE_CLOSE, 0, 0, 0, 0)
            arm_listen()
            return INVALID_SOCKET
        }
        if acc & 1 == 0
            return INVALID_SOCKET
        ubyte newfd = create(SOCK_STREAM)
        if newfd == INVALID_SOCKET {
            ; no socket for it: turn it away (a reset) and listen again
            void mipcall(MIP_FORCE_CLOSE, 0, 0, 0, 0)
            arm_listen()
            return INVALID_SOCKET
        }
        ; what came with the handshake (data and a FIN, or a reset)
        mip_closed = false
        mip_reset = false
        mip_down = false
        if st != 1
            note_status(st)
        mip_fd = newfd
        sock_handle[newfd] = 0
        sock_port[newfd] = sock_port[fd]
        sock_state[newfd] = STATE_CONNECTED
        errno = EOK
        return newfd
    }

    ; ------------------------------------------------------------------
    ; calls into mega-ip
    ; ------------------------------------------------------------------

    ; call an entry point with A, X, Y and Z; returns A (X, Y and Z in
    ; mip_ret_x, _y and _z)
    sub mipcall(uword entry, ubyte a, ubyte x, ubyte y, ubyte z) -> ubyte {
        cx16.r1 = entry
        cx16.r0L = z
        return call_stub(a, x, y)
    }

    ; (the entry point in R1, Z in R0L)
    asmsub call_stub(ubyte a @A, ubyte x @X, ubyte y @Y) -> ubyte @A {
        %asm {{
            .cpu "45gs02"
            pha
            lda  cx16.r1L
            sta  mip_target
            lda  cx16.r1H
            sta  mip_target+1
            lda  cx16.r0L
            taz
            pla
            jsr  mip_call
            stx  p8b_socket.p8v_mip_ret_x
            sty  p8b_socket.p8v_mip_ret_y
            ldx  mip_z
            stx  p8b_socket.p8v_mip_ret_z
            .cpu "default"
            rts
        }}
    }

    ; queue size bytes of buf, a byte at a time; returns how many the send
    ; ring took
    asmsub send_buf(uword buf @R0, uword size @R1) clobbers(X) -> uword @AY {
        %asm {{
            lda  cx16.r0L
            sta  mip_buf
            lda  cx16.r0H
            sta  mip_buf+1
            lda  cx16.r1L
            sta  mip_len
            lda  cx16.r1H
            sta  mip_len+1
            jsr  mip_send
            lda  mip_done
            ldy  mip_done+1
            rts
        }}
    }

    ; the stub to $1e00
    asmsub copy_stub() clobbers(A, X) {
        %asm {{
            ldx  #0
-           lda  mip_stub_start,x
            sta  $1e00,x
            inx
            cpx  #mip_stub_end - mip_stub_start
            bne  -
            rts
        }}
    }

    ; The stub, copied to $1e00 by init(): outside $2000-$7fff, which
    ; mega-ip's code takes while it runs.
    %asm {{
        .cpu "45gs02"
mip_stub_start
        .logical $1e00
mip_call
        sta  mip_a
        stx  mip_x
        sty  mip_y
        stz  mip_z
        php
        pla
        sta  mip_p
        jsr  mip_map_in
        lda  mip_a
        ldx  mip_x
        ldy  mip_y
        ldz  mip_z
        jsr  _go
        php
        sta  mip_a
        stx  mip_x
        sty  mip_y
        stz  mip_z
        jsr  mip_map_out
        pla                     ; mega-ip's flags, with the caller's I flag
        and  #$fb
        sta  mip_flags
        lda  mip_p
        and  #$04
        ora  mip_flags
        pha
        lda  mip_a
        ldx  mip_x
        ldy  mip_y
        plp
        rts
_go     jmp  (mip_target)

mip_send
        php
        jsr  mip_map_in
        ldx  #3
-       lda  $45,x
        sta  mip_save,x
        dex
        bpl  -
        lda  mip_buf
        sta  $45
        lda  mip_buf+1
        sta  $46
        lda  #0
        sta  $47
        sta  $48
        sta  mip_done
        sta  mip_done+1
_next   lda  mip_done
        cmp  mip_len
        lda  mip_done+1
        sbc  mip_len+1
        bcs  _end
        ldz  #0
        lda  [$45],z
        jsr  $7600
        bcs  _end
        inw  $45
        inc  mip_done
        bne  _next
        inc  mip_done+1
        bra  _next
_end    ldx  #3
-       lda  mip_save,x
        sta  $45,x
        dex
        bpl  -
        jsr  mip_map_out
        plp
        rts

; CPU $2000-$7fff to $12000 (offset $10000, blocks 1-3); the KERNAL stays at $e000.
; Interrupts stay off until the program is mapped back: the KERNAL's
; interrupt handler would run (and could MAP) with mega-ip in place of
; the program.  The callers restore the I flag.
mip_map_in
        sei
        lda  #<((p8b_socket.p8c_MIP_LOAD - $2000) >> 8)
        ldx  #$e0 | ((p8b_socket.p8c_MIP_LOAD - $2000) >> 16)
        ldy  #$00
        ldz  #$83
        map
        eom
        rts

; back to the program's map; the base page 0, Z 0
mip_map_out
        lda  #$00
        tab
        tax
        tay
        ldz  #$83
        map
        eom
        ldz  #$00
        rts

mip_target  .word 0
mip_buf     .word 0
mip_len     .word 0
mip_done    .word 0
mip_a       .byte 0
mip_x       .byte 0
mip_y       .byte 0
mip_z       .byte 0
mip_flags   .byte 0
mip_p       .byte 0
mip_save    .fill 4
        .here
mip_stub_end
        .cerror mip_stub_end - mip_stub_start > 256, "the stub is over 256 bytes"
        .cerror (p8b_socket.p8c_MIP_LOAD & $ffff) != $2000 || (p8b_socket.p8c_MIP_LOAD >> 16) != p8b_socket.p8c_MIP_BANK, "MIP_LOAD must be $2000 in bank MIP_BANK (mega-ip's DMA)"
        .cpu "default"
    }}
}
