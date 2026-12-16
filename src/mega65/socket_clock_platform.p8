;
; The socket library's clock, in jiffies: the MEGA65's KERNAL has none
; (RDTIM reads the time of day), so it counts the picture's frames (50 a
; second in PAL), from the VIC-IV's 8-bit count; it must be read at least
; every 255 frames.
socket_clock {
    %option ignore_unused

    uword jiffy_count
    ubyte jiffy_frame

    sub jiffies() -> uword {
        ubyte frame = @($d7fa)
        jiffy_count += frame - jiffy_frame
        jiffy_frame = frame
        return jiffy_count
    }
}
