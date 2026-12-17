;
; NETZI.BIN's first page, $A000-$A0FF (64tass): what the Calypso network
; API puts there, in front of the Prog8 library at $A100 (netzi.p8).
;
;   $A000-$A014  the Calypso jump table: net_open, net_close, net_send,
;                net_recv, net_poll, net_gethostbyname, net_caps
;   $A015-$A01A  proposed (not upstream's): net_init, net_info
;   $A0A0-$A0EF  the library's command buffer (no room for it there)
;   $A0F0-$A0F1  proposed: the modem's UART, put there by the loader
;   $A0F4-$A0FD  the description of the file (our proposal, see the
;                socket library's docs/drivers.md): layout 1, 4 sockets,
;                "ZIMO", the socket feature bits
;   $A0FE-$A0FF  the capability bits: $0001 (the bug fixes' set; a
;                net.bin from elsewhere than the Calypso has that bit)
;
; A Prog8 library starts with a jmp to its start(), which sets up its
; variables (and here finds the modem): every entry calls it the first
; time, the arguments in zero page kept around that call.  Of the zero
; page only $02-$21 (cx16.r0-r15, where the arguments and results are)
; changes in a call: what else the library uses (Prog8's scratch
; registers) is put back.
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

e_open      ldx  #3             ; the library's jump table: LIB+3 on
            bra  enter
e_close     ldx  #6
            bra  enter
e_send      ldx  #9
            bra  enter
e_recv      ldx  #12
            bra  enter
e_poll      ldx  #15
            bra  enter
e_gethostbyname
            ldx  #18
            bra  enter
e_init      ldx  #21
            bra  enter
e_info      ldx  #24
            bra  enter

; net_caps: the capability bits in $04-$05
e_caps      lda  CAPS
            sta  $04
            lda  CAPS+1
            sta  $05
            rts

; Every entry but net_caps: the library's routine at LIB+X.  It may use
; zero page $02-$21 (cx16.r0-r15: the arguments and results) and Prog8's
; scratch registers, $22-$23 and $7a-$7f.  Those are the caller's (a C
; program's stack pointer is at $22): swapped out around the call.
enter       stx  vec
            jsr  swap
            jsr  ensure
            jsr  call
swap        ldx  #5             ; $7a-$7f <-> keep+2
-           lda  $7a,x
            ldy  keep+2,x
            sta  keep+2,x
            sty  $7a,x
            dex
            bpl  -
            ldx  #1             ; $22-$23 <-> keep
-           lda  $22,x
            ldy  keep,x
            sta  keep,x
            sty  $22,x
            dex
            bpl  -
            rts
call        jmp  (vec)

; the library's start() the first time, the arguments ($02-$18) kept on
; the stack around it
ensure      bit  started
            bmi  +
            ldx  #$18-$02
-           lda  $02,x
            pha
            dex
            bpl  -
            jsr  LIB
            ldx  #0
-           pla
            sta  $02,x
            inx
            cpx  #$18-$02+1
            bne  -
            dec  started        ; $ff: started
+           rts

vec         .word LIB
started     .byte 0
keep        .fill 8

; the library's command buffer (netzi.cmd): 80 bytes
            .cerror * > $a0a0, "the first page's code is too long"
            .fill $a0a0 - *, 0
CMD         .fill 80

            .cerror * > $a0f0, "the first page's code is too long"

; the modem's UART (proposed, FEAT_UART_ADDR): the loader may put its
; address here before the first call (e.g. from NET.CFG), 0: look for it
UART_ADDR   .word 0
            .fill 2, 0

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
FEAT_SEND_STATUS = 1 << 19
FEAT_UART_ADDR   = 1 << 20
FEATURES = FEAT_SOCK_ERROR | FEAT_TCP_SEND | FEAT_POLL_SYNC | FEAT_OPEN_STATUS | FEAT_REOPEN | FEAT_ERR_NOHOST | FEAT_INFO | FEAT_INIT | FEAT_TCP | FEAT_SEND_STATUS | FEAT_UART_ADDR

            .fill $a0f4 - *, 0
            .byte 1             ; $a0f4 layout version
            .byte 4             ; $a0f5 sockets
            .byte $5a, $49, $4d, $4f ; $a0f6 implementation: "ZIMO" in ASCII
            .dword FEATURES     ; $a0fa socket feature bits
CAPS        .word $0001         ; $a0fe capability bits
