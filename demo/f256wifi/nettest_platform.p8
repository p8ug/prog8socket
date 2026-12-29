;
; nettest's settings for the F256K2's WizFi360 (the *f256wifi.pgz builds):
; demo/f256's, but the two UDP tests the module cannot pass skip.
;
; FILE_LOG is off: the MicroKernel cannot open a file to append to it yet
; (filelog_platform.append).
;
nettest_platform {
    const bool FILE_LOG = false
    str FILE_NAME = "socket.txt"

    const bool SKIP_BAD_HOST = false

    ; The F256K2's WizFi360 firmware cannot do two UDP things: it reports
    ; every datagram as coming from the connected port (so other ports are
    ; not filtered out), and UDP sockets to the same host and port share one
    ; link.  The two tests of them skip (udp wrong port, udp multi 3).
    const bool SKIP_UDP_PEER = true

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
