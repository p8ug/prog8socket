;
; Calypso (Commander X16) driver: net.bin at $A000 in RAM bank netbank,
; parameters in zero page.
; See https://codeberg.org/smrobtzz/x16-esp-fw/src/branch/main/x16/net/net.p8
; socket_calypso.p8 builds the portable socket API on top of it.
;
%import socket_loader

socket_calypso_hw {
    %option ignore_unused

    ; The RAM bank net.bin is loaded into and called in: every net.bin
    ; routine is called through JSRFAR with this bank selected, so the
    ; program may have any bank selected (an overlay's, xmem's) when it
    ; calls the library.  Set it before socket.init(); 0 (the default)
    ; makes load() take the top bank, cx16.numbanks() - 1, which stays
    ; clear of overlays (overlay n is RAM bank n).  A program that uses
    ; xmem must ask xmem for the bank instead (see docs/calypso.md).
    ubyte netbank

    const byte IP_V4 = 4
    const byte IP_V6 = 6

    const byte IP_PROTO_ICMP = 1

    const byte SOCK_RAW    = 0
    const byte SOCK_TCP    = 1
    const byte SOCK_DBG    = 2
    const byte SOCK_SERIAL = 3
    const byte SOCK_UDP    = 4

    ; a UDP datagram, sent or received, starts with this header: the other
    ; side's address (16 bytes, then its type: IP_V4), then its port (low
    ; byte first)
    const ubyte UDP_HDR_SZ = 19

    const byte SER_ARG0_BAUD_9600    = (0 << 0)
    const byte SER_ARG0_BAUD_19200   = (1 << 0)
    const byte SER_ARG0_BAUD_38400   = (2 << 0)
    const byte SER_ARG0_BAUD_57600   = (3 << 0)
    const byte SER_ARG0_BAUD_115200  = (4 << 0)
    const byte SER_ARG0_BAUD_230400  = (5 << 0)
    const byte SER_ARG0_BAUD_460800  = (6 << 0)
    const byte SER_ARG0_BAUD_921600  = (7 << 0)

    const byte SER_ARG0_FLOW_OFF      = (0 << 3)
    const byte SER_ARG0_FLOW_XON_XOFF = (1 << 3)
    const byte SER_ARG0_FLOW_RTS_CTS  = (2 << 3)

    const byte SER_ARG0_DATA_BITS_5   = (0 << 5)
    const byte SER_ARG0_DATA_BITS_6   = (1 << 5)
    const byte SER_ARG0_DATA_BITS_7   = (2 << 5)
    const byte SER_ARG0_DATS_BITS_8   = (3 << 5)

    const byte SER_ARG1_STOP_BITS_1   = (0 << 0)
    const byte SER_ARG1_STOP_BITS_1_5 = (1 << 0)
    const byte SER_ARG1_STOP_BITS_2   = (2 << 0)

    const byte SER_ARG1_PARITY_NONE   = (0 << 2)
    const byte SER_ARG1_PARITY_ODD    = (1 << 2)
    const byte SER_ARG1_PARITY_EVEN   = (2 << 2)

    const byte SOCK_STAT_HAS_DATA  = 1
    const byte SOCK_STAT_CONNECTED = 2
    ; the peer closed its side (FIN): CONNECTED is clear, sending still
    ; works until the socket is closed (full firmware only)
    const byte SOCK_STAT_PEER_CLOSED = 8

    ; the firmware's error in the top 3 bits of the status (main/include/net.h),
    ; set by lwIP's tcp_err and cleared only by the next open.  ABRT is 0, so
    ; with the older firmwares an aborted connection only shows as not
    ; connected; upstream Release 9.3 sets SOCK_STAT_ERROR with every
    ; error (a reset reads $24), so there it shows.  SOCK_ERR_ANY: any
    ; error, on every firmware (the others never set bit 2).
    const ubyte SOCK_STAT_ERROR = 4
    const ubyte SOCK_ERR_ANY   = $e4
    const ubyte SOCK_ERR_MASK  = $e0
    const ubyte SOCK_ERR_RST   = $20    ; reset (connect: refused)
    const ubyte SOCK_ERR_CLSD  = $40
    ; proposed (FEAT_ERR_NOHOST): a host name that did not resolve, for an
    ; implementation that looks names up only as it connects (ZiModem)
    const ubyte SOCK_ERR_NOHOST = $60
    const ubyte SOCK_ERR_OTHER = $e0

    ; SOCK_DBG data looks like:
    ; tag [1 byte]
    ; tag-specific data [some bytes]
    ; ...
    const byte DBG_TAG_STR	= 0
    ; tag-specific data:
    ; null-terminated ASCII string, newline is \n only

    const byte DBG_TAG_UINT8	= 2
    const byte DBG_TAG_UINT16	= 4
    const byte DBG_TAG_UINT32	= 6
    const byte DBG_BASE_HEX     = 0
    const byte DBG_BASE_DEC     = 1
    ; tag-specific data:
    ; base: hex (0), decimal (1), binary (2) [1 byte]
    ; integer [1, 2, or 4 bytes]

    const byte DBG_TAG_INT8     = 1
    const byte DBG_TAG_INT16    = 3
    const byte DBG_TAG_INT32    = 5
    ; tag-specific data:
    ; integer [1, 2, or 4 bytes]

    sub open() {
        &ubyte[16] ip = $0004
        &ubyte ip_ty = $0014
        &ubyte socket = $0015
        &ubyte socket_ty = $0016
        &ubyte socket_arg0 = $0017
        &ubyte socket_arg1 = $0018
        ; 0 ok, 1 failed (full firmware: the status then shows SOCK_ERR_OTHER)
        &ubyte res = $0004
    }
    extsub @bank netbank $a000 = net_open() clobbers(A, X, Y)

    sub close() {
        &ubyte socket = $0004
    }
    extsub @bank netbank $a003 = net_close() clobbers(A, X, Y)

    sub send() {
        &ubyte socket = $0004
        &uword buf_sz = $0005
        &uword buf = $0007

        &ubyte res = $0004              ; full firmware: 1 when nothing can be sent
        &uword sent_sz = $0005
    }
    extsub @bank netbank $a006 = net_send() clobbers(A,X,Y)

    sub recv() {
        &ubyte socket = $0004
        &uword buf_sz = $0005
        &uword buf = $0007

        &ubyte res = $0004
        &uword recv_sz = $0005
    }
    extsub @bank netbank $a009 = net_recv() clobbers(A,X,Y)

    sub poll() {
        &ubyte[4] socket = $0004
    }
    extsub @bank netbank $a00c = net_poll() clobbers(A,X,Y)

    ; Proposed (not upstream's; FEAT_INIT, FEAT_INFO): an implementation
    ; that has to find its hardware (the ZiModem one) does it here.  res
    ; 0: ready, 1: no device.
    sub init() {
        &ubyte res = $0004
    }
    extsub @bank netbank $a015 = net_init() clobbers(A,X,Y)

    ; the implementation's own description, ASCII, in netbank (read it with
    ; netbank selected, see info_text())
    sub info() {
        &uword text = $0004
    }
    extsub @bank netbank $a018 = net_info() clobbers(A,X,Y)

    ; net_info's text copied out of netbank (at most 63 characters)
    str info_buffer = "?" * 63
    sub info_text() -> uword {
        net_info()
        uword text = socket_calypso_hw.info.text
        ubyte old = cx16.getrambank()
        cx16.rambank(netbank)
        ubyte i = 0
        while i < len(info_buffer) - 1 and @(text + i) != 0 {
            info_buffer[i] = @(text + i)
            i++
        }
        info_buffer[i] = 0
        cx16.rambank(old)
        return info_buffer
    }

    ; net_poll, but only while the board is armed for a request: the
    ; handshake byte (Rd_BUF address 0, see x16/common/spi.asm) must read 1
    ; twice in a row before the four status bytes are read, and 1 again
    ; after; otherwise start over.  The board resets its SPI slave while it
    ; re-arms after a command (the byte reads 2 then), and a register read
    ; in that window can return wrong bytes.  Takes spi_mutex like net.bin,
    ; so the keyboard / mouse / LED interrupt code leaves the SPI alone.
    ; Results in poll.socket ($04-$07).  Waits for ever if the board never
    ; becomes ready, like every net.bin command.
    const uword SPI_MUTEX = $02b3
    asmsub net_poll_safe() clobbers(A, X, Y) {
        %asm {{
VERA_SPI_DATA = $9f3e
VERA_SPI_CTRL = $9f3f
            lda  #1
            sta  p8c_SPI_MUTEX
_again
            ldy  #2                 ; reads of 1 in a row still needed
_ready
            jsr  _handshake
            bne  _again
            dey
            bne  _ready

            lda  #%00000100         ; CS on, auto-tx
            sta  VERA_SPI_CTRL
            lda  #2                 ; Rd_BUF
            sta  VERA_SPI_DATA
            jmp  +
+           lda  #10                ; ADDR 10: the four status bytes
            sta  VERA_SPI_DATA
            jmp  +
+           stz  VERA_SPI_DATA      ; DUMMY
            jmp  +
+           lda  VERA_SPI_DATA      ; start auto-tx
            ldx  #0
-           jmp  +
+           lda  VERA_SPI_DATA
            sta  $04,x
            inx
            cpx  #4
            bne  -
            lda  #1                 ; CS off
            sta  VERA_SPI_CTRL

            jsr  _handshake         ; still armed after the read?
            bne  _again
            stz  p8c_SPI_MUTEX
            rts

; Z set when the handshake byte (Rd_BUF address 0) is 1
_handshake
            stz  VERA_SPI_CTRL      ; CS on
            lda  #2                 ; Rd_BUF
            sta  VERA_SPI_DATA
            jmp  +
+           stz  VERA_SPI_DATA      ; ADDR 0
            jmp  +
+           stz  VERA_SPI_DATA      ; DUMMY
            jmp  +
+           stz  VERA_SPI_DATA      ; clock in the byte
            jmp  +
+           ldx  VERA_SPI_DATA
            lda  #1                 ; CS off
            sta  VERA_SPI_CTRL
            nop
            nop
            nop
            cpx  #1
            rts
        }}
    }

    sub gethostbyname() {
        &uword buf = $0004
        &uword buf_sz = $0006

        ; the answer: the address (ip, ip_ty) where open() takes it, and with
        ; patched firmware the result: 0 resolved, 1 failed (the address and
        ; its type are then zero).  Read it before setting open.socket.
        &ubyte[16] ip = $0004
        &ubyte ip_ty = $0014
        &ubyte res = $0015
    }
    extsub @bank netbank $a00f = net_gethostbyname() clobbers(A,X,Y)

    ; The net.bin of the fixed firmware copies 256 bytes per page in
    ; net_recv (ldx #0); the old one copies 255 (ldx #$ff).  The firmware
    ; serves //:net.bin from its own image (not the SD card), so this
    ; tells about the flashed firmware.  It is the sign of the fixed
    ; firmware: reads above 255 bytes, the DNS result, net_open's result.
    ; The loop is found by its code, as it moves from one net.bin to the
    ; next (it was at $a376, it is elsewhere in upstream Release 9.3):
    ;     lda recv_sz+1 / pha / ldx #n / ldy #0 / lda recv_sz+1
    ; (net_send's loop is the same but for what comes before it).
    ; socket.init() tells the firmware with the enhancements by a probe
    ; (see socket.probe_full()).  Only for a net.bin without capability
    ; bits (see caps()).
    sub fixed() -> bool {
        ubyte old = cx16.getrambank()
        cx16.rambank(netbank)
        bool result = false
        uword p
        for p in $a000 to $afff {
            if @(p) == $a5 and @(p + 1) == $06 and @(p + 2) == $48 and @(p + 3) == $a2
                    and @(p + 5) == $a0 and @(p + 6) == 0 and @(p + 7) == $a5 and @(p + 8) == $06 {
                result = @(p + 4) == 0
                break
            }
        }
        cx16.rambank(old)
        return result
    }

    ; Capability bits: the word at $a0fe of net.bin (upstream 9.4 and
    ; later).  The firmware puts its own bits there as it sends //:net.bin;
    ; release 9.3 and older, and our older firmware, have $0000.
    const uword CAPS_ADDR = $a0fe
    const uword CAP_SET1 = $0001      ; 9.4: the bug fixes, error status bit
    const uword CAP_VERA_SD = $0002
    const uword CAP_SET2 = $0004      ; half-close, open status, reopen, UDP send

    sub caps() -> uword {
        ubyte old = cx16.getrambank()
        cx16.rambank(netbank)
        uword result = peekw(CAPS_ADDR)
        cx16.rambank(old)
        return result
    }

    ; The description of net.bin below the capability bits: our proposal,
    ; not (yet) the upstream API's.  The data grows down from $a0fd, the
    ; jump table up from $a015.  Every net.bin so far has zeros there
    ; (the area up to the capability bits is zero filled): layout 0, not
    ; described.
    ;   $a0f4      the version of this layout, 0: none of these fields
    ;   $a0f5      the number of sockets (the API promises at least 4)
    ;   $a0f6-f9   the implementation: 4 ASCII bytes, "CALY", "ZIMO", ...
    ;   $a0fa-fd   the socket feature bits (32, low byte first), FEAT_*
    const uword LAYOUT_ADDR = $a0f4
    const uword SOCKETS_ADDR = $a0f5
    const uword IMPL_ADDR = $a0f6
    const ubyte IMPL_LEN = 4
    const uword FEATURES_ADDR = $a0fa

    ; Socket feature bits: one per feature, unlike the capability bits
    ; (one per release's set of features).  The first eight are in the
    ; capability bits' sets 1 and 2 (see docs/calypso.md).
    const long FEAT_SOCK_ERROR   = 1 << 0     ; error bit 2 and code in bits 5-7
    const long FEAT_TCP_SEND     = 1 << 1     ; net_send takes what fits, 0 when full
    const long FEAT_POLL_SYNC    = 1 << 2     ; net_poll waits for the board
    const long FEAT_UDP_BIND     = 1 << 3     ; UDP net_open fails on a port in use
    const long FEAT_OPEN_STATUS  = 1 << 4     ; a failed net_open shows at once
    const long FEAT_REOPEN       = 1 << 5     ; net_open closes a socket still open
    const long FEAT_HALF_CLOSE   = 1 << 6     ; peer closed bit 3, sending still works
    const long FEAT_UDP_SEND     = 1 << 7     ; net_send on a UDP socket
    const long FEAT_OPEN_NAME    = 1 << 8     ; proposed: open by host name
    const long FEAT_ERR_NOHOST   = 1 << 9     ; proposed: "host not found" error code
    const long FEAT_INFO         = 1 << 10    ; proposed: info call
    const long FEAT_INIT         = 1 << 11    ; proposed: init call
    const long FEAT_LISTEN       = 1 << 12    ; proposed: listen / accept
    const long FEAT_LOCAL_ADDR   = 1 << 13    ; proposed: own address
    const long FEAT_TCP          = 1 << 14    ; SOCK_TCP
    const long FEAT_UDP_RECV     = 1 << 15    ; SOCK_UDP receive
    const long FEAT_RAW          = 1 << 16    ; SOCK_RAW
    const long FEAT_DBG          = 1 << 17    ; SOCK_DBG
    const long FEAT_SERIAL       = 1 << 18    ; SOCK_SERIAL
    const long FEAT_SEND_STATUS  = 1 << 19    ; proposed: net_send res 1 when not connected
    const long FEAT_UART_ADDR    = 1 << 20    ; proposed: takes its UART's address (UART_ADDR)
    ; what the capability bits' set 2 stands for (the "full" firmware)
    const long FEAT_SET2 = FEAT_OPEN_STATUS | FEAT_REOPEN | FEAT_HALF_CLOSE | FEAT_UDP_SEND | FEAT_UDP_RECV | FEAT_SEND_STATUS

    ; the loaded net.bin's layout version (see LAYOUT_ADDR), 0: not described
    sub layout() -> ubyte {
        ubyte old = cx16.getrambank()
        cx16.rambank(netbank)
        ubyte result = @(LAYOUT_ADDR)
        cx16.rambank(old)
        return result
    }

    ; its number of sockets, its socket feature bits (only with a layout)
    sub sockets() -> ubyte {
        ubyte old = cx16.getrambank()
        cx16.rambank(netbank)
        ubyte result = @(SOCKETS_ADDR)
        cx16.rambank(old)
        return result
    }

    sub features() -> long {
        ubyte old = cx16.getrambank()
        cx16.rambank(netbank)
        long result = peekl(FEATURES_ADDR)
        cx16.rambank(old)
        return result
    }

    ; its implementation (see IMPL_ADDR), "" without a layout; stops at the
    ; first byte that is not printable ASCII
    str impl_name = "????"
    sub impl() -> uword {
        ubyte old = cx16.getrambank()
        cx16.rambank(netbank)
        ubyte i = 0
        if @(LAYOUT_ADDR) != 0 {
            while i < IMPL_LEN {
                ubyte c = @(IMPL_ADDR + i)
                if c < $20 or c > $7e
                    break
                impl_name[i] = c
                i++
            }
        }
        impl_name[i] = 0
        cx16.rambank(old)
        return impl_name
    }

    ; Which file holds net.bin, first match wins:
    ;   1. netfile, set by the program before socket.init()
    ;   2. the first word of NET.CFG in the SD card's root directory (the
    ;      machine owner's choice for every program), e.g. "NETZI.BIN"
    ;   3. netfile_calypso, then netfile_zimodem (socket.init() tries the
    ;      next when one does not load, or says it found no device)
    ; A Calypso always serves its own net.bin for "//:net.bin" (not the SD
    ; card's), so with a Calypso the first one loads; without one, the
    ; ZiModem implementation for the serial / WiFi card does (or a NET.BIN
    ; in the SD card's root directory, if there is one).  docs/netzi.md.
    uword netfile
    str netfile_calypso = "//:net.bin"
    str netfile_zimodem = "//:netzi.bin"
    str netfile_config = "//:net.cfg"
    ; the file load() loaded, 0 if none
    uword loaded_file

    ; The UART of the serial card with ZiModem (NETZI.BIN), $9f60-$9ff8:
    ; NETZI.BIN tries it first, before it looks at every UART (each one
    ; without the modem costs time).  0: none given.  Set by the program
    ; before init(), else by NET.CFG's word that starts with "$", e.g.
    ; "NETZI.BIN $9F80".  Given only to a net.bin with FEAT_UART_ADDR: it
    ; goes at UART_ADDR (low byte first) before the first call.
    uword uart_addr
    const uword UART_ADDR = $a0f0

    ; The file the program (netfile) or NET.CFG names, 0 for neither.
    ; NET.CFG: ASCII (or PETSCII), its first word is the file name, upper
    ; or lower case, "//:" put in front unless it has a ':'.  The rest of
    ; the line holds settings for the implementation: so far a "$" word,
    ; the UART's address in hex (uart_addr).
    str config_name = "?" * 40
    sub chosen_file() -> uword {
        if netfile != 0
            return netfile
        if not diskio.f_open(netfile_config)
            return 0
        ubyte[40] line
        ubyte n = lsb(diskio.f_read(&line, len(line) - 1))
        diskio.f_close()
        line[n] = 0
        ubyte i = 0
        while i < n and (line[i] == ' ' or line[i] == 9)
            i++
        ubyte first = i
        bool colon = false
        while i < n and line[i] > ' ' {
            if line[i] == ':'
                colon = true
            if line[i] >= $61 and line[i] <= $7a
                line[i] -= $20                  ; ASCII lower case: as PETSCII
            i++
        }
        if i == first
            return 0                            ; no word: the default search
        if uart_addr == 0
            uart_addr = hex_word(&line + i)
        line[i] = 0
        config_name[0] = 0
        if not colon
            void strings.copy("//:", config_name)
        void strings.append(config_name, &line + first)
        return config_name
    }

    ; the value of the first "$" word in the text (hex digits, upper or
    ; lower case, ASCII or PETSCII), 0 for none
    sub hex_word(uword text) -> uword {
        while @(text) != 0 and @(text) != '$'
            text++
        if @(text) == 0
            return 0
        uword value = 0
        repeat {
            text++
            ubyte c = @(text)
            ubyte d
            if c >= $30 and c <= $39
                d = c - $30
            else if c & $40 != 0 and c & $1f >= 1 and c & $1f <= 6
                d = (c & $1f) + 9               ; A-F: $41, $61 or $c1 on
            else
                return value
            value = value << 4 | d
        }
    }

    ; give the net.bin its UART's address (uart_addr), if it takes one
    ; (FEAT_UART_ADDR) and it is one ($9f60-$9ff8, a multiple of 8, not
    ; the X16's own $9fb0-$9fbf); before the first call
    sub give_uart(long features) {
        if features & FEAT_UART_ADDR == 0 or msb(uart_addr) != $9f
            return
        ubyte lo = lsb(uart_addr)
        if lo < $60 or lo & 7 != 0 or (lo >= $b0 and lo <= $b8)
            return
        ubyte old = cx16.getrambank()
        cx16.rambank(netbank)
        pokew(UART_ADDR, uart_addr)
        cx16.rambank(old)
    }

    ; load the net.bin in file `name` into $A000 of bank netbank (taking the
    ; top bank if it is 0); the bank selected before is selected again after
    sub load(uword name) -> bool {
        if netbank == 0
            netbank = lsb(cx16.numbanks() - 1)
        ubyte old = cx16.getrambank()
        cx16.rambank(netbank)
        bool result = socket_loader.loadbank($a000, name, false)
        cx16.rambank(old)
        loaded_file = if result name else 0
        return result
    }
}
