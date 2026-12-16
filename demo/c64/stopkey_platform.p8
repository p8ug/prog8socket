;
; The stop key of the demos (soak): RUN/STOP.
;
stopkey {
    %option ignore_unused

    ; is it held down now?
    sub pressed() -> bool {
        return cbm.STOP2()
    }
}
