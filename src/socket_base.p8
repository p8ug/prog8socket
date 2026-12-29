;
; Portable part of the socket library: the socket table, errno, and
; helpers built on top of the driver's send() and recv().
;
; This block is merged into the 'socket' block of the driver module, so a
; program imports only the driver module and uses one namespace:
;     %import socket_uci          (C64 Ultimate / Ultimate 64 / U2+)
;     %import socket_calypso      (Commander X16 Calypso)
;
; ---------------------------------------------------------------------
; API conventions (the same for every driver)
; ---------------------------------------------------------------------
;   fd              a socket number from create(), 0..MAX_SOCKETS-1
;   INVALID_SOCKET  returned by create()/accept() on failure
;   SOCKET_ERROR    returned by the uword functions on failure
;   errno           why the last call failed (E* constants, strerror())
;
;   init() -> bool                          find / load the network hardware
;   create(type) -> fd                      SOCK_STREAM (tcp) or SOCK_DGRAM (udp)
;   bind(fd, port) -> bool                  udp: use this local port (before connect;
;                                           0 = any). The port connect() got is
;                                           in sock_port[fd] afterwards
;   connect(fd, host, port) -> bool         host: name or dotted ip string
;   send(fd, buf, size) -> uword            sends up to MAX_SEND bytes, returns count;
;                                           tcp: also after the peer closed (half-
;                                           close), if the driver can
;   recv(fd, buf, size) -> uword            never waits:
;                                             n > 0         bytes received
;                                             0             peer closed (tcp)
;                                             SOCKET_ERROR  errno EWOULDBLOCK: no data yet
;   close(fd) -> bool                       always frees the fd
;   close_all()                             close every socket (see below)
;   listen(fd, port) -> bool                tcp server side, if the driver has it
;   accept(fd) -> fd                        never waits: EWOULDBLOCK until a client came
;   local_ip(buf4) -> bool                  our own IPv4 address
;   driver_info() -> str                    driver / firmware identification
;   driver_status() -> str                  last raw status from the hardware (diagnostics)
;   driver_stats() -> str                   driver counters (diagnostics)
;   set_option(fd, opt, on) -> bool         an SO_* option on or off; false with
;                                           EOPNOTSUPP when the driver has not got it
;
; Helpers in this module (all drivers):
;   send_all(fd, buf, size) -> uword        send everything, returns bytes sent
;   send_string(fd, str) -> uword
;   send_byte(fd, value) -> uword
;   recv_wait(fd, buf, size) -> uword       like recv() but waits up to 'timeout'
;   recv_all(fd, buf, size) -> uword        until size bytes, EOF, error or timeout
;   recv_line(fd, buf, maxlen) -> uword     one LF terminated line, CR dropped
;
; A program should close its sockets on every way out: the network hardware
; may keep sockets that are not closed until the machine is reset, and has
; only a few (see the driver, and TRACK_SOCKETS in socket_features.p8).  The
; easy way is a defer right after init(); it also runs on sys.exit() and
; costs about 130 bytes (45 when the program already has a defer):
;
;     if not socket.init() {
;         txt.print("no network\n")
;         return
;     }
;     defer socket.close_all()
;
; It cannot run on RUN/STOP+RESTORE, a crash or a reset; TRACK_SOCKETS
; covers those on the next init().
;
; 'timeout' is in jiffies (1/60 s) and is how long the waiting helpers wait
; without any progress before they give up with ETIMEDOUT.  jiffies() is
; that clock (frames on the MEGA65, whose KERNAL has no jiffy clock).
;
; Drivers must define, in their 'socket' block:
;   str driver_name, const uword MAX_SEND, const uword MAX_RECV,
;   const ubyte MAX_CONNECTIONS (connections the hardware can have open at
;   once, at most MAX_SOCKETS) and the
;   subroutines init, bind, connect, send, recv, close, listen, accept,
;   local_ip, driver_info, driver_status and driver_stats.
;

%import strings
%import conv
%import socket_clock_platform

socket {
    %option merge, ignore_unused

    const ubyte INVALID_SOCKET  = $ff
    const uword SOCKET_ERROR    = $ffff

    ; socket types
    const ubyte SOCK_STREAM     = 1
    const ubyte SOCK_DGRAM      = 2

    ; errno values
    const ubyte EOK             = 0
    const ubyte EBADF           = 1     ; not a valid socket
    const ubyte EWOULDBLOCK     = 2     ; no data yet, try again
    const ubyte ETIMEDOUT       = 3
    const ubyte ECONNREFUSED    = 4
    const ubyte EHOSTUNREACH    = 5     ; host name not found / unreachable
    const ubyte ECONNRESET      = 6
    const ubyte ENOTCONN        = 7
    const ubyte EISCONN         = 8
    const ubyte EMFILE          = 9     ; no free socket
    const ubyte EINVAL          = 10
    const ubyte EIO             = 11    ; driver or hardware error
    const ubyte ENODEV          = 12    ; no network hardware
    const ubyte EOPNOTSUPP      = 13
    const ubyte EMSGSIZE        = 14    ; datagram truncated
    const ubyte EADDRINUSE      = 15
    const ubyte ENETDOWN        = 16

    uword[] errstrings = [
        "ok", "bad socket", "would block", "timed out", "connection refused",
        "host not found", "connection reset", "not connected", "already connected",
        "no free socket", "invalid argument", "i/o error", "no network device",
        "not supported", "message truncated", "address in use", "network down"
    ]

    ubyte errno

    ; socket states
    const ubyte STATE_FREE      = 0
    const ubyte STATE_CREATED   = 1     ; create() done, not connected yet
    const ubyte STATE_CONNECTED = 2
    const ubyte STATE_LISTENING = 3
    const ubyte STATE_EOF       = 4     ; peer closed; recv() returns 0

    const ubyte MAX_SOCKETS     = 8

    ubyte[MAX_SOCKETS] sock_state
    ubyte[MAX_SOCKETS] sock_type
    ubyte[MAX_SOCKETS] sock_handle      ; the driver's own socket number
    uword[MAX_SOCKETS] sock_port        ; local port: asked by bind(), then as bound
    ubyte[MAX_SOCKETS] sock_opts        ; SO_* options in effect (set_option())

    ; set_option()'s options
    ; Received TCP data is not checked by its checksum (the hardware's own
    ; checks stay): faster where a CPU sums it, for a stream from a machine
    ; on the same LAN, where Ethernet's CRC already checks every frame.
    ; Only the MEGA65 (mega-ip) has it.
    const ubyte SO_NO_RX_CHECKSUM = $01

    ; jiffies the waiting helpers wait without progress
    uword timeout = 5 * 60

    ; The C64's CIA 2 interrupt flags ($DD0D) that the program's own
    ; interrupt routine read.  Reading $DD0D clears all its flags, and the
    ; WiC64 driver waits for one of them (FLAG, bit 4, its handshake): a
    ; program whose NMI or IRQ reads $DD0D (a CIA 2 timer) ORs what it read
    ; into this, or a handshake that comes just before the interrupt is
    ; lost and the driver's transfer times out.  The other drivers do not
    ; use it.
    ubyte @shared cia2_icr
    ; C64, the Meatloaf driver: CIA 1's interrupt flags ($DC0D) that the
    ; driver read, ORed in.  Its routine at CINV reads $DC0D before the
    ; program's (to see SRQ, bit 4), and that clears the register: a
    ; program's interrupt routine that looks there for which interrupt it
    ; was looks here instead (and clears what it handled).  The other
    ; drivers do not set it.
    ubyte @shared cia1_icr

    ; The clock of the timeouts, in jiffies: the target's own
    ; (socket_clock_platform.p8 in its directory)
    sub jiffies() -> uword {
        return socket_clock.jiffies()
    }

    ; ------------------------------------------------------------------
    ; socket table
    ; ------------------------------------------------------------------

    ; allocate a socket of type SOCK_STREAM or SOCK_DGRAM
    sub create(ubyte socktype) -> ubyte {
        if socktype != SOCK_STREAM and socktype != SOCK_DGRAM {
            errno = EINVAL
            return INVALID_SOCKET
        }
        ubyte fd
        for fd in 0 to MAX_SOCKETS - 1 {
            if sock_state[fd] == STATE_FREE {
                sock_state[fd] = STATE_CREATED
                sock_type[fd] = socktype
                sock_handle[fd] = $ff
                sock_port[fd] = 0
                sock_opts[fd] = 0
                errno = EOK
                return fd
            }
        }
        errno = EMFILE
        return INVALID_SOCKET
    }

    ; true if fd is an allocated socket, else errno = EBADF
    sub valid_fd(ubyte fd) -> bool {
        if fd < MAX_SOCKETS and sock_state[fd] != STATE_FREE
            return true
        errno = EBADF
        return false
    }

    ; Turn an SO_* option of the socket on or off, before or after connect().
    ; False with EOPNOTSUPP when the driver (or its firmware) has not got it:
    ; a program can always ask, and goes on as before if it is not there.
    sub set_option(ubyte fd, ubyte opt, bool on) -> bool {
        if not valid_fd(fd)
            return false
        if on
            sock_opts[fd] |= opt
        else
            sock_opts[fd] &= ~opt
        apply_options(fd)       ; the driver's: drops what it has not got
        if on and sock_opts[fd] & opt != opt {
            errno = EOPNOTSUPP
            return false
        }
        errno = EOK
        return true
    }

    sub free_fd(ubyte fd) {
        if fd < MAX_SOCKETS {
            sock_state[fd] = STATE_FREE
            sock_handle[fd] = $ff
        }
    }

    ; number of sockets in use
    sub used_count() -> ubyte {
        ubyte count = 0
        ubyte fd
        for fd in 0 to MAX_SOCKETS - 1 {
            if sock_state[fd] != STATE_FREE
                count++
        }
        return count
    }

    ; close every open socket
    sub close_all() {
        ubyte fd
        for fd in 0 to MAX_SOCKETS - 1 {
            if sock_state[fd] != STATE_FREE
                void close(fd)
        }
    }

    sub strerror(ubyte err) -> uword {
        if err < len(errstrings)
            return errstrings[err]
        return "unknown error"
    }

    ; ------------------------------------------------------------------
    ; send helpers
    ; ------------------------------------------------------------------

    ; Send all size bytes, in pieces of at most MAX_SEND.  Returns the
    ; number of bytes sent: less than size means an error (see errno).
    sub send_all(ubyte fd, uword buf, uword size) -> uword {
        uword done = 0
        uword t0 = jiffies()
        while done < size {
            uword n = send(fd, buf + done, size - done)
            if n == SOCKET_ERROR
                return done
            if n != 0 {
                done += n
                t0 = jiffies()
            } else if jiffies() - t0 >= timeout {
                errno = ETIMEDOUT
                return done
            }
        }
        errno = EOK
        return done
    }

    ; send a null terminated string (as is: convert PETSCII yourself)
    sub send_string(ubyte fd, uword text) -> uword {
        return send_all(fd, text, strings.length(text))
    }

    sub send_byte(ubyte fd, ubyte value) -> uword {
        ubyte[1] onebyte
        onebyte[0] = value
        return send_all(fd, &onebyte, 1)
    }

    ; ------------------------------------------------------------------
    ; receive helpers
    ; ------------------------------------------------------------------

    ; Like recv(), but waits up to 'timeout' jiffies for data.
    ; No data in time: SOCKET_ERROR with errno ETIMEDOUT.
    sub recv_wait(ubyte fd, uword buf, uword size) -> uword {
        uword t0 = jiffies()
        repeat {
            uword n = recv(fd, buf, size)
            if n != SOCKET_ERROR or errno != EWOULDBLOCK
                return n
            if jiffies() - t0 >= timeout {
                errno = ETIMEDOUT
                return SOCKET_ERROR
            }
        }
    }

    ; Receive exactly size bytes unless the peer closes, an error occurs, or
    ; no data comes for 'timeout' jiffies.  Returns the number of bytes
    ; received; when that is less than size, errno says why (EOK: peer closed).
    sub recv_all(ubyte fd, uword buf, uword size) -> uword {
        uword done = 0
        while done < size {
            uword n = recv_wait(fd, buf + done, size - done)
            if n == SOCKET_ERROR
                return done
            if n == 0 {
                errno = EOK
                return done
            }
            done += n
        }
        errno = EOK
        return done
    }

    ; Receive one line ending in LF, a byte at a time so nothing after the
    ; line is consumed.  CR is dropped, the LF is not stored, buf is null
    ; terminated (buf must hold maxlen+1 bytes).  A line longer than maxlen
    ; is cut off.  Returns the line length, or SOCKET_ERROR on an error or
    ; timeout, or when the peer closed before anything was received.
    sub recv_line(ubyte fd, uword buf, ubyte maxlen) -> uword {
        ubyte count = 0
        ubyte[1] onebyte
        repeat {
            uword n = recv_wait(fd, &onebyte, 1)
            if n == SOCKET_ERROR
                break
            if n == 0 {
                ; peer closed: return a partial last line if there is one
                if count == 0 {
                    errno = ECONNRESET
                    break
                }
                buf[count] = 0
                return count
            }
            ubyte c = onebyte[0]
            if c == $0a {
                buf[count] = 0
                errno = EOK
                return count
            }
            if c != $0d and count < maxlen {
                buf[count] = c
                count++
            }
        }
        buf[count] = 0
        return SOCKET_ERROR
    }

    ; ------------------------------------------------------------------
    ; address and text helpers
    ; ------------------------------------------------------------------

    sub htons(uword value) -> uword {
        return mkword(lsb(value), msb(value))
    }

    sub ntohs(uword value) -> uword {
        return mkword(lsb(value), msb(value))
    }

    str ntoa_buffer = "255.255.255.255"

    ; 4 address bytes -> "a.b.c.d" (in a static buffer)
    sub inet_ntoa(uword ip4) -> uword {
        ntoa_buffer[0] = 0
        ubyte i
        for i in 0 to 3 {
            if i != 0
                void strings.append(ntoa_buffer, ".")
            void strings.append(ntoa_buffer, conv.str_ub(ip4[i]))
        }
        return ntoa_buffer
    }

    ; Network protocols are ASCII.  These convert between ASCII and PETSCII
    ; (lowercase character set): letters swap case ranges, LF <-> CR.
    ; (on the RP6502, whose text is ascii already, these change nothing)
    sub pet2ascii(ubyte c) -> ubyte {
        if sys.target == 5
            return c
        if c >= $41 and c <= $5a
            return c + $20          ; a-z
        if c >= $c1 and c <= $da
            return c - $80          ; A-Z
        if c >= $61 and c <= $7a
            return c - $20          ; shifted letters
        when c {
            $0d -> return $0a
            $a4 -> return $5f
            $ff -> return $7e
        }
        return c
    }

    sub ascii2pet(ubyte c) -> ubyte {
        if sys.target == 5
            return c
        if c >= $61 and c <= $7a
            return c - $20          ; a-z
        if c >= $41 and c <= $5a
            return c + $80          ; A-Z
        when c {
            $0a -> return $0d
            $5f -> return $a4       ; '_'
            $7e -> return $ff       ; '~'
        }
        return c
    }

    ; convert a null terminated string, src and dest may be the same buffer
    sub to_ascii(uword src, uword dest) {
        ubyte i = 0
        while src[i] != 0 {
            dest[i] = pet2ascii(src[i])
            i++
        }
        dest[i] = 0
    }

    sub to_petscii(uword src, uword dest) {
        ubyte i = 0
        while src[i] != 0 {
            dest[i] = ascii2pet(src[i])
            i++
        }
        dest[i] = 0
    }
}
