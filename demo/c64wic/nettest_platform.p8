;
; nettest's settings for the C64 with the WiC64.
;
nettest_platform {
    const bool FILE_LOG = false
    str FILE_NAME = "socket.txt"
    const bool SKIP_BAD_HOST = false

    ; true when the driver cannot tell a UDP peer's ports apart (F256K2)
    const bool SKIP_UDP_PEER = false

    ; the most one recv() reads
    sub read_limit() -> uword {
        return socket.MAX_RECV
    }

    ; IRQ_TICKS: irq_ticks() counts the machine's regular interrupt, the one
    ; that reads the keyboard ("idle polls": how many of them still come
    ; while recv() is called over and over)
    const bool IRQ_TICKS = true
    sub irq_ticks() -> uword {
        return cbm.RDTIM16()
    }
}
