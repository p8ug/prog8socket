;
; Switches for optional features of the socket library.
;
; These are the defaults.  A program that wants others puts its own
; socket_features.p8 (with the same block name and every const) in a directory
; that comes before src in -srcdirs; the library uses whichever it finds
; first.  The switches are constants: the code for a feature that is off is
; left out of the program.
;
socket_features {
    %option ignore_unused

    ; UCI (C64/C128): remember the firmware handles of open sockets in the
    ; cassette buffer (socket_platform.TRACK_ADDR), and in init() close the ones
    ; a previous program left open.  The firmware keeps a socket until it is
    ; closed or the machine is reset, and has only about ten: a program that
    ; exits without closing its sockets, run a few times, leaves none (also
    ; not for the Ultimate's own web server and telnet).  Off: programs must
    ; call socket.close() / close_all() on every way out, also RUN/STOP.
    ; Do not use tape I/O with it on.
    const bool TRACK_SOCKETS = true

    ; UCI (C64/C128): let one recv() move up to 1472 bytes (MAX_RECV), the most
    ; the firmware sends for one READ_SOCKET (in two reply blocks).  A UDP
    ; datagram of up to 1472 bytes then arrives whole.  Off: MAX_RECV is 892
    ; (one reply block), a longer datagram is cut off (EMSGSIZE), and the
    ; driver's reply buffer is about 580 bytes smaller.  Buffers that are
    ; passed to recv() with size MAX_RECV must hold MAX_RECV bytes.  On
    ; firmware that refuses reads over 892 bytes (3.14e) the driver falls
    ; back to 892 by itself (socket.max_read).
    const bool BIG_READS = true

    ; UCI (C64/C128): the driver's reply buffer only 256 bytes, for the
    ; firmware's short replies (the longest, IDENTIFY's, is 34): recv()
    ; reads TCP and UDP straight into the caller's buffer, so the buffer
    ; never holds data.  Off: MAX_RECV + 4 bytes (1476, or 896 without
    ; BIG_READS), for a program that calls socket_uci_hw.read_socket(),
    ; which reads into the driver's buffer (demo/bigread.p8); with it on
    ; that read asks for at most 252 bytes.
    const bool UCI_SMALL_REPLIES = true

    ; UDP (SOCK_DGRAM sockets).  Off: connect() and bind() of a SOCK_DGRAM
    ; socket fail with EOPNOTSUPP, and the UDP code is left out; on the X16
    ; (Calypso) so is the driver's 1491 byte datagram buffer.  For programs
    ; that use only TCP.
    const bool UDP = true

    ; ZiModem (the X16 serial / WiFi card): the serial speed init() asks
    ; the modem for once it has found it (at any speed from 300 baud up):
    ; 0 115200, 1 230400, 2 460800, 3 921600.  230400 has passed a 30
    ; minute soak; 460800 and up lose a command reply now and then.  If the
    ; modem does not answer at that speed the driver looks for it again
    ; (driver_info() names the speed in use).  Not written to the modem.
    const ubyte ZIMODEM_SPEED = 1

    ; ZiModem: connections open at once, 1 to 4.  Each has a 512 byte
    ; receive ring in main memory, so each one less saves 512 bytes.
    const ubyte ZIMODEM_SOCKETS = 4

    ; ZiModem: the address of the card's UART (port 1), e.g. $9F80 for
    ; IO4.  0: init() tries each UART from $9F60 up and takes the first
    ; with a modem behind it; a UART without one (another card's) costs
    ; about 4.6 seconds.  Not 0: init() uses only that UART.  A program
    ; that sets socket_uart.base before init() overrides it.
    const uword ZIMODEM_BASE = 0

    ; mega-ip (MEGA65): a static address in place of DHCP, as a long
    ; (192.168.1.65 is $c0a80141); 0: init() asks DHCP for one.  The
    ; gateway is needed only for servers outside the network the netmask
    ; gives.  A program that sets socket.mip_address (and _gateway,
    ; _netmask) before init() overrides them.
    const long MEGAIP_ADDRESS = 0
    const long MEGAIP_GATEWAY = 0
    const long MEGAIP_NETMASK = $ffffff00

    ; mega-ip (MEGA65): host names in connect(), looked up by DNS (mega-ip's
    ; resolver).  Off: a host must be a dotted address (EHOSTUNREACH for a
    ; name), and the code is left out.
    const bool MEGAIP_DNS = true

    ; mega-ip: the DNS server, as a long like MEGAIP_ADDRESS, for a static
    ; address.  0: mega-ip's own, 8.8.8.8 (outside the network: needs
    ; MEGAIP_GATEWAY).  With DHCP the server DHCP names is used.
    ; socket.mip_dns set before init() overrides it.
    const long MEGAIP_DNS_SERVER = 0

    ; mega-ip (MEGA65): listen() and accept(), on mega-ip's one connection
    ; (taken in only while no other connection is open).  Off: listen()
    ; fails with EOPNOTSUPP, and most of the code is left out.
    const bool MEGAIP_LISTEN = true

    ; F256K and Jr. (socket_f256, the MicroKernel's stack): connections
    ; open at once, 1 to 8.
    ; Each has the kernel's socket (256 bytes) and a 512 byte receive
    ; ring in main memory, so each one less saves 768 bytes.  A name
    ; that is looked up needs one free while it is.
    const ubyte F256_SOCKETS = 4

    ; F256K (socket_f256): host names in connect(), looked up by DNS (the
    ; kernel has no resolver: the driver asks a server by UDP).  Off: a
    ; host must be a dotted address (EHOSTUNREACH for a name), and the
    ; code is left out.
    const bool F256_DNS = true

    ; F256K (socket_f256): the DNS server, as a long (192.168.1.1 is $c0a80101).
    ; 0: 8.8.8.8.  socket.fk_dns (its four bytes) set after init()
    ; overrides it.
    const long F256_DNS_SERVER = 0

    ; WizFi360 (socket_wizfi, the F256K2): connections open at once, 1 to
    ; 5 (the module's link ids)
    const ubyte WIZFI_SOCKETS = 4

    ; WizFi360: each connection's receive ring, a power of 2.  Nothing
    ; holds the module back, so this is what may wait unread on a socket
    ; (more is lost); recv() and a UDP datagram get up to 3 bytes less.
    const uword WIZFI_RING = 2048

    ; W6100 (socket_w6100, the F256K2's wired Ethernet): connections open
    ; at once, 1 to 7 (the chip's sockets; socket 7 asks DHCP and DNS)
    const ubyte W6100_SOCKETS = 4
}
