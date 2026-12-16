;
; NETZI.BIN's first page, $A000-$A0FF (64tass): what the Calypso network
; API puts there, in front of the Prog8 library at $A100 (netzi.p8).
;
;   $A000-$A014  the Calypso jump table: net_open, net_close, net_send,
;                net_recv, net_poll, net_gethostbyname, net_caps
;   $A015-$A01A  proposed (not upstream's): net_init, net_info
;   $A0A0-$A0EF  the library's command buffer (no room for it there)
;   $A0F4-$A0FD  the description of the file (our proposal, see the
;                socket library's docs/drivers.md): layout 1, 4 sockets,
;                "ZIMO", the socket feature bits
;   $A0FE-$A0FF  the capability bits: $0001 (the bug fixes' set; a
;                net.bin from elsewhere than the Calypso has that bit)
;
; A Prog8 library starts with a jmp to its start(), which sets up its
; variables (and here finds the modem): every entry calls it the first
; time.  The arguments in zero page ($02-$21, cx16.r0-r15) are kept
; around that call.
;

LIB         = $a100             ; the library: jmp start, then its jump table

* = $a000
            jmp  e_open         ; $a000
            jmp  e_close        ; $a003
            jmp  e_send         ; $a006
            jmp  e_recv         ; $a009
            jmp  e_poll         ; $a00c
            jmp  e_gethostbyname ; $a00f
            jmp  e_caps         ; $a012
            jmp  e_init         ; $a015 (proposed)
            jmp  e_info         ; $a018 (proposed)

e_open      jsr  ensure
            jmp  LIB+3
e_close     jsr  ensure
            jmp  LIB+6
e_send      jsr  ensure
            jmp  LIB+9
e_recv      jsr  ensure
            jmp  LIB+12
e_poll      jsr  ensure
            jmp  LIB+15
e_gethostbyname
            jsr  ensure
            jmp  LIB+18
e_init      jsr  ensure
            jmp  LIB+21
e_info      jsr  ensure
            jmp  LIB+24

; net_caps: the capability bits in $04-$05
e_caps      lda  CAPS
            sta  $04
            lda  CAPS+1
            sta  $05
            rts

; the library's start() the first time, zero page $02-$21 kept around it
ensure      bit  started
            bmi  +
            ldx  #31
-           lda  $02,x
            sta  zp_keep,x
            dex
            bpl  -
            jsr  LIB
            ldx  #31
-           lda  zp_keep,x
            sta  $02,x
            dex
            bpl  -
            lda  #$80
            sta  started
+           rts

started     .byte 0
zp_keep     .fill 32

; the library's command buffer (netzi.cmd): 80 bytes
            .cerror * > $a0a0, "the first page's code is too long"
            .fill $a0a0 - *, 0
CMD         .fill 80

; the socket feature bits (socket_calypso_hw.FEAT_*)
FEAT_SOCK_ERROR  = 1 << 0
FEAT_TCP_SEND    = 1 << 1
FEAT_POLL_SYNC   = 1 << 2
FEAT_OPEN_STATUS = 1 << 4
FEAT_REOPEN      = 1 << 5
FEAT_ERR_NOHOST  = 1 << 9
FEAT_INFO        = 1 << 10
FEAT_INIT        = 1 << 11
FEAT_TCP         = 1 << 14
FEATURES = FEAT_SOCK_ERROR | FEAT_TCP_SEND | FEAT_POLL_SYNC | FEAT_OPEN_STATUS | FEAT_REOPEN | FEAT_ERR_NOHOST | FEAT_INFO | FEAT_INIT | FEAT_TCP

            .fill $a0f4 - *, 0
            .byte 1             ; $a0f4 layout version
            .byte 4             ; $a0f5 sockets
            .byte $5a, $49, $4d, $4f ; $a0f6 implementation: "ZIMO" in ASCII
            .dword FEATURES     ; $a0fa socket feature bits
CAPS        .word $0001         ; $a0fe capability bits
