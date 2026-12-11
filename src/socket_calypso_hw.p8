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

    ; load net.bin into $A000 of bank netbank (taking the top bank if it
    ; is 0); the bank selected before is selected again after
    sub load() -> bool {
        if netbank == 0
            netbank = lsb(cx16.numbanks() - 1)
        ubyte old = cx16.getrambank()
        cx16.rambank(netbank)
        bool result = socket_loader.loadbank($a000, "//:net.bin", false)
        cx16.rambank(old)
        return result
    }
}
