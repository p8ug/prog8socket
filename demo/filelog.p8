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
; Writes ascii as it gets it; convert petscii text first
; (socket.to_ascii).  The append itself is the target's
; (filelog_platform.p8).
;

%import diskio
%import strings
%import filelog_platform

filelog {
    %option ignore_unused

    bool active
    str name = "?" * 20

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
        if not filelog_platform.append(name, text)
            active = false
        return active
    }
}
