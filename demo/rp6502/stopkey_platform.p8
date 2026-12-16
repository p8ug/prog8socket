;
; The stop key of the demos (soak): Escape (or Ctrl-C), on the console's
; keyboard or a terminal; other keys are read and dropped.
;
stopkey {
    %option ignore_unused

    ; was it pressed since the last call?
    sub pressed() -> bool {
        bool none
        ubyte key
        repeat {
            none, key = cbm.GETIN()
            if none
                return false
            if key == 27 or key == 3
                return true
        }
    }
}
