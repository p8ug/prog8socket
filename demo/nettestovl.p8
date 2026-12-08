;
; nettestovl - the nettest suite (demo/nettest.p8) with the UCI hardware
; layer of the socket library (socket_uci_hw) in a p8p8 overlay (C64: in
; the REU, fetched into $c000-$cfe0 on demand), to see that the library
; works from an overlay and what it costs.  (socket and socket_uci_hw
; together are about 1200 bytes too large for one overlay.)
;
;   C64U_HOST=192.168.1.64 make run-nettestovl
;
%overlay 1, socket_uci_hw
%import nettest
