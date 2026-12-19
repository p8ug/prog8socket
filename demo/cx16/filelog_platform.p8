;
; filelog's append on the Commodores: the KERNAL's ",s,a", on logical
; file 12 and the drive in diskio.drivenumber.
;

%import diskio
%import strings

filelog_platform {
    %option ignore_unused

    const ubyte LFN = 12
    const ubyte SECONDARY = 12
    str opener = "?" * 26           ; "name,s,a"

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
        void strings.copy(name, opener)
        void strings.append(opener, ",s,a")
        cbm.SETNAM(strings.length(opener), opener)
        cbm.SETLFS(LFN, diskio.drivenumber, SECONDARY)
        void cbm.OPEN()
        if_cs {
            cbm.CLOSE(LFN)
            return false
        }
        void cbm.CHKOUT(LFN)
        uword p = text
        while @(p) != 0 {
            cbm.CHROUT(@(p))
            p++
        }
        cbm.CHROUT($0a)
        cbm.CLRCHN()
        cbm.CLOSE(LFN)
        return true
    }
}
