;
; Socket library: driver for the Commander X16 "Calypso" board.
;
; Uses the net.bin driver loaded at $A000 (see socket_calypso_hw.p8, block
; 'socket_calypso_hw'; source: https://codeberg.org/smrobtzz/x16-esp-fw ).
; The API is described in socket_base.p8, which is merged into this block.
;
; Tested on an X16 with a Calypso board (2026-12-09), against the firmware
; source in x16-esp-fw (main/net.c), which decides most of the behavior:
;
; Calypso specifics:
;   - net.bin has 4 sockets (0-3) chosen by the caller; the socket table
;     picks a free one in connect()
;   - TCP only: SOCK_DGRAM connect() fails with EOPNOTSUPP
;   - recv() reads at most 255 bytes per call: net.bin's receive loop copies
;     255 bytes per 256 byte page (ldx #$ff), so longer reads leave gaps
;   - no listen/accept, no local_ip
;   - a refused connect shows as the RST error bit (ECONNREFUSED)
;   - after the peer's FIN the firmware drops sends but reports them as
;     sent: send() asks for the connected bit first (ENOTCONN)
;   - a host name that does not resolve crashes the board's firmware (and
;     the X16 waits for it): give addresses, or names that resolve
;   - the firmware closes a socket's lwIP connection only while it is
;     connected: a connection the peer closed, or a connect that timed
;     out, is not freed on the board.  A closed connection's callbacks
;     stay on its slot: connect() takes the slots round robin
;   - when lwIP's send buffer is full (about 5.7 KB not yet acknowledged)
;     the firmware drops the data but reports it as sent: long uploads
;     can lose data (needs a firmware fix)
;

%import socket_base
%import socket_calypso_hw

socket {
    %option ignore_unused

    str driver_name = "calypso"

    const uword MAX_SEND = 1024
    const uword MAX_RECV = 255
    const ubyte HW_SOCKETS = 4
    ; connections that can be open at once (the portable name)
    const ubyte MAX_CONNECTIONS = HW_SOCKETS

    ; jiffies connect() waits for the connection
    uword connect_timeout = 10 * 60

    sub init() -> bool {
        if not socket_calypso_hw.load() {
            errno = ENODEV
            return false
        }
        errno = EOK
        return true
    }

    sub driver_info() -> uword {
        return iso:"calypso net.bin"
    }

    sub driver_status() -> uword {
        return iso:""
    }

    ; "hw 0:2/0 1:0/- ...": each net.bin socket's poll bits (1 data waiting,
    ; 2 connected) and the fd of ours that holds it (- for none)
    str stats_buffer = "?" * 40
    sub driver_stats() -> uword {
        sys.set_irqd()
        socket_calypso_hw.net_poll()
        sys.clear_irqd()
        ubyte[HW_SOCKETS] bits
        ubyte hw
        for hw in 0 to HW_SOCKETS - 1
            bits[hw] = socket_calypso_hw.poll.socket[hw]
        void strings.copy("hw", stats_buffer)
        for hw in 0 to HW_SOCKETS - 1 {
            void strings.append(stats_buffer, " ")
            void strings.append(stats_buffer, conv.str_ub(hw))
            void strings.append(stats_buffer, ":")
            void strings.append(stats_buffer, conv.str_ub(bits[hw]))
            void strings.append(stats_buffer, "/")
            ubyte owner = hw_owner(hw)
            if owner == $ff
                void strings.append(stats_buffer, "-")
            else
                void strings.append(stats_buffer, conv.str_ub(owner))
        }
        return stats_buffer
    }

    ; the fd of ours that holds net.bin socket hw, or $ff
    sub hw_owner(ubyte hw) -> ubyte {
        ubyte fd
        for fd in 0 to MAX_SOCKETS - 1 {
            if sock_state[fd] != STATE_FREE and sock_state[fd] != STATE_CREATED and sock_handle[fd] == hw
                return fd
        }
        return $ff
    }

    sub local_ip(uword ip4) -> bool {
        errno = EOPNOTSUPP
        return false
    }

    ; A net.bin socket number no open socket of ours uses, or $ff.  Round
    ; robin: the firmware leaves a closed connection's callbacks on its
    ; slot, and the peer's FIN for it, arriving after the slot was opened
    ; again, clears the new connection's connected bit.  A closed slot
    ; rests while the others are used.
    ubyte next_hw
    sub free_hw_socket() -> ubyte {
        ubyte i
        for i in 0 to HW_SOCKETS - 1 {
            ubyte hw = (next_hw + i) & (HW_SOCKETS - 1)
            if not hw_in_use(hw) {
                next_hw = (hw + 1) & (HW_SOCKETS - 1)
                return hw
            }
        }
        return $ff
    }

    sub hw_in_use(ubyte hw) -> bool {
        ubyte fd
        for fd in 0 to MAX_SOCKETS - 1 {
            if sock_state[fd] != STATE_FREE and sock_state[fd] != STATE_CREATED and sock_handle[fd] == hw
                return true
        }
        return false
    }

    ; net.bin status flags of one socket
    sub hw_status(ubyte hw) -> ubyte {
        sys.set_irqd()
        socket_calypso_hw.net_poll()
        sys.clear_irqd()
        return socket_calypso_hw.poll.socket[hw]
    }

    sub bind(ubyte fd, uword port) -> bool {
        if valid_fd(fd)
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
        ubyte hw = free_hw_socket()
        if hw == $ff {
            errno = EMFILE
            return false
        }
        ; name or dotted ip -> address in zero page, where open() takes it.
        ; The parameters are in zero page over cx16.r1-r10: work out
        ; everything first, so no call can change them before net.bin's.
        uword host_len = strings.length(host)
        socket_calypso_hw.gethostbyname.buf = host
        socket_calypso_hw.gethostbyname.buf_sz = host_len
        socket_calypso_hw.net_gethostbyname()

        socket_calypso_hw.open.ip_ty = socket_calypso_hw.IP_V4
        socket_calypso_hw.open.socket_arg0 = lsb(port)
        socket_calypso_hw.open.socket_arg1 = msb(port)
        socket_calypso_hw.open.socket = hw
        socket_calypso_hw.open.socket_ty = socket_calypso_hw.SOCK_TCP
        socket_calypso_hw.net_open()

        uword t0 = cbm.RDTIM16()
        repeat {
            ubyte st = hw_status(hw)
            if (st & socket_calypso_hw.SOCK_STAT_CONNECTED) != 0
                break
            if (st & socket_calypso_hw.SOCK_ERR_MASK) != 0 {
                ; lwIP gave up on it (and freed its pcb)
                socket_calypso_hw.close.socket = hw
                socket_calypso_hw.net_close()
                errno = EIO
                if (st & socket_calypso_hw.SOCK_ERR_MASK) == socket_calypso_hw.SOCK_ERR_RST
                    errno = ECONNREFUSED
                return false
            }
            if cbm.RDTIM16() - t0 >= connect_timeout {
                socket_calypso_hw.close.socket = hw
                socket_calypso_hw.net_close()
                errno = ETIMEDOUT
                return false
            }
            sys.wait(5)
        }
        sock_handle[fd] = hw
        sock_state[fd] = STATE_CONNECTED
        errno = EOK
        return true
    }

    sub send(ubyte fd, uword buf, uword size) -> uword {
        if not valid_fd(fd)
            return SOCKET_ERROR
        ; also after the peer closed (half-close): the hardware socket is
        ; ours until close()
        if sock_state[fd] != STATE_CONNECTED and not (sock_state[fd] == STATE_EOF and sock_type[fd] == SOCK_STREAM) {
            errno = ENOTCONN
            return SOCKET_ERROR
        }
        if size > MAX_SEND
            size = MAX_SEND
        if size == 0 {
            errno = EOK
            return 0
        }
        ; The firmware drops a send on a socket that is no longer connected
        ; (also after the peer's FIN) but reports it as sent: ask first.
        ubyte st = hw_status(sock_handle[fd])
        if (st & socket_calypso_hw.SOCK_STAT_CONNECTED) == 0 {
            errno = ENOTCONN
            if (st & socket_calypso_hw.SOCK_ERR_MASK) == socket_calypso_hw.SOCK_ERR_RST
                errno = ECONNRESET
            return SOCKET_ERROR
        }
        socket_calypso_hw.send.socket = sock_handle[fd]
        socket_calypso_hw.send.buf_sz = size
        socket_calypso_hw.send.buf = buf
        socket_calypso_hw.net_send()
        errno = EOK
        return socket_calypso_hw.send.sent_sz
    }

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
        if size > MAX_RECV
            size = MAX_RECV
        if size == 0 {
            errno = EINVAL
            return SOCKET_ERROR
        }
        ubyte hw = sock_handle[fd]
        socket_calypso_hw.recv.socket = hw
        socket_calypso_hw.recv.buf_sz = size
        socket_calypso_hw.recv.buf = buf
        sys.set_irqd()
        socket_calypso_hw.net_recv()
        sys.clear_irqd()
        ubyte n = socket_calypso_hw.recv.recv_sz
        if n != 0 {
            errno = EOK
            return n
        }
        ; nothing: still connected means "no data yet"
        ubyte st = hw_status(hw)
        if (st & socket_calypso_hw.SOCK_STAT_CONNECTED) == 0 {
            sock_state[fd] = STATE_EOF
            if (st & socket_calypso_hw.SOCK_ERR_MASK) == socket_calypso_hw.SOCK_ERR_RST {
                errno = ECONNRESET
                return SOCKET_ERROR
            }
            errno = EOK
            return 0
        }
        errno = EWOULDBLOCK
        return SOCKET_ERROR
    }

    sub close(ubyte fd) -> bool {
        if not valid_fd(fd)
            return false
        if sock_state[fd] == STATE_CONNECTED or sock_state[fd] == STATE_EOF {
            socket_calypso_hw.close.socket = sock_handle[fd]
            socket_calypso_hw.net_close()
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
}
