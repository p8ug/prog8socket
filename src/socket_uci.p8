;
; Minimalist socket module
; Uses libnet_uci which currently supports:
;   - Ultimate64 & 1541 Ultimate II+ command interface (UCI)
;     (see: https://github.com/GideonZ/1541u-documentation/blob/master/command_interface.rst )
;
; Up to N sockets can be used in theory, but NOT YET.
; Only socket 0 is currently supported.
;

%import strings

; hardware layer
%import netdrv_uci

;
; Berkeley Sockets (partial) compatibility layer.
;
socket {
    %option ignore_unused

    ; max we can read at once without emptying buffer
    const uword MAX_READ = net.MAX_SOCKET_READ

    ; sockaddr structure for socket 0.
    ; port = port number as unsigned integer
    ; addr = pointer to string of ip or hostname
    sub sockaddr0() {
        uword port
        uword addr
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

    ; associate a socket id/number with a socket structure (ip/port)
    ;int bind(int s, const struct sockaddr *addr, socklen_t addrlen);
    sub bind(ubyte sockfd, ubyte sockaddrnum) {
        ; currently do nothing. (sockfd 0 is sockaddr0 for now)
    }

    ; server side puts tcp socket in listening state.
    ;int listen(int s, int backlog);
    sub listen() {
    }

    ; client assigns local port and attempts tcp connection
    ;int connect(int s, const struct sockaddr *name, socklen_t namelen);
    sub connect(ubyte sockfd) -> uword {
        return net.tcpconnect(socket.sockaddr0.addr, socket.sockaddr0.port)
    }

    ; server side accepts incoming request creating new socket
    ;int accept(int s, struct sockaddr *addr, socklen_t *addrlen);
    sub accept() {
    }

    ; send data on a tcp socket
    alias send = socket.send_chunks
    ;sub sendXX(ubyte sock, uword buf, uword size) -> uword {
;    sub send(ubyte sockfd, uword buff, uword size) -> uword {
;        return send_chunks(sockfd, buff, size)
;    }

    ; send in small chunks as UCI buffers are limited to 1 page?
    ; limit chunk size to 252 bytes
    const ubyte chunk_size = 252
    sub send_chunks(ubyte sockfd, uword buf, uword size) -> uword {
        uword sent_bytes = 0
        uword bufptr = buf
        uword send_size = chunk_size
        uword sent = 0

        while size > (sent_bytes + chunk_size)  {
            bufptr = buf + sent_bytes
            sent = net.socketwrite(sockfd, bufptr, send_size as ubyte)
            if sent == 0 or sent == net.NET_ERROR
                return sent_bytes
            sent_bytes += sent
        }
        ; send remaining bytes
        send_size = size - sent_bytes
        bufptr = buf + sent_bytes
        sent = net.socketwrite(sockfd, bufptr, send_size as ubyte)
        if sent != net.NET_ERROR
            sent_bytes += sent
        return sent_bytes
    }

    ; convenience function to write a single byte
    sub send_byte(ubyte socketid, ubyte value) -> uword {
        ubyte[2] temp
        temp[0] = value
        temp[1] = 0
        return send_chunks(socketid, temp, 1)
    }

    ; convenience function to write a null terminated string
    sub send_string(ubyte socketid, uword buff) -> uword {
        return send_chunks(socketid, buff, strings.length(buff))
    }

    ; receive data from a tcp socket
    alias recv = net.socketread
    ; sub recvXX(ubyte sock, ubyte size, uword buf) -> uword {
;    sub recv() {
;    }

    ; send data on a udp socket
    ;ssize_t sendto(int sockfd, const void *buf, size_t len, int flags,
    ;               const struct sockaddr *dest_addr, socklen_t addrlen);
    sub sendto() {
    }

    ; receive data from a udp socket
    ;ssize_t recvfrom(int sockfd, void *buf, size_t len, int flags,
    ;                 struct sockaddr *src_addr, socklen_t *addrlen);
    sub recvfrom() {
    }

    ; close socket and release resources
    alias close = net.socketclose
    ;int close(int sockfd);
;    sub close(ubyte sockfd) {
;        libnet_uci.socketclose(sockfd)
;    }

    ; resolve hostnames to IPv4 addresses
    ; sub gethostbyname(uword name, ubyte size) {
    ;struct hostent * gethostbyname(const char *name);
    ;struct hostent * gethostbyname2(const char *name, int af);
    sub gethostbyname() {
    }

    ; resolve IPv4 addresses to hostnames
    ;struct hostent *gethostbyaddr(const void *addr, socklen_t len, int type);
    sub gethostbyaddr() {
    }

    ; resolve IPv4/IPv6 address info
    ;int getaddrinfo(const char *hostname, const char *service,
    ;                const struct addrinfo *hints, struct addrinfo **res);
    sub getaddrinfo() {
    }

    ; free resources from getaddrinfo()
    ;void freeaddrinfo(struct addrinfo *ai);
    sub freeaddrinfo() {
    }

    ; wait for a socket to be available for read/write or errors
    ;int retval = select(max_fd + 1, &read_fds, NULL, NULL, &tv);
    sub select() {
    }

    ; check the status of a set of sockets for read/write or errors
    ;int poll(struct pollfd *fds, nfds_t nfds, int timeout);
    sub poll() {
    }

    ; get the current socket option values of a socket
    ;int getsockopt(int sockfd, int level, int optname, void *optval, socklen_t *optlen);
    sub getsockopt() {
    }

    ; set the current socket option values of a socket
    ;int setsockopt(int sockfd, int level, int optname, const void *optval, socklen_t optlen);
    sub setsockopt() {
    }


    ; just return a pointer to the status string for now.
    ; this should parse it and return true / false etc.
    sub status(ubyte sockfd) -> uword {
        return net.uii_status
    }

    sub success() -> bool {
        return net.success()
    }

    ; Open socket to port based on
    ; ip address already configured in zero page.
    ; You must call gethostbyname() first.
    sub open(ubyte sock, uword port) {
    }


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
