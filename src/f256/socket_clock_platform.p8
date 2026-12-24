;
; The socket library's clock, in jiffies (1/60 s): the F256 library's,
; which counts the MicroKernel's 8-bit frame counter on.  It must be read
; at least every 255 frames (4 s); socket_f256's poll() does, so a
; program that calls the library keeps it right.
socket_clock {
    %option ignore_unused

    sub jiffies() -> uword {
        return cbm.RDTIM16()
    }
}
