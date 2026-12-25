;
; Foenix/Wildbits F256K2 network driver for the *f256wifi.pgz builds: its
; WizFi360 Wi-Fi module (socket_wizfi.p8, over socket_wizfi_port_platform.p8)
; in place of the W6100.  This directory comes before src/f256 in -srcdirs
; (Makefile).
;
%import socket_wizfi

socket_platform {
    %option ignore_unused
}
