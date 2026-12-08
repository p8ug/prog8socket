;
; xmemtestovl - demo/xmemtest.p8 with its download and check code (and
; xstream) in an overlay: the overlays and the stream share the REU, and
; the overlay is fetched again after the stream was filled.
;
;   C64U_HOST=192.168.1.64 make run-xmemtestovl
;
%overlay 1, xwork, xstream
%import xmemtest
