;
; Commander X16 serial card UART (TL16C2550, 16550 compatible): the byte
; transport under a serial network driver (docs/serial-design.md).
;
; A card has two UARTs: port 1 wired to its ESP32 (ZiModem), port 2 (8
; bytes on) to the 9 pin RS-232 port.  Its address is set by jumpers
; ($9FE0 by default), and an X16 may have several cards.  Set base to
; the UART to use, or leave it 0 and let the driver find one (find()).
;
; Polled, no interrupts: the 16 byte receive FIFO and the UART's
; automatic RTS/CTS hold the other side back when the FIFO fills, so no
; byte is lost while the program is busy elsewhere.
;
; Register 0 is only ever written with sta (zp): an indexed store may
; read the address first, and reading register 0 takes a byte out of the
; receive FIFO.
;

socket_uart {
    %option ignore_unused

    ; the UART in use: 0 until init() (or the program) sets it
    uword @requirezp base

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
    const ubyte MSR_CTS = %00010000         ; the other side lets us send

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

    ; overruns seen by can_read() (diagnostics: should stay 0 with RTS/CTS)
    uword overruns
    ; bytes put() gave up on: no room to send for a second (CTS off)
    uword stalls

    asmsub reg(ubyte r @Y) -> ubyte @A {
        %asm {{
            lda  (p8v_base),y
            rts
        }}
    }

    asmsub set_reg(ubyte r @Y, ubyte value @A) {
        %asm {{
            cpy  #0
            bne  +
            sta  (p8v_base)         ; register 0: no index, no read first
            rts
+           sta  (p8v_base),y
            rts
        }}
    }

    ; the first UART at or after `from` (SCAN_FIRST for all), or 0.  The
    ; next one: find(found + 8).
    sub find(uword from) -> uword {
        uword keep = base
        uword at = from
        while at <= SCAN_LAST {
            if at < $9fb0 or at > $9fb8 {
                base = at
                if detect() {
                    base = keep
                    return at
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
    ; without room the byte is dropped and counted in stalls: a peer that
    ; holds CTS off must not hang the program.
    sub put(ubyte b) {
        if reg(LSR) & LSR_THRE == 0 {
            uword t0 = cbm.RDTIM16()
            while reg(LSR) & LSR_THRE == 0 {
                if cbm.RDTIM16() - t0 > 60 {
                    stalls++
                    return
                }
            }
        }
        set_reg(THR, b)
    }
}
