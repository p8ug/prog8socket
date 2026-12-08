;
; C128 network driver: Ultimate Command Interface
; (Commodore 64 Ultimate, Ultimate 64, Ultimate-II+)
;
%import socket_uci

socket_platform {
    %option ignore_unused
    ; where the UCI driver keeps its record of open firmware handles
    ; (socket_features.TRACK_SOCKETS): the C128's cassette buffer
    const uword TRACK_ADDR = $0b00
}
