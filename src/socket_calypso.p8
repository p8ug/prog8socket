;
; Minimalist socket module
; Uses libnet which currently supports:
;   - Calypso SPI NIC via net.bin $a000 driver
;     (see: https://codeberg.org/smrobtzz/x16-esp-fw/src/branch/main/x16/net/net.p8 )
;
; Up to 4 sockets can be used in theory, but NOT YET.
; Only socket 0 is currently supported.
; Parameters are all in zero page, see libnet.p8 definitions.
;

%import socket_base
%import strings

; hardware layer
%import libnet

;
; Berkeley Sockets (partial) compatibility layer.
;
socket {
    %option ignore_unused

    ; initialize lower-level driver
    sub init() -> bool {
        ; detect UCI cart / setup
        ; or load net.bin for Calypso
    }

    ; allocate a socket
    ;sub create(ubyte domain, ubyte socktype, ubyte protocol) -> ubyte {
    ;}

    ;sub connect(ubyte sockfd, ^^socket_base.sockaddr_in addr) -> bool {
        ; uci calls net.tcpconnect
        ; calypso calls open + poll_open until open
    ;}

    ;sub send(ubyte sockfd, uword buf, uword size) -> uword {
        ; uci calls net.socketwrite
        ; calpyso net.net_send
    ;}

    ;sub recv(ubyte sockfd, uword buf, uword size) -> uword {
        ; uci calls net.socketread(sockfd, length) and then copies to buf
        ; calypso copies into buf
    ;}

    ;sub close(ubyte sockfd) {
        ; call hardware close socket
        ; then:
        ; socket_base.free_fd(sockfd)
    ;}

    ;sub gethostbyname(str hostname, ^^ubyte ip_out) -> bool {
        ; unify calypso dns and uci hostname lookup
    ;}

    ;sub bind(ubyte sockfd, ^^socket_base.sockaddr_in addr) -> bool {
    ;}

    ;sub listen(ubyte sockfd, ubyte backlog) -> bool {
    ;}

    ;sub accept(ubyte sockfd, ^^socket_base.sockaddr_in client_addr) -> ubyte {
    ;}

    ;sub sendto(ubyte sockfd, uword buf, uword size, ^^socket_base.sockaddr_in dest) -> uword {
    ;}

    ;sub recvfrom(ubyte sockfd, uword buf, uword size, ^^socket_base.sockaddr_in src) -> uword {
    ;}

    ; or sub available(ubyte sockfd) -> uword
    ;sub poll(ubyte sockfd) -> ubyte
        ; uci status check
        ; calypso net_poll()
    ;}

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; OLD below
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

    ; max we can read at once without emptying buffer
    ;const uword MAX_READ = net.MAX_SOCKET_READ
    const ubyte MAX_READ = 255

    ; sockaddr structure for socket 0.
    ; port = port number as unsigned integer
    ; addr = pointer to string of ip or hostname
    sub sockaddr0() {
        uword port
        uword addr
    }

    ; Open socket to port based on
    ; ip address already configured in zero page.
    ; You must call gethostbyname() first.
    sub open(ubyte sock, uword port) {
        ; IPv4
        net.open.ip_ty = net.IP_V4
        net.open.socket_arg0 = lsb(port)
        net.open.socket_arg1 = msb(port)
        net.open.socket = sock
        net.open.socket_ty = net.SOCK_TCP
        net.net_open()
        ; return net.open.res?
    }

    ; create / allocate a new socket
    ; (berkeley calls this 'socket()' but it conflicts with the block)
    ; int socket(int domain, int type, int protocol);
    ; domain = AF_INET/PF_INET
    ; type = SOCK_STREAM (tcp) / SOCK_DGRAM (udp)
    ; protocol = 0
    sub create() -> ubyte {
        ; always return socket 0 for now
        ; in the future we could look through a list for what is free.
        return 0
    }

    ; Cleans up socket.
    sub close(ubyte sock) {
        net.close.socket = sock
        net.net_close()
    }

    ; Polls for socket open for 10 seconds
    ; returning as soon as connected.
    sub poll_open(ubyte sock) -> bool {
        repeat 60 {
            sys.set_irqd()
            net.net_poll()
            sys.clear_irqd()
            if (net.poll.socket[0] & net.SOCK_STAT_CONNECTED) as bool
                return true
            sys.wait(10) ; poll_open timeout/wait
        }
        return false
    }

    ;
    ; Reads directly into buf and returns size.
    ; buf_sz is allegedly a uword but fails with 256?
    ; TODO: leave as ubyte for now.
    ;
    sub recv(ubyte sock, ubyte size, uword buf) -> uword {
        net.recv.socket = sock
        net.recv.buf_sz = size
        net.recv.buf = buf
        sys.set_irqd()
        net.net_recv()
        sys.clear_irqd()
        return net.recv.recv_sz
    }

    ; client assigns local port and attempts tcp connection
    ;int connect(int s, const struct sockaddr *name, socklen_t namelen);
    sub connect(ubyte sockfd) -> uword {
        ;return net.tcpconnect(socket.sockaddr0.addr, socket.sockaddr0.port)
        return $0000
    }

    ; send in smaller chunks to avoid out of memory(?) on esp32
    ; limit chunk size to 1kb
    const uword chunk_size = 1024
    sub send_chunks(ubyte sock, uword buf, uword size) -> uword {
        uword sent_bytes = 0
        net.send.socket = sock

        while size > (sent_bytes + chunk_size)  {
            net.send.buf_sz = chunk_size
            net.send.buf = buf + sent_bytes
            net.net_send()
            if net.send.sent_sz == 0 break
            sent_bytes += net.send.sent_sz
            ; pace sends
            sys.wait(10)
        }
        net.send.buf_sz = size - sent_bytes
        net.send.buf = buf + sent_bytes
        net.net_send()
        sent_bytes += net.send.sent_sz
        return sent_bytes
    }

    ; convenience, sends a single byte
    sub send_byte(ubyte sock, ubyte data) -> ubyte {
        net.send.socket = sock
        net.send.buf_sz = 1
        net.send.buf = &data
        net.net_send()
        return net.send.sent_sz as ubyte
    }

    ; convenience, sends a null terminated string
    sub send_string(ubyte sock, uword data) -> ubyte {
        net.send.socket = sock
        net.send.buf_sz = strings.length(data)
        net.send.buf = data
        net.net_send()
        return net.send.sent_sz as ubyte
    }

    ; lookup DNS or convert IP to bytes in zero page
    ; required before calling open()
    sub gethostbyname(uword name, ubyte size) {
        net.gethostbyname.buf = name
        net.gethostbyname.buf_sz = size
        net.net_gethostbyname()
    }

    ; receive data from a udp socket
    ;ssize_t recvfrom(int sockfd, void *buf, size_t len, int flags,
    ;                 struct sockaddr *src_addr, socklen_t *addrlen);
    sub recvfrom() {
    }

    ; close socket and release resources
    ;alias close = net.socketclose
    ;int close(int sockfd);
;    sub close(ubyte sockfd) {
;        libnet_uci.socketclose(sockfd)
;    }

;    ; resolve hostnames to IPv4 addresses
;    ; sub gethostbyname(uword name, ubyte size) {
;    ;struct hostent * gethostbyname(const char *name);
;    ;struct hostent * gethostbyname2(const char *name, int af);
;    sub gethostbyname() {
;    }

    ; just return a pointer to the status string for now.
    ; this should parse it and return true / false etc.
;    sub status(ubyte sockfd) -> uword {
;        ;return net.uii_status
;        return $0000
;    }
;
;    sub success() -> bool {
;        ;return net.success()
;        return false
;    }

;    ; Open socket to port based on
;    ; ip address already configured in zero page.
;    ; You must call gethostbyname() first.
;    sub open(ubyte sock, uword port) {
;    }


    ; Polls for socket open for 10 seconds
    ; returning as soon as connected.
;    sub poll_open(ubyte sock) -> bool {

    ; send in smaller chunks to avoid out of memory(?) on esp32
;    sub send_chunks(ubyte sock, uword buf, uword size) -> uword {

;    ; convenience, sends a single byte
;    sub send_byte(ubyte sock, ubyte data) -> ubyte {

;    ; convenience, sends a null terminated string
;    sub send_string(ubyte sock, uword data) -> ubyte {

}
