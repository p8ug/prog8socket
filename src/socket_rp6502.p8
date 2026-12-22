;
; Socket library: driver for the Picocomputer 6502 (RP6502) with Wi-Fi (a
; Pi Pico 2 W as its RIA).  p8c (p8p8) only: prog8c has no rp6502 target.
;
; The machine has no sockets as such: it has modems ("Modem Emulation" in
; the machine's manual) that dial a host in place of a telephone number,
; opened as the file "AT:".  Each connection is one modem:
;   - up to 4 at a time (MAX_CONNECTIONS), listeners included; TCP only
;     (SOCK_DGRAM: EOPNOTSUPP), no half-close, no own address
;   - the modem is set to plain TCP (\N0), no echo (E0), results in words
;     (V1) without the speed (X0), and no escape characters (S2=255: every
;     byte is data); ATDhost:port connects, and the modem looks the name up
;     (a name that is not found and a refused connection both give NO
;     CARRIER: a name gets EHOSTUNREACH, an address ECONNREFUSED)
;   - listen(): a modem with AT\Lport (the manual's AT\L=port gives
;     ERROR: the firmware reads the digits right after \L).  When a call
;     comes the firmware rings the first listening modem on hook (RING),
;     and drops the call when there is none.  The listening modem answers
;     by itself (S0=1): until a call is answered the firmware's TCP stack
;     throws away what the caller sends, so the sooner the better (with
;     ATA from accept(), 3 calls in 10 that spoke first lost their first
;     line).  accept() takes the answered call (CONNECT): the modem becomes
;     the new socket's, and a new modem listens in its place (when one is
;     free: until then calls are refused).  The telnet
;     console's port cannot be listened on (EADDRINUSE)
;   - the Wi-Fi itself is set up in the machine's monitor (SET SSID, SET
;     PASS); the emulator has no network: init() gives ENODEV there
;
; How the peer's close is seen: the modem has no call for its state, only
; the data.  When the peer closes, the firmware waits until every byte
; that came has been read, then the next read gives the words
; "\r\nNO CARRIER\r\n" and nothing else (modem_std_read: a read that gets
; data ends there, and the words come only from a read that found none
; left).  So the driver reads at least 14 bytes at a time, one RIA call
; per read, and a read of exactly those 14 bytes is the close.  A peer
; that sends just those bytes, and they arrive alone, would be taken for
; gone.  A recv() of fewer than 14 bytes goes through a small buffer of
; the driver's (STASH bytes per connection).
;
; After the close the modem is back in command mode, where what is
; written would be taken for commands: send() writes only while the
; connection is up (until the words are read the modem takes no bytes,
; and send() reads to see whether they came).
;
; The clock of the waits is the RIA's frame counter (socket_clock), which
; counts only with a VGA module.
;

%import socket_base
%import socket_features
%import diskio

socket {
    %option ignore_unused

    str driver_name = "rp6502"

    const ubyte MAX_CONNECTIONS = 4
    ; one RIA call moves at most 512 bytes (its stack)
    const uword MAX_SEND = 512
    const uword MAX_RECV = 512

    const ubyte CLOSE_LEN = 14
    ubyte[CLOSE_LEN] rp_closing = [13, 10, iso:'N', iso:'O', iso:' ', iso:'C', iso:'A', iso:'R',
                                   iso:'R', iso:'I', iso:'E', iso:'R', 13, 10]
    ; for a recv() of fewer than CLOSE_LEN bytes
    const ubyte STASH = 64
    uword rp_stash = memory("rp6502_stash", MAX_CONNECTIONS * STASH, 0)

    ubyte[MAX_CONNECTIONS] rp_file              ; the modem's descriptor, $ff: slot free
    ubyte[MAX_CONNECTIONS] rp_have              ; bytes in the stash
    ubyte[MAX_CONNECTIONS] rp_at                ; the next one to give
    bool[MAX_CONNECTIONS] rp_closed             ; the peer closed (NO CARRIER read)
    ubyte[MAX_CONNECTIONS] rp_first             ; a listener: first letter of the result line so far
    bool[MAX_CONNECTIONS] rp_ready              ; a listener: a call answered, not taken by accept() yet

    ; the modem's settings, as the first command of its file name
    str rp_modem = iso:"AT:E0V1X0\\N0S2=255S0=0"
    ubyte[80] rp_cmd
    ubyte[40] rp_line                           ; the modem's last result line
    str info_buffer = "?" * 40
    str stats_buffer = "?" * 64

    ; diagnostics (driver_stats())
    uword rp_reads                              ; RIA reads that gave data
    uword rp_stashed                            ; of them into the stash
    uword rp_full                               ; sends that took nothing
    uword rp_short                              ; sends that took part

    sub init() -> bool {
        ubyte s
        for s in 0 to MAX_CONNECTIONS - 1
            rp_file[s] = $ff
        ; is there a radio at all?
        ubyte f = diskio.open(iso:"AT:", diskio.O_RDWR)
        if f == diskio.NONE {
            errno = ENODEV
            return false
        }
        diskio.close(f)
        void strings.copy(iso:"rp6502 modem, 4 connections", info_buffer)
        errno = EOK
        return true
    }

    sub driver_info() -> uword {
        return info_buffer
    }

    ; the modem's last result line (ascii)
    sub driver_status() -> uword {
        return &rp_line
    }

    sub driver_stats() -> uword {
        stats_buffer[0] = 0
        stat(iso:"rd ", rp_reads)
        stat(iso:" st ", rp_stashed)
        stat(iso:" full ", rp_full)
        stat(iso:" short ", rp_short)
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
        ubyte slot = free_slot()
        if slot == $ff {
            errno = EMFILE
            return false
        }
        ubyte f = open_modem()
        if f == $ff
            return false
        void strings.copy(iso:"ATD", rp_cmd)
        void strings.append(rp_cmd, host)
        void strings.append(rp_cmd, iso:":")
        void strings.append(rp_cmd, conv.str_uw(port))
        void strings.append(rp_cmd, iso:"\r")
        ubyte n = strings.length(rp_cmd)
        if write_once(f, rp_cmd, n) != n {
            diskio.close(f)
            errno = EIO
            return false
        }
        when result(f, timeout) {
            iso:'C' -> {
                rp_file[slot] = f
                rp_have[slot] = 0
                rp_at[slot] = 0
                rp_closed[slot] = false
                sock_handle[fd] = slot
                sock_state[fd] = STATE_CONNECTED
                errno = EOK
                return true
            }
            0 -> errno = ETIMEDOUT
            iso:'N' -> {
                ; NO CARRIER both for a name that is not found and for a
                ; refused connection
                if dotted(host)
                    errno = ECONNREFUSED
                else
                    errno = EHOSTUNREACH
            }
            else -> errno = ECONNREFUSED
        }
        diskio.close(f)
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

    ; send up to MAX_SEND bytes: the number the modem took (0: none now),
    ; or SOCKET_ERROR
    sub send(ubyte fd, uword buf, uword size) -> uword {
        ; the clock's 8-bit frame count, counted on (it wraps every 255
        ; frames: a program that times a long transfer reads it only at
        ; its ends)
        void socket_clock.jiffies()
        if not valid_fd(fd)
            return SOCKET_ERROR
        if sock_state[fd] != STATE_CONNECTED or rp_closed[sock_handle[fd]] {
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
        ubyte slot = sock_handle[fd]
        word put = write_once(rp_file[slot], buf, size)
        if put < 0 {
            errno = EIO
            return SOCKET_ERROR
        }
        if put == 0 {
            rp_full++
            ; the modem takes nothing once the peer has closed, until the
            ; closing words are read: look for them (when nothing waits
            ; unread in the stash)
            if rp_have[slot] == rp_at[slot] {
                fill(slot)
                if rp_closed[slot] {
                    errno = ECONNRESET
                    return SOCKET_ERROR
                }
            }
            errno = EOK
            return 0
        }
        if (put as uword) < size
            rp_short++
        errno = EOK
        return put as uword
    }

    ; Never waits.  Returns the number of bytes received, 0 when the peer
    ; closed, or SOCKET_ERROR with errno EWOULDBLOCK when there is no data
    ; yet.
    sub recv(ubyte fd, uword buf, uword size) -> uword {
        ; the clock's 8-bit frame count, counted on (it wraps every 255
        ; frames: a program that times a long transfer reads it only at
        ; its ends)
        void socket_clock.jiffies()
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
        uword n
        if rp_have[slot] == rp_at[slot] and not rp_closed[slot] {
            if size >= CLOSE_LEN {
                ; straight into the caller's buffer
                word got = read_once(rp_file[slot], buf, size)
                if got > 0 {
                    rp_reads++
                    if not is_closing(buf, got as uword) {
                        errno = EOK
                        return got as uword
                    }
                    rp_closed[slot] = true
                }
            } else
                fill(slot)
        }
        if rp_have[slot] != rp_at[slot] {
            uword stash = rp_stash + (slot as uword) * STASH
            n = 0
            while n < size and rp_at[slot] != rp_have[slot] {
                buf[n] = stash[rp_at[slot]]
                rp_at[slot]++
                n++
            }
            errno = EOK
            return n
        }
        if rp_closed[slot] {
            sock_state[fd] = STATE_EOF
            errno = EOK
            return 0
        }
        errno = EWOULDBLOCK
        return SOCKET_ERROR
    }

    ; Close the socket.  The fd is always freed.
    sub close(ubyte fd) -> bool {
        if not valid_fd(fd)
            return false
        if sock_state[fd] == STATE_CONNECTED or sock_state[fd] == STATE_EOF or sock_state[fd] == STATE_LISTENING {
            ubyte slot = sock_handle[fd]
            ; closing the modem's file hangs up (or stops listening)
            if slot != $ff {
                diskio.close(rp_file[slot])
                rp_file[slot] = $ff
            }
        }
        free_fd(fd)
        errno = EOK
        return true
    }

    sub listen(ubyte fd, uword port) -> bool {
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
        if port == 0 {
            errno = EINVAL
            return false
        }
        ubyte slot = listener(port)
        if slot == $ff
            return false
        sock_handle[fd] = slot
        sock_port[fd] = port
        sock_state[fd] = STATE_LISTENING
        errno = EOK
        return true
    }

    ; Never waits for a call: the new socket when one came (answered, which
    ; takes a moment), else INVALID_SOCKET with errno EWOULDBLOCK.
    sub accept(ubyte fd) -> ubyte {
        if not valid_fd(fd)
            return INVALID_SOCKET
        if sock_state[fd] != STATE_LISTENING {
            errno = EINVAL
            return INVALID_SOCKET
        }
        ubyte slot = sock_handle[fd]
        if slot == $ff {
            ; no modem listens yet (none was free after the last accept())
            slot = listener(sock_port[fd])
            if slot == $ff {
                errno = EWOULDBLOCK
                return INVALID_SOCKET
            }
            sock_handle[fd] = slot
        }
        if not answered(slot) {
            errno = EWOULDBLOCK
            return INVALID_SOCKET
        }
        ubyte nfd = create(SOCK_STREAM)
        if nfd == INVALID_SOCKET
            return INVALID_SOCKET               ; (kept: the next accept() takes it)
        rp_ready[slot] = false
        ; the modem is the new socket's now, and another one listens
        rp_have[slot] = 0
        rp_at[slot] = 0
        rp_closed[slot] = false
        sock_handle[nfd] = slot
        sock_port[nfd] = sock_port[fd]
        sock_state[nfd] = STATE_CONNECTED
        sock_handle[fd] = listener(sock_port[fd])
        errno = EOK
        return nfd
    }

    ; ------------------------------------------------------------------
    ; inside
    ; ------------------------------------------------------------------

    ; A modem with our settings: its descriptor, $ff (errno set) when
    ; there is none
    sub open_modem() -> ubyte {
        ubyte f = diskio.open(rp_modem, diskio.O_RDWR)
        if f == diskio.NONE {
            ; all of the machine's modems in use (by another program's
            ; files too), or no radio
            errno = EMFILE
            return $ff
        }
        if result(f, 120) != iso:'O' {
            diskio.close(f)
            errno = EIO
            return $ff
        }
        return f
    }

    ; a modem in a free slot that listens on port: the slot, $ff (errno
    ; set) when it cannot
    sub listener(uword port) -> ubyte {
        ubyte slot = free_slot()
        if slot == $ff {
            errno = EMFILE
            return $ff
        }
        ubyte f = open_modem()
        if f == $ff
            return $ff
        void strings.copy(iso:"AT\\L", rp_cmd)      ; (no "=": the firmware takes none)
        void strings.append(rp_cmd, conv.str_uw(port))
        ; auto-answer on the first ring: the firmware answers at once (until
        ; a call is answered its TCP stack throws the caller's data away)
        void strings.append(rp_cmd, iso:"S0=1\r")
        ubyte n = strings.length(rp_cmd)
        ubyte answer = 0
        if write_once(f, rp_cmd, n) == n
            answer = result(f, 120)
        if answer != iso:'O' {
            diskio.close(f)
            ; ERROR: the telnet console's port
            errno = if answer == iso:'E' EADDRINUSE else EIO
            return $ff
        }
        rp_file[slot] = f
        rp_first[slot] = 0
        rp_ready[slot] = false
        return slot
    }

    ; Has a listening modem answered a call (it auto-answers: RING, then
    ; CONNECT)?  Reads its result lines up to the end of CONNECT, so the
    ; caller's first data stays unread; never waits.
    sub answered(ubyte slot) -> bool {
        if rp_ready[slot]
            return true
        ubyte[1] one
        while read_once(rp_file[slot], &one, 1) > 0 {
            if one[0] == 10 {
                if rp_first[slot] == iso:'C' {
                    rp_first[slot] = 0
                    rp_ready[slot] = true
                    return true
                }
                rp_first[slot] = 0              ; RING, NO CARRIER (the caller left)
            } else if one[0] != 13 and rp_first[slot] == 0
                rp_first[slot] = one[0]
        }
        return false
    }

    sub free_slot() -> ubyte {
        ubyte s
        for s in 0 to MAX_CONNECTIONS - 1 {
            if rp_file[s] == $ff
                return s
        }
        return $ff
    }

    ; read what waits into the slot's (empty) stash; the closing words
    ; mark it closed instead
    sub fill(ubyte slot) {
        uword stash = rp_stash + (slot as uword) * STASH
        rp_have[slot] = 0
        rp_at[slot] = 0
        word got = read_once(rp_file[slot], stash, STASH)
        if got <= 0
            return
        rp_reads++
        rp_stashed++
        if is_closing(stash, got as uword)
            rp_closed[slot] = true
        else
            rp_have[slot] = lsb(got)
    }

    sub is_closing(uword data, uword n) -> bool {
        if n != CLOSE_LEN
            return false
        ubyte i
        for i in 0 to CLOSE_LEN - 1 {
            if data[i] != rp_closing[i]
                return false
        }
        return true
    }

    ; One RIA read of up to count (at most 512) bytes, which never waits:
    ; how many came, 0 none, negative an error.  (diskio.read reads on
    ; while it gets whole pieces, which could join data and the closing
    ; words in one buffer.)
    sub read_once(ubyte f, uword buffer, uword count) -> word {
        rp6502.push_word(count)
        rp6502.ria_a = f
        word got = rp6502.api(rp6502.OP_READ_XSTACK)
        if got > 0
            rp6502.pull_bytes(buffer, got as uword)
        return got
    }

    ; one RIA write of up to 512 bytes: how many the modem took
    sub write_once(ubyte f, uword buffer, uword count) -> word {
        rp6502.push_bytes(buffer, count)
        rp6502.ria_a = f
        return rp6502.api(rp6502.OP_WRITE_XSTACK)
    }

    ; The first letter of the modem's next result line ("OK", "CONNECT",
    ; "NO CARRIER", "ERROR" ...), waiting up to `frames` jiffies: 0 when
    ; none came.  The line goes into rp_line.  Read a byte at a time, so
    ; that the connection's first data behind it stays unread.
    sub result(ubyte f, uword frames) -> ubyte {
        ubyte[1] one
        ubyte n = 0
        uword t0 = jiffies()
        repeat {
            if read_once(f, &one, 1) <= 0 {
                if jiffies() - t0 >= frames
                    return 0
                continue
            }
            if one[0] == 10 {
                if n != 0 {
                    rp_line[n] = 0
                    return rp_line[0]
                }
            } else if one[0] != 13 and n < len(rp_line) - 1 {
                rp_line[n] = one[0]
                n++
            }
        }
    }
}
