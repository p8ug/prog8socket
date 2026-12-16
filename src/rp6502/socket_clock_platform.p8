;
; The socket library's clock, in jiffies (1/60 s): the RIA's frame
; counter (an 8-bit count, which goes on only with a VGA module), counted
; on here; it must be read at least every 255 frames.
socket_clock {
    %option ignore_unused

    uword jiffy_count
    ubyte jiffy_frame

    sub jiffies() -> uword {
        ubyte frame = rp6502.ria_vsync
        jiffy_count += frame - jiffy_frame
        jiffy_frame = frame
        return jiffy_count
    }
}
