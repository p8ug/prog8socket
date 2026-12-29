;
; nettest's settings for the C64 with Meatloaf.
;
; FILE_LOG: here the "file" is a second connection to the test server,
; through the Ultimate's UCI (filelog_platform.p8 in this directory), so
; every test's name and the driver's state reach the server even when the
; Meatloaf connection under test is what fails.
;
nettest_platform {
    const bool FILE_LOG = true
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
