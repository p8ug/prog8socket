;
; The socket library's clock, in jiffies (1/60 s): the KERNAL's jiffy
; clock, or CIA 2's timers after use_cia().
;
; The KERNAL's clock stops while interrupts are off, and its serial bus
; routines keep them off during every handshake: with a driver on the IEC
; bus (Meatloaf) it falls behind, a third of real time in nettest.  So
; such a driver calls use_cia(): timer A of CIA 2 then counts one jiffy's
; cycles over and over, and timer B counts down its underflows.  Neither
; gives an interrupt.  CIA 2's timers are the KERNAL's RS-232 ones: no
; RS-232 through the KERNAL then.
;
socket_clock {
    %option ignore_unused

    bool cia

    sub jiffies() -> uword {
        if not cia
            return cbm.RDTIM16()
        ; timer B counts down: read it high, low, high until the high byte
        ; stays the same
        ubyte hi
        ubyte lo
        do {
            hi = c64.CIA2TBH
            lo = c64.CIA2TBL
        } until hi == c64.CIA2TBH
        return ~mkword(hi, lo)
    }

    ; count with CIA 2's timers from now on (one jiffy is 17045 cycles on
    ; NTSC, 16421 on PAL)
    sub use_cia() {
        uword cycles = 17045 - 1
        if @($02a6) != 0                        ; the KERNAL's PAL flag
            cycles = 16421 - 1
        c64.CIA2CRA = 0
        c64.CIA2CRB = 0
        c64.CIA2ICR = %00000011                 ; no interrupts from either
        c64.CIA2TAL = lsb(cycles)
        c64.CIA2TAH = msb(cycles)
        c64.CIA2TBL = $ff
        c64.CIA2TBH = $ff
        c64.CIA2CRB = %01010001                 ; count A's underflows, load, start
        c64.CIA2CRA = %00010001                 ; continuous, load, start
        cia = true
    }
}
