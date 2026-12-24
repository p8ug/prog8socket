;
; Foenix/Wildbits F256 network driver: the F256K2's WizFi360 Wi-Fi module
; (socket_wizfi.p8, over socket_wizfi_port_platform.p8).  p8c (p8p8) only.
;
; The F256K and Jr. have no WizFi360: their network is the MicroKernel's
; (socket_f256.p8), which the *f256k.pgz builds use (demo/f256k).
;
%import socket_wizfi

socket_platform {
    %option ignore_unused
}
