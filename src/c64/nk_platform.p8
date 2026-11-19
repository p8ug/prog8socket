;
; C64 specfic bits
;
nk {
    const uword recvbufsize = 10000
    sub init() {
        ; use the active drive (that NK was loaded from)
        diskio.drivenumber = @($ba)
    }
}
