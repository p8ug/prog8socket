;
; filelog - a log file that survives a hang or a lost connection.
;
; Every line is appended with its own open, write and close, so the file
; holds everything up to the last line written even when the program
; stops in the middle of something.  For the X16: 'caly download
; socket.txt' gets it from the SD card.
;
;   filelog.start("socket.txt")     a new file (deletes an old one)
;   filelog.line(text)              appends text (ascii) and a LF
;
; Uses logical file 12 and the drive in diskio.drivenumber.  Writes ascii
; as it gets it; convert petscii text first (socket.to_ascii).
;

%import diskio
%import strings

filelog {
    %option ignore_unused

    const ubyte LFN = 12
    const ubyte SECONDARY = 12

    bool active
    str name = "?" * 20
    str opener = "?" * 26           ; "name,s,a"

    ; start a new log file: false when it cannot be written (no file log)
    sub start(str filename) -> bool {
        active = false
        void strings.copy(filename, name)
        diskio.delete(name)
        if not diskio.f_open_w(name)
            return false
        diskio.f_close_w()
        active = true
        return true
    }

    ; append one line; false (and no more lines) when it failed
    sub line(uword text) -> bool {
        if not active
            return false
        void strings.copy(name, opener)
        void strings.append(opener, ",s,a")
        cbm.SETNAM(strings.length(opener), opener)
        cbm.SETLFS(LFN, diskio.drivenumber, SECONDARY)
        void cbm.OPEN()
        if_cs {
            cbm.CLOSE(LFN)
            active = false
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
