;
; C64 network driver: the WiC64 on the user port (socket_wic64.p8).  This
; directory comes before src/c64 in -srcdirs for the *c64wic.prg builds
; (Makefile), so the same programs use the WiC64 in place of the
; Ultimate's UCI (also in VICE: -userportdevice 23).
;
%import socket_wic64

socket_platform {
    %option ignore_unused
}
