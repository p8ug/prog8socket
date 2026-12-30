;
; Ultimate Command Interface (UCI) driver, network target.
;
; Hardware layer for the Commodore 64 Ultimate, Ultimate 64 and
; Ultimate-II+.  Reference: uci_docs/ (Command Interface Register API v1.1,
; UCI Network Target v1.0) and the firmware source network_target.cc.
;
; Every command is one complete transaction in socket_uci_hw.command():
;   bring the interface to idle, write the command, push it, wait for the
;   reply (with a timeout that aborts the command), read the data and status
;   queues (following Data More blocks) and acknowledge.
;
; After a command returns:
;   socket_uci_hw.data          reply data, socket_uci_hw.data_len bytes (null terminated)
;   socket_uci_hw.status        reply status text, null terminated ("00,OK")
;   socket_uci_hw.status_code   the two digit status number, 0 = OK, or one of
;                     STATUS_TIMEOUT / STATUS_PROTOCOL / STATUS_NONE
;   socket_uci_hw.status_errno  the number after the ':' in the status text, or 0
;                     ("02,NO DATA: 11" -> code 2, errno 11)
;
; This module knows nothing about sockets; socket_uci.p8 builds the
; portable socket API on top of it.
;

%import strings
%import socket_features

socket_uci_hw {
    %option ignore_unused

    ; registers
    &ubyte control_reg      = $df1c     ; write
    &ubyte status_reg       = $df1c     ; read
    &ubyte cmd_data_reg     = $df1d     ; write
    &ubyte id_reg           = $df1d     ; read
    &ubyte resp_data_reg    = $df1e     ; read
    &ubyte status_data_reg  = $df1f     ; read

    ; control register bits (write only: never read-modify-write $df1c,
    ; reading it returns the status register)
    const ubyte CTL_PUSH_CMD    = $01
    const ubyte CTL_DATA_ACC    = $02
    const ubyte CTL_ABORT       = $04
    const ubyte CTL_CLR_ERR     = $08

    ; status register bits (read)
    const ubyte ST_CMD_BUSY     = $01
    const ubyte ST_DATA_ACC     = $02
    const ubyte ST_ABORT_P      = $04
    const ubyte ST_ERROR        = $08
    const ubyte ST_STATE        = $30
    const ubyte ST_STAT_AV      = $40
    const ubyte ST_DATA_AV      = $80

    ; protocol states: status_reg & ST_STATE
    const ubyte STATE_IDLE      = $00
    const ubyte STATE_BUSY      = $10
    const ubyte STATE_DATA_LAST = $20   ; bit 5 set means "a reply is ready"
    const ubyte STATE_DATA_MORE = $30

    ; targets
    const ubyte TARGET_NETWORK  = $03

    ; network target commands
    const ubyte NET_CMD_IDENTIFY            = $01
    const ubyte NET_CMD_GET_INTERFACE_COUNT = $02
    const ubyte NET_CMD_GET_NETADDR         = $04
    const ubyte NET_CMD_GET_IPADDR          = $05
    const ubyte NET_CMD_OPEN_TCP            = $07
    const ubyte NET_CMD_OPEN_UDP            = $08
    const ubyte NET_CMD_OPEN_UDP_LOCAL      = $0a   ; newer firmware only
    const ubyte NET_CMD_CLOSE_SOCKET        = $09
    const ubyte NET_CMD_READ_SOCKET         = $10
    const ubyte NET_CMD_WRITE_SOCKET        = $11
    ; listener commands: used by ultimate_lib.c, not in the upstream
    ; firmware.  Firmware without them answers with an error status.
    const ubyte NET_CMD_LISTENER_START      = $12
    const ubyte NET_CMD_LISTENER_STOP       = $13
    const ubyte NET_CMD_GET_LISTENER_STATE  = $14
    const ubyte NET_CMD_GET_LISTENER_SOCKET = $15

    ; listener states (NET_CMD_GET_LISTENER_STATE)
    const ubyte LISTENER_IDLE       = 0
    const ubyte LISTENER_LISTENING  = 1
    const ubyte LISTENER_CONNECTED  = 2
    const ubyte LISTENER_BIND_ERROR = 3
    const ubyte LISTENER_PORT_IN_USE = 4

    ; queue sizes (Command Interface v1.1)
    const uword CMD_QUEUE_SZ    = 896
    const uword DATA_QUEUE_SZ   = 896
    const uword STATUS_QUEUE_SZ = 256

    ; largest WRITE_SOCKET payload: the command queue less target, command, handle
    const uword MAX_WRITE       = CMD_QUEUE_SZ - 3
    ; largest READ_SOCKET request.  The firmware takes up to 1472 bytes
    ; (1473 is refused with status 82) and sends a reply over 892 bytes in
    ; two blocks (Data More, then Data Last).  Without BIG_READS: one reply
    ; block, the request that fits it with its 2 byte header and the margin
    ; ultimate_lib.c uses.
    const uword FIRMWARE_MAX_READ = 1472
    ; the most one reply block holds: all that older firmware reads at once
    const uword ONE_BLOCK_READ  = DATA_QUEUE_SZ - 4
    const uword MAX_READ        = if socket_features.BIG_READS FIRMWARE_MAX_READ else ONE_BLOCK_READ

    ; status codes that are not the firmware's
    const ubyte STATUS_PROTOCOL = $fd   ; interface would not take the command
    const ubyte STATUS_TIMEOUT  = $fe   ; no reply in time, command aborted
    const ubyte STATUS_NONE     = $ff   ; reply carried no status text

    ; firmware status codes, network target
    const ubyte S_OK            = 0
    const ubyte S_CLOSED        = 1     ; READ: connection closed by host
    const ubyte S_NO_DATA       = 2     ; READ: nothing queued yet (not an error)
    const ubyte S_TRUNCATED     = 4     ; READ: datagram truncated
    const ubyte S_CONNECT_ERROR = 11    ; OPEN: connect failed, errno follows
    const ubyte S_SEND_ERROR    = 12    ; WRITE / CLOSE failed, errno follows
    const ubyte S_UNKNOWN_CMD   = 21    ; command not in this firmware
    const ubyte S_INVALID       = 81    ; invalid params
    const ubyte S_OUT_OF_RANGE  = 82
    const ubyte S_NO_INTERFACE  = 83
    const ubyte S_UNRESOLVED    = 84    ; DNS lookup failed
    const ubyte S_NO_SOCKET     = 85    ; out of sockets
    const ubyte S_INTERNAL      = 86
    const ubyte S_PORT_IN_USE   = 89

    ; reply buffers.  The data buffer holds the largest READ plus its 2 byte
    ; header and a terminating 0 (896 or 1476 bytes), or with
    ; UCI_SMALL_REPLIES only the short replies (recv() reads straight into
    ; the caller's buffer, read_socket_into())
    const uword DATA_BUF_SZ     = if socket_features.UCI_SMALL_REPLIES 256 else MAX_READ + 4
    uword data      = memory("uci_data", DATA_BUF_SZ, 256)
    uword status    = memory("uci_status", STATUS_QUEUE_SZ, 256)
    uword cmdbuf    = memory("uci_cmd", 256, 256)

    uword data_len
    ubyte status_len

    ; READ_SOCKET straight into the caller's buffer: when payload_dest is set,
    ; reply bytes after the 2 byte header go there (payload_len of at most
    ; payload_room) instead of into data
    uword payload_dest
    uword payload_room
    uword payload_len
    ubyte status_code
    uword status_errno

    ; jiffies to wait for a reply before the command is aborted.  OPEN may
    ; take long (DNS, connecting to a host that does not answer).
    uword timeout   = 20 * 60

    ; diagnostic counters
    uword count_commands
    uword count_timeouts
    uword count_retries
    uword count_recoveries
    uword count_dropped     ; reply bytes that did not fit the data buffer
    uword count_more        ; Data More blocks followed (replies over one block)

    ; ------------------------------------------------------------------
    ; interface level
    ; ------------------------------------------------------------------

    ; check for the command interface and bring it to idle
    sub detect() -> bool {
        ; $C9, or $49 while an interrupt is pending
        if (id_reg & $7f) != $49
            return false
        return recover()
    }

    sub state() -> ubyte {
        return status_reg & ST_STATE
    }

    ; Bring the interface back to idle: accept a reply nobody read, abort a
    ; command still running, clear the error flag.  Returns true when idle.
    sub recover() -> bool {
        ubyte st
        repeat 8 {
            st = status_reg
            if (st & (ST_STATE | ST_ABORT_P)) == 0 {
                if (st & ST_ERROR) != 0
                    control_reg = CTL_CLR_ERR
                return true
            }
            count_recoveries++
            if (st & ST_STATE) >= STATE_DATA_LAST {
                ; a reply is waiting: accepting it also flushes the queues
                control_reg = CTL_DATA_ACC
            } else if (st & ST_ABORT_P) == 0 {
                ; command busy: ask the firmware to abort it
                control_reg = CTL_ABORT
            }
            ; the firmware polls the abort flag: give it up to half a second
            uword t0 = cbm.RDTIM16()
            while cbm.RDTIM16() - t0 < 30 {
                st = status_reg
                if (st & ST_ABORT_P) == 0 and (st & ST_STATE) != STATE_BUSY
                    break
            }
        }
        st = status_reg
        if (st & ST_ERROR) != 0
            control_reg = CTL_CLR_ERR
        return (st & (ST_STATE | ST_ABORT_P)) == 0
    }

    ; Run one command.  hdr/hlen: target, command and parameter bytes;
    ; payload/plen: more bytes sent straight after them (plen may be 0).
    ; Returns true when a reply arrived: look at status_code for the result.
    ; Returns false on a timeout or when the interface refused the command.
    sub command(uword hdr, ubyte hlen, uword payload, uword plen) -> bool {
        data_len = 0
        status_len = 0
        @(data) = 0
        @(status) = 0
        status_code = STATUS_PROTOCOL
        status_errno = 0
        count_commands++

        if (status_reg & (ST_STATE | ST_ABORT_P | ST_ERROR)) != 0 {
            if not recover()
                return false
        }

        ubyte tries = 0
        repeat {
            write_bytes(hdr, hlen)
            if plen != 0
                write_bytes(payload, plen)
            control_reg = CTL_PUSH_CMD
            if (status_reg & ST_ERROR) == 0
                break
            ; pushed while not idle: clear, recover and send it again
            control_reg = CTL_CLR_ERR
            count_retries++
            tries++
            if tries == 3
                return false
            void recover()
        }

        uword t0 = cbm.RDTIM16()
        repeat {
            ; wait for Data Last or Data More
            while (status_reg & STATE_DATA_LAST) == 0 {
                if cbm.RDTIM16() - t0 >= timeout {
                    count_timeouts++
                    void recover()
                    status_code = STATUS_TIMEOUT
                    return false
                }
            }
            read_data()
            read_status()
            if (status_reg & ST_STATE) != STATE_DATA_MORE
                break
            ; more blocks follow: accept this one and wait for the next
            count_more++
            control_reg = CTL_DATA_ACC
            t0 = cbm.RDTIM16()
        }
        control_reg = CTL_DATA_ACC
        ; the interface should be idle again almost at once
        ubyte spin = 200
        while (status_reg & ST_STATE) != STATE_IDLE and spin != 0
            spin--
        parse_status()
        return true
    }

    sub write_bytes(uword ptr, uword count) {
        if count != 0
            write_block(ptr, count)
    }

    ; append the waiting reply data to data[data_len], or with payload_dest
    ; set: the header to data and the rest to payload_dest[payload_len]
    sub read_data() {
        ubyte @shared junk
        uword endptr
        if payload_dest != 0 {
            if data_len < 2 {
                endptr = read_block(data + data_len, 2 - data_len)
                data_len = endptr - data
                @(endptr) = 0
            }
            if data_len == 2 {
                endptr = read_block(payload_dest + payload_len, payload_room - payload_len)
                payload_len = endptr - payload_dest
            }
            while (status_reg & ST_DATA_AV) != 0 {
                junk = resp_data_reg
                count_dropped++
            }
            return
        }
        endptr = read_block(data + data_len, DATA_BUF_SZ - 1 - data_len)
        ; whatever did not fit the buffer is read and dropped
        while (status_reg & ST_DATA_AV) != 0 {
            junk = resp_data_reg
            count_dropped++
        }
        @(endptr) = 0
        data_len = endptr - data
    }

    ; Write count bytes from ptr to the command data register ($df1d).
    ; count must not be 0.
    asmsub write_block(uword ptr @R0, uword count @R1) clobbers(A, X, Y) {
        %asm {{
        lda  cx16.r0L
        sta  P8ZP_SCRATCH_W1
        lda  cx16.r0H
        sta  P8ZP_SCRATCH_W1+1
        ldy  #0
        ldx  cx16.r1L           ; X counts the low byte down,
        beq  _loop              ; r1H the passes of the X loop
        inc  cx16.r1H
_loop   lda  (P8ZP_SCRATCH_W1),y
        sta  $df1d              ; command data register
        iny
        bne  +
        inc  P8ZP_SCRATCH_W1+1
+       dex
        bne  _loop
        dec  cx16.r1H
        bne  _loop
        rts
        }}
    }

    ; Read response data ($df1e) into ptr while DATA_AV (bit 7 of $df1c) is
    ; set, at most max bytes.  Returns the pointer after the last byte.
    asmsub read_block(uword ptr @R0, uword max @R1) clobbers(X) -> uword @AY {
        %asm {{
        lda  cx16.r0L
        sta  P8ZP_SCRATCH_W1
        lda  cx16.r0H
        sta  P8ZP_SCRATCH_W1+1
        ldy  #0
        ldx  cx16.r1L
        beq  +
        inc  cx16.r1H
+       lda  cx16.r1H
        beq  _done              ; max is 0
_loop   bit  $df1c              ; N = DATA_AV
        bpl  _done
        lda  $df1e              ; response data register
        sta  (P8ZP_SCRATCH_W1),y
        iny
        bne  +
        inc  P8ZP_SCRATCH_W1+1
+       dex
        bne  _loop
        dec  cx16.r1H
        bne  _loop
_done   tya                     ; return P8ZP_SCRATCH_W1 + Y
        clc
        adc  P8ZP_SCRATCH_W1
        pha
        lda  P8ZP_SCRATCH_W1+1
        adc  #0
        tay
        pla
        rts
        }}
    }

    ; append the waiting status text to status[status_len]
    sub read_status() {
        ubyte @shared junk
        while (status_reg & ST_STAT_AV) != 0 {
            if status_len < STATUS_QUEUE_SZ - 1 {
                status[status_len] = status_data_reg
                status_len++
            } else {
                junk = status_data_reg
            }
        }
        status[status_len] = 0
    }

    ; "NN,TEXT[: ERRNO]" -> status_code, status_errno
    sub parse_status() {
        status_code = STATUS_NONE
        status_errno = 0
        if status_len < 2
            return
        ubyte d0 = status[0] - '0'
        ubyte d1 = status[1] - '0'
        if d0 > 9 or d1 > 9
            return
        status_code = d0 * 10 + d1
        ubyte i = 2
        while i < status_len and status[i] != ':'
            i++
        i++
        while i < status_len and status[i] == ' '
            i++
        while i < status_len {
            ubyte d = status[i] - '0'
            if d > 9
                break
            status_errno = status_errno * 10 + d
            i++
        }
    }

    ; ------------------------------------------------------------------
    ; network target commands
    ; ------------------------------------------------------------------

    ; network command with no or one parameter byte, true if status is OK
    sub net_simple(ubyte cmd, ubyte arg, ubyte length) -> bool {
        cmdbuf[0] = TARGET_NETWORK
        cmdbuf[1] = cmd
        cmdbuf[2] = arg
        return command(cmdbuf, length, 0, 0) and status_code == S_OK
    }

    ; identification string ("ULTIMATE-II NETWORK INTERFACE V1.0"), or 0
    sub identify() -> uword {
        if net_simple(NET_CMD_IDENTIFY, 0, 2)
            return data
        return 0
    }

    sub interface_count() -> ubyte {
        if net_simple(NET_CMD_GET_INTERFACE_COUNT, 0, 2) and data_len != 0
            return data[0]
        return 0
    }

    ; data[0..3] = ip, data[4..7] = netmask, data[8..11] = gateway
    sub get_ipaddr(ubyte iface) -> bool {
        return net_simple(NET_CMD_GET_IPADDR, iface, 3) and data_len >= 12
    }

    ; data[0..5] = MAC address
    sub get_netaddr(ubyte iface) -> bool {
        return net_simple(NET_CMD_GET_NETADDR, iface, 3) and data_len >= 6
    }

    ; OPEN_TCP or OPEN_UDP.  On success the socket handle is in data[0].
    sub open_socket(ubyte cmd, uword host, uword port) -> bool {
        ubyte length = strings.length(host)
        if length > 250 {
            status_code = S_INVALID
            return false
        }
        cmdbuf[0] = TARGET_NETWORK
        cmdbuf[1] = cmd
        cmdbuf[2] = lsb(port)
        cmdbuf[3] = msb(port)
        sys.memcopy(host, cmdbuf + 4, length + 1)
        return command(cmdbuf, length + 5, 0, 0) and status_code == S_OK and data_len != 0
    }

    ; OPEN_UDP_LOCAL: a UDP socket on local port lport.  Handle in data[0],
    ; the bound port in data[1..2].  Firmware without the command answers
    ; S_UNKNOWN_CMD.
    sub open_udp_local(uword host, uword port, uword lport) -> bool {
        ubyte length = strings.length(host)
        if length > 248 {
            status_code = S_INVALID
            return false
        }
        cmdbuf[0] = TARGET_NETWORK
        cmdbuf[1] = NET_CMD_OPEN_UDP_LOCAL
        cmdbuf[2] = lsb(port)
        cmdbuf[3] = msb(port)
        cmdbuf[4] = lsb(lport)
        cmdbuf[5] = msb(lport)
        sys.memcopy(host, cmdbuf + 6, length + 1)
        return command(cmdbuf, length + 7, 0, 0) and status_code == S_OK and data_len != 0
    }

    sub close_socket(ubyte handle) -> bool {
        return net_simple(NET_CMD_CLOSE_SOCKET, handle, 3)
    }

    ; READ_SOCKET of up to length bytes (at most DATA_BUF_SZ - 4) into data.
    ; Returns the length header: the number of bytes at data+2, or $ffff
    ; when nothing came (look at status_code: S_NO_DATA, S_CLOSED...)
    sub read_socket(ubyte handle, uword length) -> uword {
        if length > DATA_BUF_SZ - 4
            length = DATA_BUF_SZ - 4
        cmdbuf[0] = TARGET_NETWORK
        cmdbuf[1] = NET_CMD_READ_SOCKET
        cmdbuf[2] = handle
        cmdbuf[3] = lsb(length)
        cmdbuf[4] = msb(length)
        if not command(cmdbuf, 5, 0, 0) or data_len < 2
            return $ffff
        uword n = mkword(data[1], data[0])
        ; never report more than actually arrived
        if n != $ffff and n > data_len - 2
            n = data_len - 2
        return n
    }

    ; READ_SOCKET of up to length bytes straight into dest.  Returns the
    ; number of bytes stored at dest, or $ffff when nothing came (look at
    ; status_code: S_NO_DATA, S_CLOSED...).
    sub read_socket_into(ubyte handle, uword dest, uword length) -> uword {
        cmdbuf[0] = TARGET_NETWORK
        cmdbuf[1] = NET_CMD_READ_SOCKET
        cmdbuf[2] = handle
        cmdbuf[3] = lsb(length)
        cmdbuf[4] = msb(length)
        payload_dest = dest
        payload_room = length
        payload_len = 0
        bool ok = command(cmdbuf, 5, 0, 0)
        payload_dest = 0
        if not ok or data_len < 2
            return $ffff
        uword n = mkword(data[1], data[0])
        ; never report more than actually arrived
        if n != $ffff and n > payload_len
            n = payload_len
        return n
    }

    ; WRITE_SOCKET of up to MAX_WRITE bytes.  Returns the number of bytes
    ; sent, or $ffff on failure (look at status_code / status_errno).
    sub write_socket(ubyte handle, uword buffer, uword length) -> uword {
        cmdbuf[0] = TARGET_NETWORK
        cmdbuf[1] = NET_CMD_WRITE_SOCKET
        cmdbuf[2] = handle
        if not command(cmdbuf, 3, buffer, length) or data_len < 2
            return $ffff
        if status_code != S_OK
            return $ffff
        return mkword(data[1], data[0])
    }

    ; --- listener (only on firmware that has these commands) ---

    sub listener_start(uword port) -> bool {
        cmdbuf[0] = TARGET_NETWORK
        cmdbuf[1] = NET_CMD_LISTENER_START
        cmdbuf[2] = lsb(port)
        cmdbuf[3] = msb(port)
        return command(cmdbuf, 4, 0, 0) and status_code == S_OK
    }

    sub listener_stop() -> bool {
        return net_simple(NET_CMD_LISTENER_STOP, 0, 2)
    }

    ; LISTENER_* state, or $ff when the command failed
    sub listener_state() -> ubyte {
        if net_simple(NET_CMD_GET_LISTENER_STATE, 0, 2) and data_len != 0
            return data[0]
        return $ff
    }

    ; handle of the accepted connection, or $ff
    sub listener_socket() -> ubyte {
        if net_simple(NET_CMD_GET_LISTENER_SOCKET, 0, 2) and data_len != 0
            return data[0]
        return $ff
    }
}
