;
; Socket library: driver for the Commander X16 "Calypso" board.
;
; Uses the net.bin driver loaded at $A000 (see netdrv_calypso.p8, block
; 'calypso'; source: https://codeberg.org/smrobtzz/x16-esp-fw ).
; The API is described in socket_base.p8, which is merged into this block.
;
; UNTESTED on hardware: this follows the old socket_calypso code and the
; net.bin interface as documented in netdrv_calypso.p8.
;
; Calypso specifics:
;   - net.bin has 4 sockets (0-3) chosen by the caller; the socket table
;     picks a free one in connect()
;   - TCP only: SOCK_DGRAM connect() fails with EOPNOTSUPP
;   - recv() reads at most 255 bytes per call (buf_sz above 255 failed)
;   - no listen/accept, no local_ip
;

%import socket_base
%import netdrv_calypso

socket {
    %option ignore_unused

    str driver_name = "calypso"

    const uword MAX_SEND = 1024
    const uword MAX_RECV = 255
    const ubyte HW_SOCKETS = 4

    ; jiffies connect() waits for the connection
    uword connect_timeout = 10 * 60

    sub init() -> bool {
        if not calypso.load() {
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

    sub driver_stats() -> uword {
        return "calypso"
    }

    sub local_ip(uword ip4) -> bool {
        errno = EOPNOTSUPP
        return false
    }

    ; a net.bin socket number no open socket of ours uses, or $ff
    sub free_hw_socket() -> ubyte {
        ubyte hw
        for hw in 0 to HW_SOCKETS - 1 {
            if not hw_in_use(hw)
                return hw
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
        calypso.net_poll()
        sys.clear_irqd()
        return calypso.poll.socket[hw]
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
        ; name or dotted ip -> address in zero page, where open() takes it
        calypso.gethostbyname.buf = host
        calypso.gethostbyname.buf_sz = strings.length(host)
        calypso.net_gethostbyname()

        calypso.open.ip_ty = calypso.IP_V4
        calypso.open.socket_arg0 = lsb(port)
        calypso.open.socket_arg1 = msb(port)
        calypso.open.socket = hw
        calypso.open.socket_ty = calypso.SOCK_TCP
        calypso.net_open()

        uword t0 = cbm.RDTIM16()
        repeat {
            if (hw_status(hw) & calypso.SOCK_STAT_CONNECTED) != 0
                break
            if cbm.RDTIM16() - t0 >= connect_timeout {
                calypso.close.socket = hw
                calypso.net_close()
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
        calypso.send.socket = sock_handle[fd]
        calypso.send.buf_sz = size
        calypso.send.buf = buf
        calypso.net_send()
        errno = EOK
        return calypso.send.sent_sz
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
        calypso.recv.socket = hw
        calypso.recv.buf_sz = size
        calypso.recv.buf = buf
        sys.set_irqd()
        calypso.net_recv()
        sys.clear_irqd()
        ubyte n = calypso.recv.recv_sz
        if n != 0 {
            errno = EOK
            return n
        }
        ; nothing: still connected means "no data yet"
        if (hw_status(hw) & calypso.SOCK_STAT_CONNECTED) == 0 {
            sock_state[fd] = STATE_EOF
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
            calypso.close.socket = sock_handle[fd]
            calypso.net_close()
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
