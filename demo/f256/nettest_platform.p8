;
; nettest's settings for this target.
;
; FILE_LOG is off: the MicroKernel cannot open a file to append to it yet
; (filelog_platform.append).
;
nettest_platform {
    const bool FILE_LOG = false
    str FILE_NAME = "socket.txt"

    const bool SKIP_BAD_HOST = false

    ; the W6100 tells a UDP peer's ports apart (the WizFi360 cannot:
    ; demo/f256wifi)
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
