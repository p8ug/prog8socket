;
; soak's hook: something else to do in the middle of a connection, between
; the request and reading the reply.  Here: nothing.  demo/c64mld has the
; one that reads a file from a drive on the same IEC bus as Meatloaf's
; network device (make run-ml-drive-soak).
;
soak_hook {
    %option ignore_unused

    const bool ACTIVE = false
    str why = ""

    sub init() -> bool {
        return true
    }

    ; false (and why) when it failed
    sub between() -> bool {
        return true
    }

    ; counters for the RESULT line (ascii)
    sub stats() -> uword {
        return why
    }
}
