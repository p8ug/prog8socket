;
; Socket library: driver for Meatloaf's network device on the IEC bus
; (FujiNet's "N:" device), through the KERNAL's serial bus calls.
;
; Meatloaf specifics (lib/device/iec/network.cpp of the firmware):
;   - one IEC device, 16, whose secondary addresses 2-14 are the
;     connections: OPEN lfn,16,ch,"tcp://host:port" connects (a host name
;     is looked up by the device), CLOSE closes.  The data goes through
;     the channel itself: CHKOUT and CHROUT to send, CHKIN and CHRIN to
;     read.  This driver uses channels 2 to 1 + MAX_CONNECTIONS
;   - the commands go to channel 15 as text: "statusb,<ch>", then the
;     status of that channel is read back from channel 15 as 4 bytes:
;     bytes waiting (low byte first), connected, error (1: none, 136:
;     end of file)
;   - a read gets what is waiting, its last byte with EOI; with nothing
;     waiting the device times out at once (one byte, $47, ST $42).  The
;     count in the status is no good for reading: the device's IEC layer
;     reads 2 bytes ahead into a buffer of its own, which the count leaves
;     out, so a driver that reads only the count leaves them behind.  So
;     recv() reads until EOI, and asks for the status only when nothing
;     came (to tell the end of the connection from no data yet)
;   - a connect that fails leaves the channel without a protocol: its
;     status is then one byte with ST $42.  The device replaces the reason
;     with "file not found", so a refused connect and a name that is not
;     found look the same: ECONNREFUSED for a dotted address, EHOSTUNREACH
;     for a name (as the WiC64 driver does)
;   - the connect happens during the OPEN and holds the bus until it is
;     done.  No UDP, no listen(), no half-close here (the device has
;     "udp://" and a TCP server, not used yet)
;   - the URL and the commands are PETSCII: the device converts them
;   - the KERNAL's serial routines wait by reading CIA 1's interrupt
;     register, which drops the timer's interrupt: with one request after
;     another only a quarter of them arrived, up to 0.3 s apart, and keys
;     typed then were lost.  So recv() asks the device only when there may
;     be something (ready()): the device pulls SRQ, CIA 1's FLAG, every
;     10 ms while data waits (look() reads the flag, and irq(), before
;     the program's interrupt routine, notes one that the interrupt would
;     take away).  SRQ is not all: the device is asked anyway every
;     ASK_CLOSED jiffies, as SRQ does not tell of a close, and every
;     ASK_EVERY while SRQ was never seen or irq() does not run.  And
;     within a transfer tick() does the interrupt that did not come
;   - the device keeps its channels across programs: init() closes this
;     driver's channels, in case a program before left them open
;

%import socket_base
%import socket_features

socket {
    %option ignore_unused

    str driver_name = "meatloaf"

    const ubyte DEVICE = 16
    const ubyte CMD_CHANNEL = 15
    const ubyte FIRST_CHANNEL = 2
    ; the KERNAL's logical files: the command channel's, then one per
    ; connection (out of the way of the program's own)
    const ubyte LFN_CMD = 100
    const ubyte LFN_FIRST = 101

    const ubyte MAX_CONNECTIONS = 4
    ; one CHKOUT ... CLRCHN: the device passes each piece on as it comes
    const uword MAX_SEND = 1024
    ; one CHKIN ... CLRCHN, straight into the caller's buffer
    const uword MAX_RECV = 1024

    ; the device's error codes (NETWORK_ERROR_*)
    const ubyte ML_OK = 1
    const ubyte ML_EOF = 136
    const ubyte ML_RESET = 204
    const ubyte ML_NOT_CONNECTED = 207

    ; KERNAL status (ST)
    const ubyte ST_TIMEOUT_READ = $02
    const ubyte ST_EOI = $40
    const ubyte ST_NO_DEVICE = $80

    bool[MAX_CONNECTIONS] ch_used
    uword[MAX_CONNECTIONS] ch_avail             ; bytes waiting, as last seen
    ubyte[MAX_CONNECTIONS] ch_fd

    ; the last status read (status())
    ubyte[4] st_bytes
    ubyte st_count
    ubyte st_kernal
    bool st_valid                               ; 4 bytes: the channel has a protocol
    bool ml_open                                ; the command channel is open

    str ml_cmd = "?" * 16
    str ml_url = "?" * 100
    str info_buffer = "meatloaf iec 16"
    str status_buffer = "?" * 63
    str stats_buffer = "?" * 64

    ; when to ask the device (ready()); times are socket_clock's
    bool[MAX_CONNECTIONS] ch_more               ; ask at once
    uword[MAX_CONNECTIONS] ch_empty             ; when a recv() last got nothing
    uword[MAX_CONNECTIONS] ch_seen              ; when it was last known to be connected
    ubyte @shared srq                           ; SRQ since the last look, not 0
    bool srq_works                              ; there was one: the line is connected
    const ubyte ASK_EVERY = 6                   ; jiffies, while SRQ was never seen
    const ubyte ASK_CLOSED = 30                 ; with it: SRQ does not tell of a close

    bool @shared hooked
    ubyte @shared irq_ran                       ; irq() ran since the last look, not 0
    uword irq_seen                              ; when that was last so
    ubyte @shared irq_at                        ; the last interrupt, CIA 2's timer B

    ; diagnostics (driver_stats())
    uword ml_status_calls
    uword ml_reads
    uword ml_empty                              ; recv() that found nothing
    uword ml_bus_errors                         ; ST said time out or no device

    ; ------------------------------------------------------------------
    ; API
    ; ------------------------------------------------------------------

    sub init() -> bool {
        ; the KERNAL's clock stops during the bus's handshakes
        socket_clock.use_cia()
        close_cmd()
        cbm.SETNAM(0, 0)
        cbm.SETLFS(LFN_CMD, DEVICE, CMD_CHANNEL)
        void cbm.OPEN()
        ml_open = true
        ; a command that goes on the bus: nobody there sets ST $80
        if not command(iso:"statusb,", FIRST_CHANNEL) {
            close_cmd()
            errno = ENODEV
            return false
        }
        read_status()
        ; what a program before left open
        ubyte c
        for c in 0 to MAX_CONNECTIONS - 1 {
            ch_used[c] = false
            ch_avail[c] = 0
            close_channel(c)
        }
        errno = EOK
        return true
    }

    sub driver_info() -> uword {
        return info_buffer
    }

    ; the last status the device gave: its 4 bytes, and the KERNAL's ST
    sub driver_status() -> uword {
        status_buffer[0] = 0
        ubyte i
        for i in 0 to st_count - 1 {
            if i != 0
                void strings.append(status_buffer, iso:" ")
            void strings.append(status_buffer, conv.str_ub(st_bytes[i]))
        }
        void strings.append(status_buffer, iso:" st $")
        void strings.append(status_buffer, conv.str_ubhex(st_kernal))
        return status_buffer
    }

    sub driver_stats() -> uword {
        stats_buffer[0] = 0
        stat(iso:"stat ", ml_status_calls)
        stat(iso:" rd ", ml_reads)
        stat(iso:" empty ", ml_empty)
        stat(iso:" bus ", ml_bus_errors)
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
        errno = EOPNOTSUPP
        return false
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
        if not ml_open {
            errno = ENODEV
            return false
        }
        ubyte c = free_channel()
        if c == $ff {
            errno = EMFILE
            return false
        }
        hook()
        defer unhook()                          ; (when it did not connect)
        ; "tcp://host:port" in PETSCII
        void strings.copy("tcp://", ml_url)
        ubyte n = strings.length(ml_url)
        uword h = host
        while @(h) != 0 and n < len(ml_url) - 8 {
            ml_url[n] = ascii2pet(@(h))
            h++
            n++
        }
        ml_url[n] = 0
        void strings.append(ml_url, ":")
        void strings.append(ml_url, conv.str_uw(port))
        cbm.SETNAM(strings.length(ml_url), ml_url)
        cbm.SETLFS(LFN_FIRST + c, DEVICE, FIRST_CHANNEL + c)
        void cbm.OPEN()
        if_cs {
            ; the KERNAL's file table is full, or the logical file is taken
            errno = EMFILE
            return false
        }
        if cbm.READST() & ST_NO_DEVICE != 0 {
            ml_bus_errors++
            cbm.CLOSE(LFN_FIRST + c)
            errno = ENODEV
            return false
        }
        if not status(c) {
            cbm.CLOSE(LFN_FIRST + c)
            errno = EIO
            return false
        }
        if not st_valid or st_bytes[2] == 0 {
            ; no connection: no protocol on the channel
            cbm.CLOSE(LFN_FIRST + c)
            if dotted(host)
                errno = ECONNREFUSED
            else
                errno = EHOSTUNREACH
            return false
        }
        ch_used[c] = true
        ch_fd[c] = fd
        ch_more[c] = true
        ch_seen[c] = socket_clock.jiffies()
        sock_handle[fd] = c
        sock_state[fd] = STATE_CONNECTED
        errno = EOK
        return true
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
        ubyte c = sock_handle[fd]
        ; the device takes the bytes even when the connection is gone, so
        ; ask first, when that was not just seen
        if socket_clock.jiffies() - ch_seen[c] >= ASK_CLOSED {
            if not status(c) {
                errno = EIO
                return SOCKET_ERROR
            }
            if not st_valid or st_bytes[2] == 0 {
                if st_valid and st_bytes[3] == ML_RESET
                    errno = ECONNRESET
                else
                    errno = ENOTCONN
                return SOCKET_ERROR
            }
            ch_seen[c] = socket_clock.jiffies()
        }
        cbm.CLEARST()
        void cbm.CHKOUT(LFN_FIRST + c)
        if cbm.READST() & ST_NO_DEVICE != 0 {
            cbm.CLRCHN()
            ml_bus_errors++
            errno = EIO
            return SOCKET_ERROR
        }
        put(buf, size)
        cbm.CLRCHN()
        errno = EOK
        return size
    }

    ; Never waits (but asking the device takes a moment: ready()).  Returns the
    ; number of bytes received, 0 when the peer closed, or SOCKET_ERROR
    ; with errno EWOULDBLOCK when there is no data yet.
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
        ubyte c = sock_handle[fd]
        if not ready(c) {
            errno = EWOULDBLOCK
            return SOCKET_ERROR
        }
        if size > MAX_RECV
            size = MAX_RECV
        ml_reads++
        cbm.CLEARST()
        void cbm.CHKIN(LFN_FIRST + c)
        uword got = get(buf, size)
        cbm.CLRCHN()
        if got != 0 {
            ; (all of it, up to EOI: SRQ comes when there is more)
            ch_more[c] = got == size or not srq_works
            ch_seen[c] = socket_clock.jiffies()
            errno = EOK
            return got
        }
        ch_more[c] = false
        ; nothing came: the end, or no data yet?
        if not status(c) {
            errno = EIO
            return SOCKET_ERROR
        }
        if st_valid and ch_avail[c] != 0 {
            ; it came in meanwhile
            ch_more[c] = true
            errno = EWOULDBLOCK
            return SOCKET_ERROR
        }
        if not st_valid or st_bytes[2] == 0 or st_bytes[3] == ML_EOF {
            ; read to the end: the peer closed
            sock_state[fd] = STATE_EOF
            errno = EOK
            return 0
        }
        ml_empty++
        ch_empty[c] = socket_clock.jiffies()
        ch_seen[c] = ch_empty[c]
        errno = EWOULDBLOCK
        return SOCKET_ERROR
    }

    ; Close the socket.  The fd is always freed.
    sub close(ubyte fd) -> bool {
        if not valid_fd(fd)
            return false
        errno = EOK
        if sock_state[fd] == STATE_CONNECTED or sock_state[fd] == STATE_EOF {
            ubyte c = sock_handle[fd]
            if c < MAX_CONNECTIONS and ch_used[c] and ch_fd[c] == fd {
                cbm.CLOSE(LFN_FIRST + c)
                ch_used[c] = false
                ch_avail[c] = 0
                unhook()
            }
        }
        free_fd(fd)
        return true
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
    ; the interrupt
    ; ------------------------------------------------------------------

    ; may there be something on channel c?  Asking keeps the bus, and the
    ; interrupts, busy for some 30 ms
    sub ready(ubyte c) -> bool {
        look()
        if srq != 0 {
            srq = 0
            srq_works = true
            ubyte i
            for i in 0 to MAX_CONNECTIONS - 1
                ch_more[i] = true               ; (it does not say which)
        }
        if ch_more[c]
            return true
        uword now = socket_clock.jiffies()
        if irq_ran != 0 {
            irq_ran = 0
            irq_seen = now
        }
        ; SRQ is believed only while irq() runs: a program that took the
        ; vector away gets the faster asking back
        if srq_works and now - irq_seen < ASK_CLOSED
            return now - ch_empty[c] >= ASK_CLOSED
        return now - ch_empty[c] >= ASK_EVERY
    }

    ; irq() before the interrupt routine that is there, while there is a
    ; connection.  A program that sets the vector after that takes it away:
    ; then ready() asks every ASK_CLOSED or ASK_EVERY, and tick() goes on
    sub hook() {
        if hooked
            return
        hooked = true
        srq = 0
        sys.set_irqd()
        %asm {{
            lda  cbm.CINV
            sta  p8b_socket_meatloaf_irq.p8s_irq._next+1
            lda  cbm.CINV+1
            sta  p8b_socket_meatloaf_irq.p8s_irq._next+2
            lda  #<p8b_socket_meatloaf_irq.p8s_irq
            sta  cbm.CINV
            lda  #>p8b_socket_meatloaf_irq.p8s_irq
            sta  cbm.CINV+1
            lda  $dd06
            sta  p8v_irq_at
        }}
        sys.clear_irqd()
    }

    sub unhook() {
        if not hooked
            return
        ubyte c
        for c in 0 to MAX_CONNECTIONS - 1 {
            if ch_used[c]
                return
        }
        %asm {{
            sei
            lda  cbm.CINV
            cmp  #<p8b_socket_meatloaf_irq.p8s_irq
            bne  +
            lda  cbm.CINV+1
            cmp  #>p8b_socket_meatloaf_irq.p8s_irq
            bne  +
            lda  p8b_socket_meatloaf_irq.p8s_irq._next+1
            sta  cbm.CINV
            lda  p8b_socket_meatloaf_irq.p8s_irq._next+2
            sta  cbm.CINV+1
            lda  #0
            sta  p8v_hooked
+           cli
        }}
    }

    ; between two bytes: when no interrupt has come for two jiffies, what it
    ; does is done here, as if it had
    asmsub tick() clobbers(A,X,Y) {
        %asm {{
            lda  p8v_hooked
            beq  _done
            lda  p8v_irq_at
            sec
            sbc  $dd06                          ; (it counts down)
            cmp  #2
            bcc  _done
            jmp  p8s_fire
_done       rts
        }}
    }

    ; SRQ now, without waiting for the next interrupt to note it: CIA 1's
    ; interrupt register is read here (and what it held ORed into
    ; cia1_icr).  That takes the timer's interrupt away when it was just
    ; due and turned on, so then its routine is run from here
    asmsub look() clobbers(A,X,Y) {
        %asm {{
            lda  p8v_hooked
            beq  _done
            php
            sei
            lda  $dc0d
            plp
            tax
            ora  p8v_cia1_icr
            sta  p8v_cia1_icr
            txa
            and  #$10
            beq  +
            sta  p8v_srq
+           txa                                 ; the timer's, and it was on (bit 7:
            and  #$81                           ; one that is on; Prog8's raster
            cmp  #$81                           ; interrupt turns the timer's off)
            bne  _done
            jmp  p8s_fire
_done       rts
        }}
    }

    ; the interrupt's routine, as if the interrupt had come
    asmsub fire() clobbers(A,X,Y) {
        %asm {{
            lda  $dd06
            sta  p8v_irq_at
            lda  #>_done
            pha
            lda  #<_done
            pha
            php
            sei
            pha
            pha
            pha
            jmp  (cbm.CINV)                     ; its rti comes back to _done
_done       rts
        }}
    }

    ; ------------------------------------------------------------------
    ; the device
    ; ------------------------------------------------------------------

    sub free_channel() -> ubyte {
        ubyte c
        for c in 0 to MAX_CONNECTIONS - 1 {
            if not ch_used[c]
                return c
        }
        return $ff
    }

    sub close_cmd() {
        if ml_open
            cbm.CLOSE(LFN_CMD)
        ml_open = false
    }

    ; close channel c on the device, whether or not it is open: an OPEN
    ; without a name does not go on the bus, the CLOSE does
    sub close_channel(ubyte c) {
        cbm.SETNAM(0, 0)
        cbm.SETLFS(LFN_FIRST + c, DEVICE, FIRST_CHANNEL + c)
        void cbm.OPEN()
        cbm.CLOSE(LFN_FIRST + c)
    }

    ; "<text><channel>" to the command channel; false when the device did
    ; not answer
    sub command(uword text, ubyte channel) -> bool {
        void strings.copy(text, ml_cmd)
        void strings.append(ml_cmd, conv.str_ub(channel))
        cbm.CLEARST()
        void cbm.CHKOUT(LFN_CMD)
        uword p = ml_cmd
        while @(p) != 0 {
            cbm.CHROUT(ascii2pet(@(p)))
            tick()
            p++
        }
        cbm.CLRCHN()
        if cbm.READST() & ST_NO_DEVICE != 0 {
            ml_bus_errors++
            return false
        }
        return true
    }

    ; read the status the last "statusb" asked for: up to 4 bytes
    sub read_status() {
        cbm.CLEARST()
        void cbm.CHKIN(LFN_CMD)
        st_count = 0
        repeat 4 {
            st_bytes[st_count] = cbm.CHRIN()
            st_count++
            st_kernal = cbm.READST()
            tick()
            if st_kernal != 0
                break
        }
        cbm.CLRCHN()
        ; 4 bytes, the last with EOI
        st_valid = st_count == 4 and st_kernal & (ST_TIMEOUT_READ | ST_NO_DEVICE) == 0
    }

    ; the status of channel c: st_bytes, and ch_avail[c].  False when the
    ; device did not answer.
    sub status(ubyte c) -> bool {
        ml_status_calls++
        ; a short answer is either a channel with no protocol, which
        ; answers the same again, or a reply cut short on a busy bus: ask
        ; again before believing it
        repeat 3 {
            if not command(iso:"statusb,", FIRST_CHANNEL + c)
                return false
            read_status()
            if st_kernal & ST_NO_DEVICE != 0 {
                ml_bus_errors++
                return false
            }
            if st_valid
                break
        }
        if st_valid
            ch_avail[c] = mkword(st_bytes[1], st_bytes[0])
        else
            ch_avail[c] = 0
        return true
    }

    ; CHROUT n bytes from buf (to the channel CHKOUT chose)
    sub put(uword buf, uword n) {
        repeat n {
            cbm.CHROUT(@(buf))
            if lsb(buf) & 15 == 0               ; (16 bytes take some 5 ms)
                tick()
            buf++
        }
    }

    ; CHRIN up to n bytes into buf (from the channel CHKIN chose), up to
    ; the byte with EOI (the last one waiting).  A time out means no byte.
    ; Returns how many it read.
    sub get(uword buf, uword n) -> uword {
        uword got = 0
        repeat n {
            @(buf) = cbm.CHRIN()
            ubyte st = cbm.READST()
            if lsb(buf) & 15 == 0               ; (16 bytes take some 5 ms)
                tick()
            if st & (ST_TIMEOUT_READ | ST_NO_DEVICE) != 0
                return got
            buf++
            got++
            if st & ST_EOI != 0
                return got
        }
        return got
    }
}

; the driver's routine at CINV (socket.hook()), in a block of its own: it
; must stay in main memory, so put socket in an overlay if need be, never
; this block.  It notes SRQ (CIA 1's FLAG) before the interrupt's own read
; of $DC0D takes it away, ORs what it read into socket.cia1_icr for the
; program's routine, and goes on to the routine that was there
socket_meatloaf_irq {
    %option ignore_unused

    asmsub irq() {
        %asm {{
            lda  $dc0d
            tax
            ora  p8b_socket.p8v_cia1_icr
            sta  p8b_socket.p8v_cia1_icr
            txa
            and  #$10
            beq  +
            sta  p8b_socket.p8v_srq
+           lda  $dd06
            sta  p8b_socket.p8v_irq_at
            lda  #1
            sta  p8b_socket.p8v_irq_ran
_next       jmp  $ffff
        }}
    }
}
