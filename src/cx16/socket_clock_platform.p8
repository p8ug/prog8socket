;
; The socket library's clock, in jiffies (1/60 s): the KERNAL's jiffy
; clock.
socket_clock {
    %option ignore_unused

    sub jiffies() -> uword {
        return cbm.RDTIM16()
    }
}
