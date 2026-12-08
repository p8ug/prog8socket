;
; C64 network driver: Ultimate Command Interface
; (Commodore 64 Ultimate, Ultimate 64, Ultimate-II+)
;
%import socket_uci

socket_platform {
    %option ignore_unused
    ; where the UCI driver keeps its record of open firmware handles
    ; (socket_features.TRACK_SOCKETS): the cassette buffer, which survives a
    ; program's exit and RUN, and which a reset clears (RAMTAS)
    const uword TRACK_ADDR = $033c
}
