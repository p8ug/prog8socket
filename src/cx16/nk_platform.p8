;
; CX16 specfic bits
;
%import textio

nk {
    const uword recvbufsize = 2048
    sub init() {
        ; use the active drive (that NK was loaded from)
        ;diskio.drivenumber = @($ba)
        txt.iso()
        txt.lowercase()
    }
}
