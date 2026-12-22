;
; Socket library: driver for the Commander X16 "Calypso" board.
;
; Uses the net.bin driver loaded at $A000 (see socket_calypso_hw.p8, block
; 'socket_calypso_hw'; source: https://codeberg.org/smrobtzz/x16-esp-fw ).
; The API is described in socket_base.p8, which is merged into this block.
;
;
; Tested on an X16 with a Calypso board (2026-12-09), against the firmware
; source in x16-esp-fw (main/net.c), which decides most of the behavior.
; docs/calypso.md lists the firmware bugs found and their fixes.  init()
; reads net.bin's capability bits (upstream 9.4 and later, see
; socket_calypso_hw.caps()): any bit means the bug fixes, CAP_SET2 the
; enhancements as well (half-close, UDP send, open and send result
; codes).  A net.bin without them (release 9.3 and older, our older
; firmware) is told by its code (socket_calypso_hw.fixed()) and a probe
; (probe_full()); the old firmware gets the workarounds.  With the
; bug fixes only, the old firmware's send(), no UDP and no half-close
; apply (see below).
;
; Calypso specifics:
;   - net.bin has 4 sockets (0-3) chosen by the caller; connect() takes a
;     free one, round robin
;   - no listen/accept, no local_ip
;   - a refused connect shows as the RST error bit (ECONNREFUSED)
;   - UDP: the firmware puts a header (address, port) before every
;     datagram; the driver adds it on send, and recv() keeps only
;     datagrams from the address and port connect() was given (any, for
;     0.0.0.0 and port 0).  bind(fd, 0) and no bind take a port of ours,
;     as the firmware does not say which one it picked
;   - socket_features.UDP off: no UDP on any firmware, and no datagram
;     buffer (1491 bytes)
;
; Old firmware, and firmware with the bug fixes only (full_fw false):
;   - TCP only: SOCK_DGRAM connect() fails with EOPNOTSUPP
;   - no send after the peer's FIN; the firmware drops such sends but
;     reports them sent: send() asks for the connected bit first
;
; Old firmware only (fixed() false):
;   - recv() reads at most 255 bytes per call: net.bin's receive loop
;     copies 255 bytes per 256 byte page (ldx #$ff)
;   - a host name that does not resolve crashes the board's firmware
;   - a full send buffer drops data but reports it as sent
;   - a closed connection's callbacks stay on its slot (hence the round
;     robin), and a connection the peer closed is not freed on the board
;

%import socket_base
%import socket_calypso_hw
%import socket_features

socket {
    %option ignore_unused

    str driver_name = "calypso"

    const uword MAX_SEND = 1024
    const uword MAX_RECV = 1472
    ; per recv() call: MAX_RECV, 255 with the old firmware
    uword max_read = 255
    ; net.bin's capability bits (socket_calypso_hw.caps()), 0 without
    uword fw_caps
    ; the firmware is the fixed one (see the header)
    bool fixed_fw
    ; ... with the enhancements: half-close, UDP send, open and send
    ; result codes
    bool full_fw
    ; net_send's res says when the socket is not connected (the full
    ; firmware, FEAT_SEND_STATUS): no status asked for before a send
    bool send_status
    const ubyte HW_SOCKETS = 4
    ; connections that can be open at once (the portable name)
    const ubyte MAX_CONNECTIONS = HW_SOCKETS

    ; read the status with net_poll_safe (the board's handshake around the
    ; read) instead of net_poll plus a jiffy's pause after net.bin calls
    const bool SAFE_POLL = true

    ; Look up host names with the old firmware, which crashes the board
    ; when a lookup fails (a typo, a name that does not exist, no answer
    ; from the DNS server).  Off: connect() takes only dotted ip
    ; addresses there and fails with EOPNOTSUPP for a name.
    bool allow_names_old_fw = false

    ; jiffies connect() waits for the connection
    uword connect_timeout = 10 * 60

    ; Load net.bin and see what it is.  The file: the program's choice or
    ; NET.CFG's (socket_calypso_hw.chosen_file()), else the Calypso's
    ; net.bin and then the ZiModem one, NETZI.BIN; from that default
    ; search the next one is tried when one does not load or finds no
    ; device (net_init).
    sub init() -> bool {
        uword chosen = socket_calypso_hw.chosen_file()
        if chosen != 0
            return start(chosen)
        if start(socket_calypso_hw.netfile_calypso)
            return true
        return start(socket_calypso_hw.netfile_zimodem)
    }

    ; load the net.bin in this file and set up for it
    sub start(uword file) -> bool {
        if not socket_calypso_hw.load(file) {
            errno = ENODEV
            return false
        }
        impl = socket_calypso_hw.impl()
        fw_caps = socket_calypso_hw.caps()
        fw_layout = socket_calypso_hw.layout()
        fw_features = 0
        if fw_layout != 0 {
            ; described (see socket_calypso_hw.LAYOUT_ADDR): newer than the
            ; bug fixes; the feature bits say what more it has
            fw_features = socket_calypso_hw.features()
            fixed_fw = true
            full_fw = fw_features & socket_calypso_hw.FEAT_SET2 == socket_calypso_hw.FEAT_SET2
        } else if fw_caps != 0 {
            fixed_fw = true
            full_fw = fw_caps & socket_calypso_hw.CAP_SET2 != 0
        } else {
            fixed_fw = socket_calypso_hw.fixed()
            full_fw = fixed_fw and probe_full()
        }
        max_read = if fixed_fw MAX_RECV else 255
        send_status = full_fw or fw_features & socket_calypso_hw.FEAT_SEND_STATUS != 0
        ; the Calypso board itself, or another implementation of the API
        ; (another card: its net_poll needs no SPI handshake, and its
        ; calls may wait on the jiffy clock, so interrupts stay on)
        spi_board = @(impl) == 0 or strings.compare(impl, iso:"CALY") == 0
        socket_calypso_hw.give_uart(fw_features)
        if fw_features & socket_calypso_hw.FEAT_INIT != 0 {
            ; it finds its hardware (or found it as it was loaded)
            socket_calypso_hw.net_init()
            if socket_calypso_hw.init.res != 0 {
                errno = ENODEV
                return false
            }
        }
        errno = EOK
        return true
    }

    ; the Calypso board (see init())
    bool spi_board = true

    ; The firmware with the enhancements fails net_open at once for a
    ; TCP connection to address 0 (res 1); the one with the bug fixes
    ; only takes it (res 0) and frees it on net_close.  Not on the old
    ; firmware.  Uses slot 0: call it before any connect().
    sub probe_full() -> bool {
        ubyte i
        for i in 0 to 15
            socket_calypso_hw.open.ip[i] = 0
        socket_calypso_hw.open.ip_ty = socket_calypso_hw.IP_V4
        socket_calypso_hw.open.socket_arg0 = lsb(9)
        socket_calypso_hw.open.socket_arg1 = msb(9)
        socket_calypso_hw.open.socket = 0
        socket_calypso_hw.open.socket_ty = socket_calypso_hw.SOCK_TCP
        socket_calypso_hw.net_open()
        bool full = socket_calypso_hw.open.res != 0
        socket_calypso_hw.close.socket = 0
        socket_calypso_hw.net_close()
        return full
    }

    str info_caps = iso:"calypso net.bin caps $0000"
    ; net.bin's description (socket_calypso_hw.LAYOUT_ADDR): its layout
    ; version (0: not described), its implementation ("CALY", "ZIMO", ...;
    ; "" without a layout) and its socket feature bits
    ubyte fw_layout
    uword impl
    long fw_features
    str info_impl = "?" * 60

    sub driver_info() -> uword {
        if fw_layout != 0 {
            ; "ZIMO net.bin 4 sockets features $0000c00f caps $0001"
            void strings.copy(impl, info_impl)
            void strings.append(info_impl, iso:" net.bin ")
            void strings.append(info_impl, conv.str_ub(socket_calypso_hw.sockets()))
            void strings.append(info_impl, iso:" sockets features $")
            void strings.append(info_impl, conv.str_ulhex(fw_features))
            void strings.append(info_impl, iso:" caps $")
            void strings.append(info_impl, conv.str_uwhex(fw_caps))
            return info_impl
        }
        if fw_caps != 0 {
            void strings.copy(conv.str_uwhex(fw_caps), &info_caps + len(info_caps) - 4)
            return info_caps
        }
        if full_fw
            return iso:"calypso net.bin"
        if fixed_fw
            return iso:"calypso net.bin (bug fixes only)"
        return iso:"calypso net.bin (old firmware)"
    }

    ; what the net.bin says about itself (FEAT_INFO: the ZiModem one gives
    ; the modem's identification and speed), else ""
    sub driver_status() -> uword {
        if fw_features & socket_calypso_hw.FEAT_INFO != 0
            return socket_calypso_hw.info_text()
        return iso:""
    }

    ; "hw 0:2/0 1:0/- ... end 08 fail s2:20 c1/02": each net.bin socket's
    ; poll bits (1 data waiting, 2 connected, 8 peer closed, top 3 the
    ; error) and the fd of ours that holds it (- for none); the status
    ; recv() saw when it last ended a connection (EOF or reset); the last
    ; failure (s: send, r: recv reset) with its slot and status, and the
    ; connect() of that slot before it: polls until connected, the status
    str stats_buffer = "?" * 110
    ; recv(): empty reads in a row per slot; the longest run (slot, last
    ; status, net_recv's res byte) and how often the status said data was
    ; waiting while net_recv gave none
    uword[HW_SOCKETS] empty_run
    uword empty_max
    ubyte empty_hw
    ubyte empty_status
    ubyte empty_res
    uword data_but_empty
    ubyte fail_kind = '-'
    ubyte fail_polls
    ubyte fail_conn_status
    ubyte last_end_status
    ubyte conn_hw
    ubyte conn_polls
    ubyte conn_status
    ubyte fail_hw
    ubyte fail_status
    sub driver_stats() -> uword {
        poll_all()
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
        void strings.append(stats_buffer, " end ")
        void strings.append(stats_buffer, conv.str_ubhex(last_end_status))
        void strings.append(stats_buffer, " empty ")
        void strings.append(stats_buffer, conv.str_uw(empty_max))
        void strings.append(stats_buffer, "@")
        void strings.append(stats_buffer, conv.str_ub(empty_hw))
        void strings.append(stats_buffer, ":")
        void strings.append(stats_buffer, conv.str_ubhex(empty_status))
        void strings.append(stats_buffer, "/")
        void strings.append(stats_buffer, conv.str_ubhex(empty_res))
        void strings.append(stats_buffer, " hd0 ")
        void strings.append(stats_buffer, conv.str_uw(data_but_empty))
        void strings.append(stats_buffer, " fail ")
        ubyte[2] kind
        kind[0] = fail_kind
        kind[1] = 0
        void strings.append(stats_buffer, &kind)
        void strings.append(stats_buffer, conv.str_ub(fail_hw))
        void strings.append(stats_buffer, ":")
        void strings.append(stats_buffer, conv.str_ubhex(fail_status))
        void strings.append(stats_buffer, " c")
        void strings.append(stats_buffer, conv.str_ub(fail_polls))
        void strings.append(stats_buffer, "/")
        void strings.append(stats_buffer, conv.str_ubhex(fail_conn_status))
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

    ; net.bin status flags of one socket.  A plain net_poll right after
    ; another net.bin call can read wrong bytes while the board re-arms its
    ; SPI transfer (seen: "connected" for a socket still connecting, right
    ; after net_open), and more polls there made the board lose data.
    ; SAFE_POLL waits for the board's handshake around the read; without
    ; it, callers wait a jiffy first where a wrong answer matters (see
    ; connect() and recv()).
    sub hw_status(ubyte hw) -> ubyte {
        poll_all()
        return socket_calypso_hw.poll.socket[hw]
    }

    ; all four status bytes into socket_calypso_hw.poll.socket
    sub poll_all() {
        if not spi_board {
            socket_calypso_hw.net_poll()
            return
        }
        sys.set_irqd()
        if SAFE_POLL
            socket_calypso_hw.net_poll_safe()
        else
            socket_calypso_hw.net_poll()
        sys.clear_irqd()
    }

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
        if not socket_features.UDP or sock_type[fd] != SOCK_DGRAM or not full_fw {
            errno = EOPNOTSUPP
            return false
        }
        sock_port[fd] = port
        errno = EOK
        return true
    }

    ; UDP: each net.bin socket's other side, as the datagram header has it
    const ubyte ADDR_SZ = 17        ; 16 address bytes and the type
    ubyte[HW_SOCKETS * ADDR_SZ] peer_addr
    uword[HW_SOCKETS] peer_port
    bool[HW_SOCKETS] peer_any       ; 0.0.0.0: from any address
    ; a datagram with its header, sent or received (1 byte without UDP:
    ; prog8c keeps a memory() slab even when nothing uses it)
    const uword DGRAM_SZ = socket_calypso_hw.UDP_HDR_SZ + MAX_RECV
    uword dgram = memory("calypso_dgram", if socket_features.UDP DGRAM_SZ else 1, 0)
    ; the next local port bind(fd, 0) takes (49152-65535)
    uword next_lport

    ; The address of host (name or dotted ip) in zero page, where open()
    ; takes it.  A dotted ip is not looked up.  Sets errno when it fails.
    sub resolve(uword host) -> bool {
        if parse_ipv4(host) {
            ; net.bin's address: 16 bytes (IPv4: its 4 bytes first), type.
            ; No library calls: they may use cx16.r0-r2, under the address
            ubyte i
            for i in 0 to 15
                socket_calypso_hw.gethostbyname.ip[i] = 0
            for i in 0 to 3
                socket_calypso_hw.gethostbyname.ip[i] = ipv4[i]
            socket_calypso_hw.gethostbyname.ip_ty = socket_calypso_hw.IP_V4
            return true
        }
        if not fixed_fw and not allow_names_old_fw {
            errno = EOPNOTSUPP
            return false
        }
        errno = EHOSTUNREACH
        ; the parameters are in zero page over cx16.r1-r10: work out
        ; everything first, so no call can change them before net.bin's
        uword host_len = strings.length(host)
        socket_calypso_hw.gethostbyname.buf = host
        socket_calypso_hw.gethostbyname.buf_sz = host_len
        socket_calypso_hw.net_gethostbyname()
        ; fixed firmware: res 1 when it did not resolve, with no address
        ; type (ours) or address 0.0.0.0 of type IP_V4 (upstream Release
        ; 9.3).  The old one leaves junk in res, but always sets the type.
        if socket_calypso_hw.gethostbyname.ip_ty == 0
            return false
        return not (fixed_fw and socket_calypso_hw.gethostbyname.res == 1)
    }

    ; a dotted IPv4 address ("192.168.1.10") into ipv4
    ubyte[4] ipv4
    sub parse_ipv4(uword s) -> bool {
        ubyte part = 0
        uword value = 0
        ubyte digits = 0
        repeat {
            ubyte c = @(s)
            s++
            ; digits and the dot are the same in PETSCII and ISO
            if c >= $30 and c <= $39 {
                value = value * 10 + c - $30
                digits++
                if digits > 3 or value > 255
                    return false
            } else {
                if digits == 0
                    return false
                ipv4[part] = lsb(value)
                part++
                if c == 0
                    return part == 4
                if c != $2e or part == 4
                    return false
                value = 0
                digits = 0
            }
        }
    }

    sub connect(ubyte fd, uword host, uword port) -> bool {
        if not valid_fd(fd)
            return false
        if sock_state[fd] != STATE_CREATED {
            errno = EISCONN
            return false
        }
        bool udp = sock_type[fd] == SOCK_DGRAM
        if udp and not (socket_features.UDP and full_fw) {
            errno = EOPNOTSUPP
            return false
        }
        ubyte hw = free_hw_socket()
        if hw == $ff {
            errno = EMFILE
            return false
        }
        if socket_features.UDP and udp
            return connect_udp(fd, hw, host, port)

        if not resolve(host)
            return false
        socket_calypso_hw.open.ip_ty = socket_calypso_hw.IP_V4
        socket_calypso_hw.open.socket_arg0 = lsb(port)
        socket_calypso_hw.open.socket_arg1 = msb(port)
        socket_calypso_hw.open.socket = hw
        socket_calypso_hw.open.socket_ty = socket_calypso_hw.SOCK_TCP
        socket_calypso_hw.net_open()
        if fixed_fw and socket_calypso_hw.open.res != 0 {
            socket_calypso_hw.close.socket = hw
            socket_calypso_hw.net_close()
            errno = EIO
            return false
        }

        uword t0 = cbm.RDTIM16()
        conn_hw = hw
        conn_polls = 0
        empty_run[hw] = 0
        repeat {
            ; never poll right after net_open (see hw_status)
            if not SAFE_POLL
                sys.wait(1)
            ubyte st = hw_status(hw)
            conn_status = st
            if conn_polls != 255
                conn_polls++
            if (st & socket_calypso_hw.SOCK_STAT_CONNECTED) != 0
                break
            if (st & socket_calypso_hw.SOCK_ERR_ANY) != 0 {
                ; lwIP gave up on it (and freed its pcb)
                socket_calypso_hw.close.socket = hw
                socket_calypso_hw.net_close()
                errno = EIO
                if (st & socket_calypso_hw.SOCK_ERR_MASK) == socket_calypso_hw.SOCK_ERR_RST
                    errno = ECONNREFUSED
                if (st & socket_calypso_hw.SOCK_ERR_MASK) == socket_calypso_hw.SOCK_ERR_NOHOST
                    errno = EHOSTUNREACH
                return false
            }
            if cbm.RDTIM16() - t0 >= connect_timeout {
                socket_calypso_hw.close.socket = hw
                socket_calypso_hw.net_close()
                errno = ETIMEDOUT
                return false
            }
            sys.wait(4)
        }
        sock_handle[fd] = hw
        sock_state[fd] = STATE_CONNECTED
        errno = EOK
        return true
    }

    sub connect_udp(ubyte fd, ubyte hw, uword host, uword port) -> bool {
        ubyte base = hw * ADDR_SZ
        ubyte i
        peer_any[hw] = strings.compare(host, iso:"0.0.0.0") == 0
        if peer_any[hw] {
            for i in 0 to ADDR_SZ - 1
                peer_addr[base + i] = 0
            peer_addr[base + ADDR_SZ - 1] = socket_calypso_hw.IP_V4
        } else {
            if not resolve(host)
                return false
            for i in 0 to ADDR_SZ - 1
                peer_addr[base + i] = @(&socket_calypso_hw.gethostbyname.ip + i)
        }
        peer_port[hw] = port

        ; the firmware does not tell the port it picks for 0: pick one
        bool any_port = sock_port[fd] == 0
        if next_lport < $c000
            next_lport = $c000 | (cbm.RDTIM16() & $3fff)
        repeat 4 {
            uword lport = sock_port[fd]
            if any_port {
                lport = next_lport
                next_lport++
                if next_lport < $c000
                    next_lport = $c000
            }
            socket_calypso_hw.open.socket = hw
            socket_calypso_hw.open.socket_ty = socket_calypso_hw.SOCK_UDP
            socket_calypso_hw.open.socket_arg0 = lsb(lport)
            socket_calypso_hw.open.socket_arg1 = msb(lport)
            socket_calypso_hw.net_open()
            if socket_calypso_hw.open.res == 0 {
                sock_port[fd] = lport
                sock_handle[fd] = hw
                sock_state[fd] = STATE_CONNECTED
                errno = EOK
                return true
            }
            socket_calypso_hw.close.socket = hw
            socket_calypso_hw.net_close()
            if not any_port
                break
        }
        errno = EADDRINUSE
        return false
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
        if socket_features.UDP and sock_type[fd] == SOCK_DGRAM
            return send_udp(sock_handle[fd], buf, size)
        if size == 0 {
            errno = EOK
            return 0
        }
        ubyte hw = sock_handle[fd]
        ubyte st
        if not send_status {
            ; The old firmware drops a send on a socket that is no longer
            ; connected (also after the peer's FIN) but reports it as
            ; sent: ask first.
            st = hw_status(hw)
            if (st & socket_calypso_hw.SOCK_STAT_CONNECTED) == 0
                return send_failed(hw, st)
        }
        socket_calypso_hw.send.socket = hw
        socket_calypso_hw.send.buf_sz = size
        socket_calypso_hw.send.buf = buf
        socket_calypso_hw.net_send()
        ; the full firmware: 1 when nothing can be sent (not connected);
        ; 0 sent (send buffer full) is "try again"
        if send_status and socket_calypso_hw.send.res != 0
            return send_failed(hw, hw_status(hw))
        errno = EOK
        return socket_calypso_hw.send.sent_sz
    }

    ; keep the failure and the connect() that came before it
    sub note_failure(ubyte kind, ubyte hw, ubyte st) {
        fail_kind = kind
        fail_hw = hw
        fail_status = st
        fail_polls = 0
        fail_conn_status = 0
        if conn_hw == hw {
            fail_polls = conn_polls
            fail_conn_status = conn_status
        }
    }

    sub send_failed(ubyte hw, ubyte st) -> uword {
        note_failure('s', hw, st)
        errno = ENOTCONN
        if (st & socket_calypso_hw.SOCK_ERR_MASK) == socket_calypso_hw.SOCK_ERR_RST
            errno = ECONNRESET
        return SOCKET_ERROR
    }

    ; one datagram, with the header in front
    sub send_udp(ubyte hw, uword buf, uword size) -> uword {
        ubyte base = hw * ADDR_SZ
        ubyte i
        for i in 0 to ADDR_SZ - 1
            dgram[i] = peer_addr[base + i]
        dgram[ADDR_SZ] = lsb(peer_port[hw])
        dgram[ADDR_SZ + 1] = msb(peer_port[hw])
        if size != 0
            sys.memcopy(buf, dgram + socket_calypso_hw.UDP_HDR_SZ, size)
        socket_calypso_hw.send.socket = hw
        socket_calypso_hw.send.buf_sz = size + socket_calypso_hw.UDP_HDR_SZ
        socket_calypso_hw.send.buf = dgram
        socket_calypso_hw.net_send()
        if socket_calypso_hw.send.res != 0 {
            errno = EIO
            return SOCKET_ERROR
        }
        errno = EOK
        return size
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
        if size == 0 {
            errno = EINVAL
            return SOCKET_ERROR
        }
        ubyte hw = sock_handle[fd]
        if socket_features.UDP and sock_type[fd] == SOCK_DGRAM
            return recv_udp(hw, buf, size)
        if size > max_read
            size = max_read
        socket_calypso_hw.recv.socket = hw
        socket_calypso_hw.recv.buf_sz = size
        socket_calypso_hw.recv.buf = buf
        if spi_board
            sys.set_irqd()
        socket_calypso_hw.net_recv()
        if spi_board
            sys.clear_irqd()
        uword n = socket_calypso_hw.recv.recv_sz
        ubyte res = socket_calypso_hw.recv.res
        if n != 0 {
            empty_run[hw] = 0
            errno = EOK
            return n
        }
        ; nothing: still connected means "no data yet"
        ubyte st = hw_status(hw)
        if empty_run[hw] != $ffff
            empty_run[hw]++
        if empty_run[hw] >= empty_max {
            empty_max = empty_run[hw]
            empty_hw = hw
            empty_status = st
            empty_res = res
        }
        if (st & socket_calypso_hw.SOCK_STAT_HAS_DATA) != 0 {
            data_but_empty++
            ; the data (and maybe the peer's FIN after it) came between
            ; net_recv and the poll: read it first, the next call gets it
            errno = EWOULDBLOCK
            return SOCKET_ERROR
        }
        if (st & socket_calypso_hw.SOCK_STAT_CONNECTED) == 0 {
            if not SAFE_POLL {
                ; that poll came right after net_recv (see hw_status): ask
                ; again before ending the connection
                sys.wait(1)
                st = hw_status(hw)
                if (st & (socket_calypso_hw.SOCK_STAT_HAS_DATA | socket_calypso_hw.SOCK_STAT_CONNECTED)) != 0 {
                    errno = EWOULDBLOCK
                    return SOCKET_ERROR
                }
            }
            last_end_status = st
            sock_state[fd] = STATE_EOF
            if (st & socket_calypso_hw.SOCK_ERR_MASK) == socket_calypso_hw.SOCK_ERR_RST {
                note_failure('r', hw, st)
                errno = ECONNRESET
                return SOCKET_ERROR
            }
            errno = EOK
            return 0
        }
        errno = EWOULDBLOCK
        return SOCKET_ERROR
    }

    ; The next datagram from our peer.  A datagram larger than size is
    ; cut off: errno is EMSGSIZE and size is returned.
    sub recv_udp(ubyte hw, uword buf, uword size) -> uword {
        repeat {
            socket_calypso_hw.recv.socket = hw
            socket_calypso_hw.recv.buf_sz = DGRAM_SZ
            socket_calypso_hw.recv.buf = dgram
            if spi_board
                sys.set_irqd()
            socket_calypso_hw.net_recv()
            if spi_board
                sys.clear_irqd()
            uword n = socket_calypso_hw.recv.recv_sz
            if n == 0 {
                errno = EWOULDBLOCK
                return SOCKET_ERROR
            }
            if n >= socket_calypso_hw.UDP_HDR_SZ and from_peer(hw) {
                n -= socket_calypso_hw.UDP_HDR_SZ
                errno = EOK
                if n > size {
                    n = size
                    errno = EMSGSIZE
                }
                if n != 0
                    sys.memcopy(dgram + socket_calypso_hw.UDP_HDR_SZ, buf, n)
                return n
            }
            ; from someone else: dropped
        }
    }

    ; the datagram in dgram comes from hw's peer (IPv4: 4 address bytes)
    sub from_peer(ubyte hw) -> bool {
        uword port = peer_port[hw]
        if port != 0 and (dgram[ADDR_SZ] != lsb(port) or dgram[ADDR_SZ + 1] != msb(port))
            return false
        if peer_any[hw]
            return true
        ubyte base = hw * ADDR_SZ
        if dgram[ADDR_SZ - 1] != peer_addr[base + ADDR_SZ - 1]
            return false
        ubyte last = 15
        if dgram[ADDR_SZ - 1] == socket_calypso_hw.IP_V4
            last = 3
        ubyte i
        for i in 0 to last {
            if dgram[i] != peer_addr[base + i]
                return false
        }
        return true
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
