;
; Foenix F256K / Jr. network driver: the TinyCore MicroKernel's TCP and
; UDP (socket_f256.p8).  This directory comes before src/f256 in -srcdirs
; for the *f256k.pgz builds (Makefile), so the same programs use the
; MicroKernel in place of the F256K2's WizFi360.
;
%import socket_f256

socket_platform {
    %option ignore_unused
}
