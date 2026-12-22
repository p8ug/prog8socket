;
; Socket library: driver for the WiC64, the ESP32 WiFi adapter on the C64's
; user port (firmware 2.x), also emulated by VICE (-userportdevice 23).
;
; WiC64 specifics:
;   - one TCP connection, the firmware's own (TCP_OPEN "host:port": the
;     WiC64 looks the name up), so MAX_CONNECTIONS is 1.  No UDP, no
;     listen(), no half-close
;   - each command is a request ("R", command, size, payload) and a reply
;     (status, size, data), a byte at a time over the user port: PC2 pulses
;     (a write or read of $DD01) one way, FLAG2 ($DD0D bit 4) the other.
;     The transfer routines follow the wic64-library (Henning Liebenau,
;     BSD licence): PA2 high to send, low to receive
;   - TCP_READ returns what has arrived, and cannot be asked for less: up
;     to 8192 bytes on the firmware, 240 in VICE.  What does not fit in
;     the caller's buffer goes to a receive buffer of WIC_RX bytes; more
;     than that is lost (counted in driver_stats(), "lost")
;   - the peer closed: TCP_READ fails with "TCP connection closed" once
;     the data is read (VICE: after one empty read)
;   - reading $DD0D acknowledges CIA 2's interrupts (NMIs): no RS-232
;     through the KERNAL with it
;   - VICE 3.10: a connect stops the emulator until it is done (DNS and
;     all), and after a read it reads again by itself 30 frames later if
;     no read came: data that arrives while the program reads nothing for
;     more than 0.6 seconds can be lost (polling keeps it off)
;

%import socket_base
%import socket_features

socket {
    %option ignore_unused

    str driver_name = "wic64"

    const ubyte MAX_CONNECTIONS = 1
    ; one TCP_WRITE: the firmware takes up to 64 KB in one go
    const uword MAX_SEND = 1024
    ; the receive buffer, for what one TCP_READ returns beyond the
    ; caller's buffer
    const uword WIC_RX = 1024
    const uword MAX_RECV = WIC_RX

    ; commands
    const ubyte CMD_VERSION_STRING = $00
    const ubyte CMD_GET_IP = $06
    const ubyte CMD_TCP_OPEN = $21
    const ubyte CMD_TCP_READ = $22
    const ubyte CMD_TCP_WRITE = $23
    const ubyte CMD_STATUS_MESSAGE = $2a
    const ubyte CMD_TCP_CLOSE = $2e
    ; reply status
    const ubyte ST_SUCCESS = 0
    const ubyte ST_CONNECTION = 3               ; WiFi down / no address
    const ubyte ST_NETWORK = 4                  ; TCP: closed, no connection
    const ubyte ST_TIMEOUT = $ff                ; ours: the transfer timed out

    ; how long a handshake may take, about a second each (at 1 MHz)
    const ubyte WAIT_SHORT = 2
    const ubyte WAIT_OPEN = 8                   ; the firmware gives up after 5 s
    ubyte wic_wait_secs = WAIT_SHORT

    uword wic_rx = memory("wic64_rx", WIC_RX, 0)
    uword wic_rx_pos
    uword wic_rx_len
    ubyte wic_fd = $ff                          ; the socket that has the connection

    ubyte[4] wic_header
    ubyte[3] wic_reply                          ; status, size
    ubyte wic_status                            ; of the last reply
    uword wic_size                              ; its data: still to receive
    str wic_cmd = "?" * 100
    str info_buffer = "?" * 63
    str status_buffer = "?" * 63
    str stats_buffer = "?" * 64

    ; diagnostics (driver_stats())
    uword wic_requests
    uword wic_timeouts
    uword wic_reads
    uword wic_empty                             ; reads that found nothing
    uword wic_lost                              ; bytes that did not fit

    ; ------------------------------------------------------------------
    ; API
    ; ------------------------------------------------------------------

    sub init() -> bool {
        wic_fd = $ff
        wic_rx_pos = 0
        wic_rx_len = 0
        ; no WiC64: nobody answers the first handshake
        wic_wait_secs = 1
        bool ok = request(CMD_VERSION_STRING, 0, 0)
        wic_wait_secs = WAIT_SHORT
        if not ok {
            errno = ENODEV
            return false
        }
        if wic_status != ST_SUCCESS or wic_size == 0 or wic_size > 40 {
            ; an old firmware (before 2.0) answers something else
            finish()
            errno = ENODEV
            return false
        }
        receive_string(info_buffer)
        ; the connection an earlier program left open
        if request(CMD_TCP_CLOSE, 0, 0) {
            finish()
            errno = EOK
            return true
        }
        errno = EIO
        return false
    }

    sub driver_info() -> uword {
        return info_buffer
    }

    ; the WiC64's message about the last command (ascii)
    sub driver_status() -> uword {
        status_buffer[0] = 0
        ubyte[1] upcase = [0]
        if request(CMD_STATUS_MESSAGE, &upcase, 1)
            receive_string(status_buffer)
        return status_buffer
    }

    sub driver_stats() -> uword {
        stats_buffer[0] = 0
        stat(iso:"req ", wic_requests)
        stat(iso:" rd ", wic_reads)
        stat(iso:" empty ", wic_empty)
        stat(iso:" tmo ", wic_timeouts)
        stat(iso:" lost ", wic_lost)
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
        str text = "?" * 20
        text[0] = 0
        if request(CMD_GET_IP, 0, 0) {
            if wic_status == ST_SUCCESS {
                receive_string(text)
                if parse_ip(text, ip4) {
                    errno = EOK
                    return true
                }
            } else
                finish()
        }
        errno = EIO
        return false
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
        ; a second TCP_OPEN would close the first connection
        if wic_fd != $ff {
            errno = EMFILE
            return false
        }
        void strings.copy(host, wic_cmd)
        void strings.append(wic_cmd, iso:":")
        void strings.append(wic_cmd, conv.str_uw(port))
        wic_wait_secs = WAIT_OPEN
        bool ok = request(CMD_TCP_OPEN, wic_cmd, strings.length(wic_cmd))
        wic_wait_secs = WAIT_SHORT
        if not ok {
            errno = ETIMEDOUT
            return false
        }
        finish()
        when wic_status {
            ST_SUCCESS -> {
                wic_fd = fd
                wic_rx_pos = 0
                wic_rx_len = 0
                sock_handle[fd] = 0
                sock_state[fd] = STATE_CONNECTED
                errno = EOK
                return true
            }
            ST_CONNECTION -> errno = ENETDOWN
            else -> {
                ; "Could not open connection" for a name that is not found
                ; and for a refused connection alike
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
        if sock_state[fd] != STATE_CONNECTED {
            ; also after the peer closed: no half-close
            errno = ENOTCONN
            return SOCKET_ERROR
        }
        if size > MAX_SEND
            size = MAX_SEND
        if size == 0 {
            errno = EOK
            return 0
        }
        if not request(CMD_TCP_WRITE, buf, size) {
            errno = ETIMEDOUT
            return SOCKET_ERROR
        }
        finish()
        when wic_status {
            ST_SUCCESS -> {
                errno = EOK
                return size
            }
            ST_CONNECTION -> errno = ENETDOWN
            else -> errno = ECONNRESET
        }
        return SOCKET_ERROR
    }

    ; Never waits (but one TCP_READ takes a moment).  Returns the number
    ; of bytes received, 0 when the peer closed, or SOCKET_ERROR with errno
    ; EWOULDBLOCK when there is no data yet.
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
        if wic_rx_pos == wic_rx_len {
            wic_rx_pos = 0
            wic_rx_len = 0
            wic_reads++
            if not request(CMD_TCP_READ, 0, 0) {
                errno = ETIMEDOUT
                return SOCKET_ERROR
            }
            when wic_status {
                ST_SUCCESS -> {}
                ST_NETWORK -> {
                    ; read to the end: the peer closed
                    finish()
                    sock_state[fd] = STATE_EOF
                    errno = EOK
                    return 0
                }
                ST_CONNECTION -> {
                    finish()
                    errno = ENETDOWN
                    return SOCKET_ERROR
                }
                else -> {
                    finish()
                    errno = EIO
                    return SOCKET_ERROR
                }
            }
            uword n = wic_size
            if n == 0 {
                finish()
                wic_empty++
                errno = EWOULDBLOCK
                return SOCKET_ERROR
            }
            if n <= size {
                ; all of it straight into the caller's buffer
                receive(buf, n)
                finish()
                errno = EOK
                return n
            }
            if n > WIC_RX
                n = WIC_RX
            receive(wic_rx, n)
            wic_lost += finish()
            wic_rx_len = n
        }
        uword avail = wic_rx_len - wic_rx_pos
        if size > avail
            size = avail
        sys.memcopy(wic_rx + wic_rx_pos, buf, size)
        wic_rx_pos += size
        errno = EOK
        return size
    }

    ; Close the socket.  The fd is always freed.
    sub close(ubyte fd) -> bool {
        if not valid_fd(fd)
            return false
        bool ok = true
        errno = EOK
        if fd == wic_fd {
            wic_fd = $ff
            wic_rx_pos = 0
            wic_rx_len = 0
            if request(CMD_TCP_CLOSE, 0, 0)
                finish()
            else {
                errno = EIO
                ok = false
            }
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
    ; requests
    ; ------------------------------------------------------------------

    ; Send a request and receive the reply's header: wic_status and
    ; wic_size (the reply's data, received with receive() and finish()).
    ; False when the WiC64 did not answer in time; the transfer is then
    ; over (wic_status ST_TIMEOUT).  Otherwise finish() must follow.
    sub request(ubyte cmd, uword payload, uword size) -> bool {
        wic_requests++
        wic_header[0] = $52                     ; "R": the standard protocol
        wic_header[1] = cmd
        wic_header[2] = lsb(size)
        wic_header[3] = msb(size)
        wic_begin()
        wic_out()
        if put(&wic_header, 4) and (size == 0 or put(payload, size)) and wic_in() and get(&wic_reply, 3) {
            wic_status = wic_reply[0]
            wic_size = mkword(wic_reply[2], wic_reply[1])
            return true
        }
        wic_end()
        wic_timeouts++
        wic_status = ST_TIMEOUT
        wic_size = 0
        return false
    }

    ; the next n bytes of the reply's data into buf
    sub receive(uword buf, uword n) {
        if n > wic_size
            n = wic_size
        if get(buf, n)
            wic_size -= n
        else {
            wic_timeouts++
            wic_size = 0
        }
    }

    ; the reply's data as a string (ascii, at most 62 characters)
    sub receive_string(uword buf) {
        uword n = wic_size
        if n > 62
            n = 62
        receive(buf, n)
        buf[n] = 0
        void finish()
    }

    ; end the transfer: the rest of the reply's data is read and dropped.
    ; Returns how many bytes that was.
    sub finish() -> uword {
        uword rest = wic_size
        if rest != 0
            void get(0, rest)
        wic_size = 0
        wic_end()
        return rest
    }

    ; ------------------------------------------------------------------
    ; the user port
    ; ------------------------------------------------------------------

    ; start a transfer: FLAG2 cleared, PA2 an output.  Interrupts stay
    ; on (the wic64-library turns them off), so the jiffy clock keeps
    ; going.  A program's interrupt routine that reads $DD0D (a CIA 2
    ; timer) clears FLAG2 too: it passes it on in socket.cia2_icr, which
    ; wic_wait() looks at as well.
    asmsub wic_begin() clobbers(A) {
        %asm {{
            lda  #0
            sta  p8b_socket.p8v_cia2_icr
            lda  $dd0d
            lda  $dd02
            ora  #$04
            sta  $dd02
            rts
        }}
    }

    ; to send: PA2 high (the WiC64 listens), port B an output
    asmsub wic_out() clobbers(A) {
        %asm {{
            lda  $dd00
            ora  #$04
            sta  $dd00
            lda  #$ff
            sta  $dd03
            rts
        }}
    }

    ; to receive: port B an input, PA2 low; the WiC64 confirms with a
    ; handshake, and we answer with one.  False on a timeout.
    asmsub wic_in() clobbers(A) -> bool @Pc {
        %asm {{
            lda  #0
            sta  $dd03
            lda  $dd00
            and  #$fb
            sta  $dd00
            jsr  p8s_wic_wait
            bcc  +
            lda  $dd01
            sec
+           rts
        }}
    }

    ; port B back to an input, FLAG2 cleared
    asmsub wic_end() clobbers(A) {
        %asm {{
            lda  #0
            sta  $dd03
            sta  p8b_socket.p8v_cia2_icr
            lda  $dd0d
            rts
        }}
    }

    ; Wait for the WiC64's handshake (FLAG2), about wic_wait_secs seconds
    ; at most (a loop of 20 cycles, 65536 times in 1.3 s at 1 MHz).  The
    ; flag is in $DD0D, or in socket.cia2_icr when the program's interrupt
    ; routine read $DD0D first.  The WiC64 waits for the C64 after each
    ; handshake, so there is never a second one to keep apart.  Carry
    ; clear on a timeout.  Leaves X and Y alone.
    asmsub wic_wait() clobbers(A) -> bool @Pc {
        %asm {{
            lda  $dd0d
            ora  p8b_socket.p8v_cia2_icr
            and  #$10
            bne  _ok
            lda  p8v_wic_wait_secs
            sta  P8ZP_SCRATCH_B1
            lda  #0
            sta  P8ZP_SCRATCH_W1
            sta  P8ZP_SCRATCH_W1+1
-           lda  $dd0d
            ora  p8b_socket.p8v_cia2_icr
            and  #$10
            bne  _ok
            dec  P8ZP_SCRATCH_W1
            bne  -
            dec  P8ZP_SCRATCH_W1+1
            bne  -
            dec  P8ZP_SCRATCH_B1
            bne  -
            clc
            rts
_ok         lda  #0
            sta  p8b_socket.p8v_cia2_icr
            sec
            rts
        }}
    }

    ; send n bytes (n > 0), a handshake each.  False on a timeout.
    asmsub put(uword buf @R0, uword n @R1) clobbers(A, X, Y) -> bool @Pc {
        %asm {{
            lda  cx16.r0
            sta  P8ZP_SCRATCH_W2
            lda  cx16.r0+1
            sta  P8ZP_SCRATCH_W2+1
            ldx  cx16.r1                ; X: bytes in the last page, r1H: pages
            ldy  #0
            txa
            beq  _pages
_loop       lda  (P8ZP_SCRATCH_W2),y
            sta  $dd01
            jsr  p8s_wic_wait
            bcc  _out
            iny
            bne  +
            inc  P8ZP_SCRATCH_W2+1
+           dex
            bne  _loop
_pages      lda  cx16.r1+1
            beq  _done
            dec  cx16.r1+1
            ldx  #0                     ; 256 more
            beq  _loop
_done       sec
_out        rts
        }}
    }

    ; receive n bytes into buf (n may be 0), a handshake each; buf 0:
    ; thrown away.  False on a timeout.
    asmsub get(uword buf @R0, uword n @R1) clobbers(A, X, Y) -> bool @Pc {
        %asm {{
            lda  cx16.r0
            sta  P8ZP_SCRATCH_W2
            lda  cx16.r0+1
            sta  P8ZP_SCRATCH_W2+1
            ; bit 7 set: store the bytes (buf not 0)
            lda  cx16.r0
            ora  cx16.r0+1
            beq  +
            lda  #$80
+           sta  P8ZP_SCRATCH_REG
            ldx  cx16.r1
            ldy  #0
            txa
            beq  _pages
_loop       jsr  p8s_wic_wait
            bcc  _out
            lda  $dd01
            bit  P8ZP_SCRATCH_REG
            bpl  +                      ; buf 0: drop it
            sta  (P8ZP_SCRATCH_W2),y
+           iny
            bne  +
            inc  P8ZP_SCRATCH_W2+1
+           dex
            bne  _loop
_pages      lda  cx16.r1+1
            beq  _done
            dec  cx16.r1+1
            ldx  #0
            beq  _loop
_done       sec
_out        rts
        }}
    }
}
