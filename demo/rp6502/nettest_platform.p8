;
; nettest's settings for this target.
;
; FILE_LOG: every line nettest sends to the server's log, the name of each
; test before it runs and the driver's stats after it, also appended to
; FILE_NAME on the disk (filelog.p8).  It survives a hang or a lost
; connection.  Here the results also go to the USB drive (socket.txt).
;
nettest_platform {
    const bool FILE_LOG = true
    str FILE_NAME = "socket.txt"

    const bool SKIP_BAD_HOST = false

    ; true when the driver cannot tell a UDP peer's ports apart (F256K2)
    const bool SKIP_UDP_PEER = false

    ; the most one recv() reads (one RIA call: 512)
    sub read_limit() -> uword {
        return socket.MAX_RECV
    }

    ; IRQ_TICKS: irq_ticks() counts the machine's regular interrupt, the one
    ; that reads the keyboard ("idle polls": how many of them still come
    ; while recv() is called over and over)
    const bool IRQ_TICKS = false
    sub irq_ticks() -> uword {
        return 0
    }
}
