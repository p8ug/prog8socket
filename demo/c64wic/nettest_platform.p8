;
; nettest's settings for the C64 with the WiC64.
;
nettest_platform {
    const bool FILE_LOG = false
    str FILE_NAME = "socket.txt"
    const bool SKIP_BAD_HOST = false

    ; the most one recv() reads
    sub read_limit() -> uword {
        return socket.MAX_RECV
    }
}
