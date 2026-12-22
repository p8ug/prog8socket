;
; Socket library: driver for the Ultimate Command Interface (UCI)
; network target (Commodore 64 Ultimate, Ultimate 64, Ultimate-II+).
;
; The API is described in socket_base.p8, which is merged into this block.
; Hardware access is in socket_uci_hw.p8 (block 'socket_uci_hw').
;
; UCI specifics:
;   - the firmware resolves host names itself during connect()
;   - recv() reads straight into the caller's buffer
;   - a TCP socket whose peer closed is closed by the firmware itself when
;     the read reports it (status 01); close() takes that into account
;   - bind() of a UDP socket uses OPEN_UDP_LOCAL ($0a) in connect(), which
;     only newer firmware has; elsewhere connect() fails with EOPNOTSUPP.
;     connect(fd, "0.0.0.0", port) on a bound socket takes datagrams from
;     any host that sends from that port
;   - listen()/accept() use the listener commands $12-$15, which only some
;     firmware has; elsewhere listen() fails with EOPNOTSUPP
;   - the firmware keeps a socket until it is closed or the machine is
;     reset, also after the program that opened it has ended.  Programs
;     should close their sockets (close_all()) on every way out.  With
;     socket_features.TRACK_SOCKETS (socket_features.p8, on by default) the open
;     handles are also recorded in the cassette buffer, and init() closes
;     the ones a previous program left open (count in 'leftovers')
;   - send() after the peer closed (half-close) is tried, but firmware
;     1.2.1 closes its socket when a read reports the close, so it fails
;     there with EBADF (ENOTCONN when another socket of ours has the handle
;     by now)
;

%import socket_base
%import socket_uci_hw
%import socket_features

socket {
    %option ignore_unused

    str driver_name = "uci"

    ; largest single send() / recv()
    const uword MAX_SEND = socket_uci_hw.MAX_WRITE
    const uword MAX_RECV = socket_uci_hw.MAX_READ
    ; what one recv() asks the firmware for: MAX_RECV, or one reply block
    ; (892) once the firmware has refused a larger read (Ultimate firmware
    ; 3.14e takes only 892; 1.2.1 takes 1472)
    uword max_read = MAX_RECV
    ; connections open at once: the socket table (the firmware has about 10)
    const ubyte MAX_CONNECTIONS = MAX_SOCKETS

    str info_buffer = "?" * 64

    ; detect the command interface
    sub init() -> bool {
        if not socket_uci_hw.detect() {
            errno = ENODEV
            return false
        }
        if socket_features.TRACK_SOCKETS
            track_init()
        errno = EOK
        return true
    }

    ; firmware identification (ASCII), e.g. "ULTIMATE-II NETWORK INTERFACE V1.0"
    sub driver_info() -> uword {
        uword ident = socket_uci_hw.identify()
        if ident == 0
            return "no reply from uci"
        void strings.ncopy(ident, info_buffer, len(info_buffer) - 1)
        return info_buffer
    }

    ; status text of the last firmware reply (ASCII), for diagnostics
    sub driver_status() -> uword {
        return socket_uci_hw.status
    }

    str stats_buffer = "?" * 80

    ; driver counters, for diagnostics
    sub driver_stats() -> uword {
        void strings.copy("uci cmds ", stats_buffer)
        void strings.append(stats_buffer, conv.str_uw(socket_uci_hw.count_commands))
        void strings.append(stats_buffer, " tmo ")
        void strings.append(stats_buffer, conv.str_uw(socket_uci_hw.count_timeouts))
        void strings.append(stats_buffer, " rty ")
        void strings.append(stats_buffer, conv.str_uw(socket_uci_hw.count_retries))
        void strings.append(stats_buffer, " rec ")
        void strings.append(stats_buffer, conv.str_uw(socket_uci_hw.count_recoveries))
        void strings.append(stats_buffer, " drop ")
        void strings.append(stats_buffer, conv.str_uw(socket_uci_hw.count_dropped))
        return stats_buffer
    }

    ; our IPv4 address (4 bytes) from the first interface that has one
    sub local_ip(uword ip4) -> bool {
        ubyte count = socket_uci_hw.interface_count()
        ubyte iface = 0
        while iface < count {
            if socket_uci_hw.get_ipaddr(iface) {
                if socket_uci_hw.data[0] != 0 {
                    sys.memcopy(socket_uci_hw.data, ip4, 4)
                    errno = EOK
                    return true
                }
            }
            iface++
        }
        errno = ENETDOWN
        return false
    }

    ; Ask for a local port for a UDP socket; connect() opens it there.
    ; set_option()'s: this driver has no options
    sub apply_options(ubyte fd) {
        sock_opts[fd] = 0
    }

    sub bind(ubyte fd, uword port) -> bool {
        if not valid_fd(fd)
            return false
        if sock_state[fd] != STATE_CREATED {
            errno = EISCONN
            return false
        }
        if not socket_features.UDP or sock_type[fd] != SOCK_DGRAM {
            errno = EOPNOTSUPP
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
        if not socket_features.UDP and sock_type[fd] != SOCK_STREAM {
            errno = EOPNOTSUPP
            return false
        }
        bool ok
        if sock_type[fd] == SOCK_STREAM
            ok = socket_uci_hw.open_socket(socket_uci_hw.NET_CMD_OPEN_TCP, host, port)
        else if sock_port[fd] != 0
            ok = socket_uci_hw.open_udp_local(host, port, sock_port[fd])
        else
            ok = socket_uci_hw.open_socket(socket_uci_hw.NET_CMD_OPEN_UDP, host, port)
        if not ok {
            set_errno()
            return false
        }
        if sock_type[fd] == SOCK_DGRAM and socket_uci_hw.data_len >= 3
            sock_port[fd] = mkword(socket_uci_hw.data[2], socket_uci_hw.data[1])
        sock_handle[fd] = socket_uci_hw.data[0]
        sock_state[fd] = STATE_CONNECTED
        if socket_features.TRACK_SOCKETS
            track_set(fd, sock_handle[fd])
        errno = EOK
        return true
    }

    ; send up to MAX_SEND bytes, returns the number sent or SOCKET_ERROR
    sub send(ubyte fd, uword buf, uword size) -> uword {
        if not valid_fd(fd)
            return SOCKET_ERROR
        when sock_state[fd] {
            STATE_CONNECTED -> {}
            STATE_EOF -> {
                ; half-close: the peer stopped sending, we may still send.
                ; Never to a handle that another socket of ours has by now
                ; (the firmware may have closed ours and reused the number).
                if sock_type[fd] != SOCK_STREAM or handle_in_use(fd, sock_handle[fd]) {
                    errno = ENOTCONN
                    return SOCKET_ERROR
                }
            }
            else -> {
                errno = ENOTCONN
                return SOCKET_ERROR
            }
        }
        if size > MAX_SEND
            size = MAX_SEND
        ; an empty send is an empty datagram for UDP, nothing for TCP
        if size == 0 and sock_type[fd] == SOCK_STREAM {
            errno = EOK
            return 0
        }
        uword n = socket_uci_hw.write_socket(sock_handle[fd], buf, size)
        if n == $ffff {
            set_errno()
            return SOCKET_ERROR
        }
        errno = EOK
        return n
    }

    ; Never waits.  Returns the number of bytes received, 0 when the peer
    ; closed (TCP; for UDP 0 is an empty datagram), or SOCKET_ERROR with
    ; errno EWOULDBLOCK when there is no data yet.  A UDP datagram larger
    ; than size is cut off: errno is EMSGSIZE and the size is returned.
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
        if size > max_read
            size = max_read
        if size == 0 {
            errno = EINVAL
            return SOCKET_ERROR
        }
        uword n = socket_uci_hw.read_socket_into(sock_handle[fd], buf, size)
        if socket_features.BIG_READS and size > socket_uci_hw.ONE_BLOCK_READ
                and (socket_uci_hw.status_code == socket_uci_hw.S_INVALID
                     or socket_uci_hw.status_code == socket_uci_hw.S_OUT_OF_RANGE) {
            ; the firmware takes no more than one reply block: from now on
            ; ask for that much, and this read again
            max_read = socket_uci_hw.ONE_BLOCK_READ
            size = max_read
            n = socket_uci_hw.read_socket_into(sock_handle[fd], buf, size)
        }
        when socket_uci_hw.status_code {
            socket_uci_hw.S_OK, socket_uci_hw.S_TRUNCATED -> {
                if n == $ffff {
                    ; older firmware: "nothing yet" with an OK status
                    errno = EWOULDBLOCK
                    return SOCKET_ERROR
                }
                errno = EOK
                if socket_uci_hw.status_code == socket_uci_hw.S_TRUNCATED
                    errno = EMSGSIZE
                return n
            }
            socket_uci_hw.S_CLOSED -> {
                ; the firmware has closed its socket already
                sock_state[fd] = STATE_EOF
                if socket_features.TRACK_SOCKETS
                    track_set(fd, $ff)
                errno = EOK
                return 0
            }
        }
        set_errno()
        return SOCKET_ERROR
    }

    ; Close the socket.  The fd is always freed; false means the firmware
    ; reported an error (errno).
    sub close(ubyte fd) -> bool {
        if not valid_fd(fd)
            return false
        bool ok = true
        errno = EOK
        ubyte handle = sock_handle[fd]
        when sock_state[fd] {
            STATE_CONNECTED -> {
                if not socket_uci_hw.close_socket(handle) {
                    set_errno()
                    ok = false
                }
            }
            STATE_EOF -> {
                ; Current firmware closed this handle when it reported the
                ; close, and may have given the number to a newer socket of
                ; ours.  Older firmware may still hold it.  Only close it when
                ; no other open socket of ours uses the same handle.
                if not handle_in_use(fd, handle)
                    void socket_uci_hw.close_socket(handle)
            }
            STATE_LISTENING -> {
                void socket_uci_hw.listener_stop()
            }
        }
        if socket_features.TRACK_SOCKETS
            track_set(fd, $ff)
        free_fd(fd)
        return ok
    }

    ; true if a connected socket other than fd has this firmware handle
    sub handle_in_use(ubyte fd, ubyte handle) -> bool {
        ubyte other
        for other in 0 to MAX_SOCKETS - 1 {
            if other != fd and sock_state[other] == STATE_CONNECTED and sock_handle[other] == handle
                return true
        }
        return false
    }

    ; start listening for one incoming TCP connection on port
    sub listen(ubyte fd, uword port) -> bool {
        if not valid_fd(fd)
            return false
        if sock_type[fd] != SOCK_STREAM or sock_state[fd] != STATE_CREATED {
            errno = EINVAL
            return false
        }
        if not socket_uci_hw.listener_start(port) {
            set_errno()
            return false
        }
        ubyte state = socket_uci_hw.listener_state()
        if state == socket_uci_hw.LISTENER_BIND_ERROR or state == socket_uci_hw.LISTENER_PORT_IN_USE {
            void socket_uci_hw.listener_stop()
            errno = EADDRINUSE
            return false
        }
        sock_state[fd] = STATE_LISTENING
        errno = EOK
        return true
    }

    ; Never waits.  Returns a new connected socket, or INVALID_SOCKET with
    ; errno EWOULDBLOCK while no client has connected yet.
    sub accept(ubyte fd) -> ubyte {
        if not valid_fd(fd)
            return INVALID_SOCKET
        if sock_state[fd] != STATE_LISTENING {
            errno = EINVAL
            return INVALID_SOCKET
        }
        ubyte state = socket_uci_hw.listener_state()
        if state == socket_uci_hw.LISTENER_LISTENING {
            errno = EWOULDBLOCK
            return INVALID_SOCKET
        }
        if state != socket_uci_hw.LISTENER_CONNECTED {
            set_errno()
            if errno == EOK
                errno = EIO
            return INVALID_SOCKET
        }
        ubyte handle = socket_uci_hw.listener_socket()
        if handle == $ff {
            set_errno()
            return INVALID_SOCKET
        }
        ubyte newfd = create(SOCK_STREAM)
        if newfd == INVALID_SOCKET
            return INVALID_SOCKET
        sock_handle[newfd] = handle
        sock_state[newfd] = STATE_CONNECTED
        if socket_features.TRACK_SOCKETS
            track_set(newfd, handle)
        errno = EOK
        return newfd
    }

    ; ------------------------------------------------------------------
    ; record of open firmware handles (socket_features.TRACK_SOCKETS)
    ; ------------------------------------------------------------------
    ; At socket_platform.TRACK_ADDR: "LNET" (ascii), the firmware handle of
    ; each fd ($ff: none), and a check byte over all of it.  Memory that
    ; does not have the signature and the right check byte is not ours.

    const ubyte TRACK_SIZE = 4 + MAX_SOCKETS + 1
    ubyte leftovers                     ; handles init() closed for an earlier program

    ; close what an earlier program left open, then start a new record
    sub track_init() {
        uword rec = socket_platform.TRACK_ADDR
        leftovers = 0
        if @(rec) == $4c and @(rec + 1) == $4e and @(rec + 2) == $45 and @(rec + 3) == $54
                and @(rec + TRACK_SIZE - 1) == track_check() {
            ubyte fd
            for fd in 0 to MAX_SOCKETS - 1 {
                ubyte handle = @(rec + 4 + fd)
                if handle != $ff {
                    void socket_uci_hw.close_socket(handle)
                    leftovers++
                }
            }
        }
        @(rec) = $4c                    ; "LNET"
        @(rec + 1) = $4e
        @(rec + 2) = $45
        @(rec + 3) = $54
        sys.memset(rec + 4, MAX_SOCKETS, $ff)
        @(rec + TRACK_SIZE - 1) = track_check()
    }

    sub track_set(ubyte fd, ubyte handle) {
        @(socket_platform.TRACK_ADDR + 4 + fd) = handle
        @(socket_platform.TRACK_ADDR + TRACK_SIZE - 1) = track_check()
    }

    ; the check byte: the record's bytes, each rotated in
    sub track_check() -> ubyte {
        ubyte check = $a5
        ubyte i
        for i in 0 to TRACK_SIZE - 2 {
            check = (check << 1 | check >> 7) ^ @(socket_platform.TRACK_ADDR + i)
        }
        return check
    }

    ; translate the last UCI status into errno (EIO if it was OK)
    sub set_errno() {
        uword e = socket_uci_hw.status_errno
        when socket_uci_hw.status_code {
            socket_uci_hw.S_OK -> errno = EIO
            socket_uci_hw.S_CLOSED -> errno = ECONNRESET
            socket_uci_hw.S_NO_DATA -> {
                ; "02,NO DATA: <errno>" carries any failed receive: only
                ; EWOULDBLOCK (11) means "nothing yet"
                when e {
                    0, 11 -> errno = EWOULDBLOCK
                    9 -> errno = EBADF
                    104, 113 -> errno = ECONNRESET
                    107, 128 -> errno = ENOTCONN
                    else -> errno = EIO
                }
            }
            socket_uci_hw.S_TRUNCATED -> errno = EMSGSIZE
            socket_uci_hw.S_CONNECT_ERROR -> {
                ; lwIP / newlib errno numbers
                when e {
                    110, 116 -> errno = ETIMEDOUT
                    113, 118 -> errno = EHOSTUNREACH
                    else -> errno = ECONNREFUSED
                }
            }
            socket_uci_hw.S_SEND_ERROR -> {
                when e {
                    9 -> errno = EBADF
                    104, 113 -> errno = ECONNRESET
                    107, 128 -> errno = ENOTCONN
                    else -> errno = EIO
                }
            }
            socket_uci_hw.S_UNKNOWN_CMD -> errno = EOPNOTSUPP
            socket_uci_hw.S_INVALID, socket_uci_hw.S_OUT_OF_RANGE -> errno = EINVAL
            socket_uci_hw.S_NO_INTERFACE -> errno = ENETDOWN
            socket_uci_hw.S_UNRESOLVED -> errno = EHOSTUNREACH
            socket_uci_hw.S_NO_SOCKET -> errno = EMFILE
            socket_uci_hw.S_PORT_IN_USE -> errno = EADDRINUSE
            socket_uci_hw.STATUS_TIMEOUT -> errno = ETIMEDOUT
            else -> errno = EIO
        }
    }
}
