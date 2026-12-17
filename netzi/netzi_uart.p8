;
; NETZI.BIN's UART: a copy of src/cx16/socket_uart_platform.p8 (the
; TL16C2550 on the Commander X16 serial / WiFi card), kept apart so the
; socket_zimodem driver stays as it is while NETZI.BIN is new (an A/B
; test of the two).  The one change: a library may not keep variables
; in zero page, so base is an ordinary variable, and each routine copies
; it into P8ZP_SCRATCH_W2 for the indirect accesses.
;
; Polled, no interrupts.  Register 0 is only ever written with sta (zp):
; an indexed store may read the address first, and reading register 0
; takes a byte out of the receive FIFO.
;

netzi_uart {
    %option ignore_unused

    ; the UART in use: 0 until init() sets it
    uword base

    ; where expansion cards' I/O can be, in steps of 8; $9FB0-$9FBF is
    ; left out (the emulator's debug registers)
    const uword SCAN_FIRST = $9f60
    const uword SCAN_LAST = $9ff8

    const ubyte RBR = 0                     ; receive (read)
    const ubyte THR = 0                     ; transmit (write)
    const ubyte DLL = 0                     ; divisor low (DLAB)
    const ubyte IER = 1
    const ubyte DLM = 1                     ; divisor high (DLAB)
    const ubyte FCR = 2                     ; FIFO control (write)
    const ubyte LCR = 3
    const ubyte MCR = 4
    const ubyte LSR = 5
    const ubyte MSR = 6

    const ubyte LSR_DR = %00000001          ; data ready
    const ubyte LSR_OE = %00000010          ; overrun: bytes were lost
    const ubyte LSR_THRE = %00100000        ; room to transmit
    const ubyte LSR_TEMT = %01000000        ; everything sent, to the last bit
    const ubyte MSR_CTS = %00010000         ; the other side lets us send

    ; MCR bit 3 (OUT2) stays off in both: it would pull the card's option
    ; pin A low (ZiModem back to command mode) and enable the INT output
    const ubyte MCR_AUTO = $27              ; DTR, RTS, OUT1, auto RTS/CTS
    const ubyte MCR_MANUAL = $03            ; DTR, RTS on; CTS not looked at

    ; divisors for the card's 14.7456 MHz clock: 14745600 / (16 * baud)
    const uword B921600 = 1
    const uword B460800 = 2
    const uword B230400 = 4
    const uword B115200 = 8
    const uword B57600 = 16
    const uword B38400 = 24
    const uword B19200 = 48
    const uword B9600 = 96
    const uword B4800 = 192
    const uword B2400 = 384
    const uword B1200 = 768
    const uword B300 = 3072

    ; overruns seen by can_read() (diagnostics: should stay 0 with RTS/CTS)
    uword overruns
    ; bytes put() gave up on: no room to send for a second (CTS off)
    uword stalls

    asmsub reg(ubyte r @Y) -> ubyte @A {
        %asm {{
            lda  p8v_base
            sta  P8ZP_SCRATCH_W2
            lda  p8v_base+1
            sta  P8ZP_SCRATCH_W2+1
            lda  (P8ZP_SCRATCH_W2),y
            rts
        }}
    }

    asmsub set_reg(ubyte r @Y, ubyte value @A) {
        %asm {{
            pha
            lda  p8v_base
            sta  P8ZP_SCRATCH_W2
            lda  p8v_base+1
            sta  P8ZP_SCRATCH_W2+1
            pla
            cpy  #0
            bne  +
            sta  (P8ZP_SCRATCH_W2)  ; register 0: no index, no read first
            rts
+           sta  (P8ZP_SCRATCH_W2),y
            rts
        }}
    }

    ; the first UART at or after `from` (SCAN_FIRST for all), or 0.  The
    ; next one: find(found + 8).
    sub find(uword from) -> uword {
        ; every one is at $9fxx: only the low byte counts ($9ff8 + 8 is
        ; $a000, low byte 0: the end)
        uword keep = base
        ubyte at = lsb(from)
        while at >= lsb(SCAN_FIRST) {
            if at < $b0 or at > $b8 {
                base = mkword($9f, at)
                if detect() {
                    base = keep
                    return mkword($9f, at)
                }
            }
            at += 8
        }
        base = keep
        return 0
    }

    ; is there a 16550 at base?  The high nybble of IER and bits 6-7 of
    ; MCR always read 0 (as Prog8's serial.detect_uarts()).
    sub detect() -> bool {
        sys.set_irqd()
        set_reg(IER, $f0)
        bool found = (reg(IER) & $f0) == 0
        set_reg(IER, 0)
        if found {
            set_reg(MCR, $ff)
            found = reg(MCR) == $3f
            set_reg(MCR, 0)
        }
        sys.clear_irqd()
        return found
    }

    ; use the UART at addr: 8N1 at the given divisor, FIFOs on and emptied,
    ; automatic RTS/CTS, DTR and RTS on, no interrupts.  False when there
    ; is no UART there.
    sub init(uword addr, uword divisor) -> bool {
        base = addr
        if not detect()
            return false
        set_reg(LCR, $80)                   ; DLAB
        set_reg(DLL, lsb(divisor))
        set_reg(DLM, msb(divisor))
        set_reg(LCR, $03)                   ; 8N1
        set_reg(FCR, $87)                   ; FIFOs on, both emptied, trigger 8
        set_reg(MCR, MCR_AUTO)
        set_reg(IER, 0)
        overruns = 0
        stalls = 0
        return true
    }

    ; wait until everything put() gave is on the wire, e.g. before a new
    ; speed (at most a second: the 16 byte FIFO takes 32 jiffies at 300)
    sub flush() {
        uword t0 = cbm.RDTIM16()
        while reg(LSR) & LSR_TEMT == 0 {
            if cbm.RDTIM16() - t0 > 60
                return
        }
    }

    ; a new speed (divisor), the rest as init() left it
    sub set_divisor(uword divisor) {
        ubyte line = reg(LCR)
        set_reg(LCR, line | $80)            ; DLAB
        set_reg(DLL, lsb(divisor))
        set_reg(DLM, msb(divisor))
        set_reg(LCR, line)
    }

    ; Read bytes into buf from position `count` on, as fast as they come,
    ; until the count reaches `limit`, or (to_lf) a line feed came, or none
    ; comes for about 2 ms; returns the new count.  Interrupts are off
    ; meanwhile: at 460800 baud and up the 16 byte FIFO fills before the
    ; KERNAL's interrupt is done.  About 40 cycles a byte, so 921600 baud
    ; (88 cycles a byte at 8 MHz) keeps up.  Overruns are counted.
    asmsub burst(uword buf @R0, ubyte count @Y, ubyte limit @X, bool to_lf @Pc) clobbers(A, X) -> ubyte @Y {
        %asm {{
            lda  #0
            rol  a                  ; to_lf (carry)
            sta  cx16.r3H
            stx  cx16.r3L
            php
            sei
            lda  p8v_base           ; W2 = the UART (register 0)
            sta  P8ZP_SCRATCH_W2
            lda  p8v_base+1
            sta  P8ZP_SCRATCH_W2+1
            lda  p8v_base           ; R1 = the line status register
            clc
            adc  #5
            sta  cx16.r1
            lda  p8v_base+1
            adc  #0
            sta  cx16.r1+1
            cpy  cx16.r3L
            beq  _done
_next       lda  #5                 ; quiet: 5 x 256 polls (~2 ms at 8 MHz)
            sta  cx16.r2L
            ldx  #0
_poll       lda  (cx16.r1)
            bit  #%00000010         ; overrun?
            bne  _overrun
_status     lsr  a                  ; data ready -> carry
            bcs  _byte
            dex
            bne  _poll
            dec  cx16.r2L
            bne  _poll
_done       plp
            rts
_byte       lda  (P8ZP_SCRATCH_W2)         ; the byte (register 0)
            sta  (cx16.r0),y
            iny
            cpy  cx16.r3L
            beq  _done
            cmp  #10
            bne  _next
            ldx  cx16.r3H
            beq  _next
            bra  _done
_overrun    inc  p8v_overruns
            bne  _status
            inc  p8v_overruns+1
            bra  _status
        }}
    }

    ; For ZiModem: send an XON and read the answer in one go, with
    ; interrupts off from before the XON (the X16's interrupt, reading the
    ; keyboard over I2C, can take longer than the 16 byte FIFO lasts at the
    ; higher speeds): lines up to one that starts with '[', a packet
    ; header "[ id size crc8 ]", then exactly size bytes.  Waits about
    ; 20 ms for the first byte, stops when none comes for about 2 ms or buf
    ; holds 255.  Returns the count (0: no answer).  The size is parsed here
    ; (about 150 cycles: the FIFO's 16 bytes last 1400 at 921600 baud).
    ; The wait for room to send comes first, interrupts still on, and ends
    ; after about 0.1 s (counted in stalls, returns 0): a UART that stopped
    ; sending must not freeze the X16 with interrupts off.  (Not expected:
    ; the driver has auto_flow(false), so CTS does not hold it back.)
    asmsub xon_answer(uword buf @R0) clobbers(A, X) -> ubyte @Y {
        %asm {{
            lda  p8v_base           ; R1 = the line status register
            clc
            adc  #5
            sta  cx16.r1
            lda  p8v_base+1
            adc  #0
            sta  cx16.r1+1
            ldx  #0                 ; 65536 polls (~0.1 s at 8 MHz)
            ldy  #0
-           lda  (cx16.r1)          ; room to send?
            and  #%00100000
            bne  _room
            dey
            bne  -
            dex
            bne  -
            inc  p8v_stalls         ; none (Y = 0: no answer)
            bne  +
            inc  p8v_stalls+1
+           rts
_room       php
            sei
            lda  p8v_base           ; W2 = the UART (register 0)
            sta  P8ZP_SCRATCH_W2
            lda  p8v_base+1
            sta  P8ZP_SCRATCH_W2+1
            lda  #$11               ; XON
            sta  (P8ZP_SCRATCH_W2)
            ldy  #0
            sty  cx16.r3L           ; where the current line starts
            lda  #255
            sta  cx16.r3H           ; stop at this count (255: no header yet)
            lda  #40                ; the first byte: 40 x 256 polls (~20 ms)
            sta  cx16.r2L
            ldx  #0
            bra  _poll
_next       lda  #5                 ; quiet: 5 x 256 polls (~2 ms at 8 MHz)
            sta  cx16.r2L
            ldx  #0
_poll       lda  (cx16.r1)
            bit  #%00000010         ; overrun?
            bne  _overrun
_status     lsr  a                  ; data ready -> carry
            bcs  _byte
            dex
            bne  _poll
            dec  cx16.r2L
            bne  _poll
_done       plp
            rts
_byte       lda  (P8ZP_SCRATCH_W2)         ; the byte (register 0)
            sta  (cx16.r0),y
            iny
            cpy  cx16.r3H
            beq  _done              ; the packet is complete (or buf is full)
            cmp  #10
            bne  _next
            ldx  cx16.r3H           ; a line ended: in a packet's bytes?
            cpx  #255
            bne  _next
            sty  cx16.r4L           ; the count
            ldy  cx16.r3L
            lda  (cx16.r0),y
            cmp  #'['
            bne  _otherline
            iny                     ; "[ id size crc8 ]": skip to size
            jsr  _spaces
            jsr  _digits
            jsr  _spaces
            stz  cx16.r4H           ; size
_size       lda  (cx16.r0),y
            sec
            sbc  #'0'
            cmp  #10
            bcs  _gotsize
            sta  cx16.r5H
            lda  cx16.r4H           ; size * 10 + digit
            asl  a
            sta  cx16.r5L
            asl  a
            asl  a
            clc
            adc  cx16.r5L
            adc  cx16.r5H
            sta  cx16.r4H
            iny
            bra  _size
_gotsize    ldy  cx16.r4L
            lda  cx16.r4L
            clc
            adc  cx16.r4H
            bcc  +
            lda  #255               ; more than buf holds: stop when full
+           sta  cx16.r3H
            cpy  cx16.r3H
            beq  _done              ; an empty packet
            bra  _next
_otherline  ldy  cx16.r4L           ; NO CARRIER etc.: the next line
            sty  cx16.r3L
            bra  _next
_overrun    inc  p8v_overruns
            bne  _status
            inc  p8v_overruns+1
            bra  _status
_spaces     lda  (cx16.r0),y
            cmp  #' '
            bne  +
            iny
            bra  _spaces
+           rts
_digits     lda  (cx16.r0),y
            sec
            sbc  #'0'
            cmp  #10
            bcs  +
            iny
            bra  _digits
+           rts
        }}
    }

    ; automatic RTS/CTS on (the default), or off: RTS stays on and CTS is
    ; not looked at, for a peer that does not drive its RTS (ZiModem with
    ; XON/XOFF flow control)
    sub auto_flow(bool on) {
        set_reg(MCR, if on MCR_AUTO else MCR_MANUAL)
    }

    ; is the other side's RTS (our CTS) on?
    sub cts() -> bool {
        return reg(MSR) & MSR_CTS != 0
    }

    sub can_read() -> bool {
        ubyte s = reg(LSR)
        if s & LSR_OE != 0
            overruns++
        return s & LSR_DR != 0
    }

    ; the next byte: only after can_read() said there is one
    sub get() -> ubyte {
        return reg(RBR)
    }

    ; send one byte, waiting for room (and for CTS).  After a second
    ; without room the byte is dropped and counted in stalls (False): a
    ; peer that holds CTS off must not hang the program.
    sub put(ubyte b) -> bool {
        return write(&b, 1)
    }

    ; Send size bytes: 16 (the FIFO) each time the transmit FIFO is empty;
    ; the UART holds them while the modem says wait (automatic RTS/CTS).
    ; False when there was no room for about a second (counted in stalls).
    asmsub write(uword buf @R0, uword size @R1) clobbers(A, X, Y) -> bool @Pc {
        %asm {{
            lda  p8v_base           ; W2 = the UART (register 0: THR)
            sta  P8ZP_SCRATCH_W2
            lda  p8v_base+1
            sta  P8ZP_SCRATCH_W2+1
            clc                     ; R2 = the line status register
            lda  p8v_base
            adc  #5
            sta  cx16.r2
            lda  p8v_base+1
            adc  #0
            sta  cx16.r2+1
_chunk      lda  cx16.r1
            ora  cx16.r1+1
            beq  _done
            lda  #8                 ; 8 x 65536 polls: about a second
            sta  cx16.r3L
            ldx  #0
            ldy  #0
_wait       lda  (cx16.r2)
            and  #%00100000         ; THRE: the transmit FIFO is empty
            bne  _room
            dey
            bne  _wait
            dex
            bne  _wait
            dec  cx16.r3L
            bne  _wait
            inc  p8v_stalls
            bne  +
            inc  p8v_stalls+1
+           clc
            rts
_room       ldx  #16
_byte       lda  (cx16.r0)
            sta  (P8ZP_SCRATCH_W2)
            inc  cx16.r0
            bne  +
            inc  cx16.r0+1
+           lda  cx16.r1
            bne  +
            dec  cx16.r1+1
+           dec  cx16.r1
            lda  cx16.r1
            ora  cx16.r1+1
            beq  _done
            dex
            bne  _byte
            bra  _chunk
_done       sec
            rts
        }}
    }
}
