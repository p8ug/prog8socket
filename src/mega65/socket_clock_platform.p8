;
; The socket library's clock, in jiffies (sixtieths of a second, as the
; C64's): the MEGA65's KERNAL has none (RDTIM reads the time of day), so it
; counts the picture's frames from the VIC-IV's 8-bit count, each frame a
; jiffy at 60 Hz and 6/5 of one at 50 Hz (PAL).
;
; The count must be read at least every 255 frames (4 s), or the time in
; between is lost: socket_megaip's poll() reads it, so any program that
; calls the library (recv(), send() and the waits all poll) keeps it right.
; (netbench read it only at the start and end of a transfer, and showed
; 1 MB in 16 jiffies that took 8.8 s.)
socket_clock {
    %option ignore_unused

    uword jiffy_count
    ubyte jiffy_frame
    ubyte fifths                    ; PAL: fifths of a jiffy left over

    sub jiffies() -> uword {
        ubyte frame = @($d7fa)
        ubyte frames = frame - jiffy_frame
        jiffy_frame = frame
        if @($d06f) & $80 != 0
            jiffy_count += frames               ; 60 Hz
        else {
            uword sixths = (frames as uword) * 6 + fifths
            jiffy_count += sixths / 5
            fifths = lsb(sixths % 5)
        }
        return jiffy_count
    }
}
