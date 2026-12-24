;
; The F256K2's WizFi360 port: the byte transport under socket_wizfi.p8.
;
; Two registers in I/O page 0 (MMU_IO_CTRL, $0001, is set to 0 for each
; access and put back):
;   $DD80  status: bit 1 nothing received, bit 2 room to send (bits 5
;          and 7 change too: not known what they mean; $84 was read with
;          the receive FIFO full, $24 and $26 otherwise, but bit 7 is also
;          set with nothing arriving)
;   $DD81  data: a byte received (read), a byte to send (write)
;
; Measured on a K2 (2026-12-24): 115200 baud, 8N1; the receive FIFO
; holds 2047 bytes and what comes when it is full is lost.  Nothing
; holds the module back (its RTS/CTS flow control on made no difference),
; so the driver must read at least every 0.17 s while data comes.
;

socket_wizfi_port {
    %option ignore_unused

    &ubyte CTRL = $dd80
    &ubyte DATA = $dd81
    const ubyte RX_EMPTY = %00000010
    const ubyte TX_EMPTY = %00000100

    ; the speed, for driver_info()
    str speed_name = iso:"115200"

    ; bytes put() gave up on: no room to send for a second
    uword stalls

    ; nothing to set up: the module is always there on a K2
    sub init() -> bool {
        stalls = 0
        return true
    }

    ; Bytes from the receive FIFO into buf, until it is empty or `limit`
    ; came; returns the count.  About 25 cycles a byte.
    asmsub read(uword buf @R0, ubyte limit @X) clobbers(A, X) -> ubyte @Y {
        %asm {{
            lda  $01
            pha
            stz  $01
            ldy  #0
            cpx  #0
            beq  _done
_loop       lda  p8b_socket_wizfi_port.p8v_CTRL
            and  #2
            bne  _done
            lda  p8b_socket_wizfi_port.p8v_DATA
            sta  (cx16.r0),y
            iny
            dex
            bne  _loop
_done       pla
            sta  $01
            rts
        }}
    }

    ; is there room to send a byte?
    asmsub can_write() clobbers(X) -> bool @A {
        %asm {{
            lda  $01
            pha
            stz  $01
            lda  p8b_socket_wizfi_port.p8v_CTRL
            and  #4
            beq  +
            lda  #1
+           tax
            pla
            sta  $01
            txa
            rts
        }}
    }

    ; send one byte: only after can_write() said there is room
    asmsub write(ubyte b @A) clobbers(X) {
        %asm {{
            ldx  $01
            stz  $01
            sta  p8b_socket_wizfi_port.p8v_DATA
            stx  $01
            rts
        }}
    }
}
