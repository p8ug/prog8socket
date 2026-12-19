;
; C64 network driver: Meatloaf's network device on the IEC bus
; (socket_meatloaf.p8).  This directory comes before src/c64 in -srcdirs
; for the *c64ml.prg builds (Makefile), so the same programs use Meatloaf
; in place of the Ultimate's UCI.
;
%import socket_meatloaf

socket_platform {
    %option ignore_unused
}
