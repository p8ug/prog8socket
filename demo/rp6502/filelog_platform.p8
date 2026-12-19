;
; filelog's append on the RP6502: diskio's own.
;

%import diskio
%import strings

filelog_platform {
    %option ignore_unused

    ubyte[1] lf = [10]

    ; start a new log file (deletes an old one): false when it cannot be
    ; written
    sub start(uword name) -> bool {
        diskio.delete(name)
        if not diskio.f_open_w(name)
            return false
        diskio.f_close_w()
        return true
    }

    ; append text and a LF to the file: false when it failed
    sub append(uword name, uword text) -> bool {
        if not diskio.f_open_w_append(name)
            return false
        bool ok = diskio.f_write(text, strings.length(text)) and diskio.f_write(&lf, 1)
        diskio.f_close_w()
        return ok
    }
}
