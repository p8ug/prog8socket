;
; nettest's settings for the F256K / Jr. (the *f256k.pgz builds):
; demo/f256's, but the MicroKernel's UDP.
;
; FILE_LOG is off: the MicroKernel cannot open a file to append to it yet
; (filelog_platform.append).
;
nettest_platform {
    const bool FILE_LOG = false
    str FILE_NAME = "socket.txt"

    const bool SKIP_BAD_HOST = false

    ; the MicroKernel's UDP is not limited like the K2's WizFi360
    const bool SKIP_UDP_PEER = false

    ; the most one recv() reads (the connection's ring)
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
