; nettestovl2 - as nettestovl, but the socket API in overlay 1 and its
; hardware layer in overlay 2: nearly every socket call goes from one
; overlay to the other (two fetches each way).  The worst case.
;
;   C64U_HOST=192.168.1.64 make run-nettestovl2
;
%overlay 1, socket
%overlay 2, socket_uci_hw
%import nettest
