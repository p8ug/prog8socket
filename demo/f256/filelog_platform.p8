;
; filelog's append on the F256: there is none.  The MicroKernel's "open
; for append" is not written yet, so a log on the SD card would have to be
; read and written whole for every line.
;

%import diskio
%import strings

filelog_platform {
    %option ignore_unused

    ; start a new log file (deletes an old one): false when it cannot be
    ; written
    sub start(uword name) -> bool {
        diskio.delete(name)
        if not diskio.f_open_w(name)
            return false
        diskio.f_close_w()
        return true
    }

    ; append text and a LF to the file: false, always
    sub append(uword name, uword text) -> bool {
        return false
    }
}
