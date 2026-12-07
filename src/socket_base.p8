;
; Common, driver agnostic, socket information
;

socket_base {

    ; error codes
    const uword NET_CLOSED              = $fffd
    const uword NET_ERROR               = $fffe
    const uword NET_NODATA              = $ffff

    ; errno variable
    ; EBADF
    ; ECONNREFUSED
    ; ETIMEDOUT
    ; EWOULDBLOCK
    ; EINVAL

    ; struct sockaddr_in {
    ;     uword sin_port
    ;     ubyte[4] sin_addr
    ;     pointer sin_host
    ; }

    ; MAX_SOCKETS
    ; tracking arrays for socket state
    ; STATE_CLOSED
    ; STATE_OPEN
    ; STATE_CONNECTED
    ; STATE_LISTENING
    ; const SOCK_STREAM
    ; const SOCK_DGRAM

    ; sub alloc_fd()
    ; sub free_fd(ubyte sockfd)
    ; is_valid(ubyte sockfd)

    ; sub htons(uword) (does lsb/msb swap)
    ; sub ntohs(uword) (does lsb/msb swap)
    ; sub inet_aton(str ip_str, ^^ubyte ip_out)
    ; sub inet_ntoa(^^ubyte ip_in, str out_buf)

    ; sub send_all(ubyte sockfd, uword buf, uword size)
    ; sub send_chunks()
    ; sub send_byte(ubyte sockfd, ubyte value)
    ; sub send_string(ubyte sockfd, str text)
    ; sub recv_line(ubyte sockfd, uword buf, uword maxlen)



    ; const AF_INET

}
