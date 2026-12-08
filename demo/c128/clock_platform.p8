;
; Set and show the clock: C64 / C128 (same CIA 1 on both).
;
; set() sets both clocks there are:
;   - the KERNAL jiffy clock (BASIC's TI$), as time since midnight
;   - the CIA 1 time of day clock, which BASIC does not use but which keeps
;     time from the mains frequency and survives a program that turns off
;     interrupts
; There is no date on these machines: year, month, day and weekday are only
; for the drivers that have them.
;

clock {
    %option ignore_unused

    str name = "ti$ and cia1 tod"

    &ubyte TOD10    = $dc08
    &ubyte TODSEC   = $dc09
    &ubyte TODMIN   = $dc0a
    &ubyte TODHR    = $dc0b         ; bit 7: pm
    &ubyte CIA1CRB  = $dc0f         ; bit 7: writes set the alarm instead

    sub set(uword year, ubyte month, ubyte day, ubyte hours, ubyte minutes, ubyte seconds, ubyte tenths, ubyte weekday) {
        long jiffies = ((hours as long) * 3600 + (minutes as uword) * 60 + seconds) * 60 + tenths * 6
        cbm.SETTIML(jiffies)

        ; 12 hour clock: 12 am is midnight, 12 pm is noon
        ubyte h12 = hours
        ubyte pm = 0
        if h12 >= 12 {
            pm = $80
            h12 -= 12
        }
        if h12 == 0
            h12 = 12
        set_tod(bcd(h12) | pm)
        ; Some 6526s flip the pm flag when hour 12 is written: set it again
        ; with the flag the other way, which comes out right.
        if (TODHR & $80) != pm {
            cx16.r0L = TOD10            ; reading the hours latched the clock
            set_tod(bcd(h12) | (pm ^ $80))
        }
        cx16.r0L = TOD10

        sub set_tod(ubyte hr) {
            CIA1CRB &= $7f
            TODHR = hr                  ; stops the clock...
            TODMIN = bcd(minutes)
            TODSEC = bcd(seconds)
            TOD10 = tenths              ; ...until the tenths are written
        }
    }

    sub bcd(ubyte value) -> ubyte {
        return (value / 10) << 4 | value % 10
    }

    ; print both clocks: "ti$ hh:mm:ss  tod hh:mm:ss.t am"
    sub show() {
        long jiffies = cbm.RDTIML()
        long secs = jiffies / 60
        ubyte h = (secs / 3600) as ubyte
        uword rest = (secs - (h as long) * 3600) as uword
        txt.print("ti$ ")
        print2(h)
        txt.chrout(':')
        print2(lsb(rest / 60))
        txt.chrout(':')
        print2(lsb(rest % 60))

        ubyte hr = TODHR                ; latches the clock until TOD10 is read
        ubyte mn = TODMIN
        ubyte sc = TODSEC
        ubyte t = TOD10
        txt.print("  tod ")
        printbcd(hr & $7f)
        txt.chrout(':')
        printbcd(mn)
        txt.chrout(':')
        printbcd(sc)
        txt.chrout('.')
        txt.chrout('0' + (t & 15))
        if hr & $80 != 0
            txt.print(" pm")
        else
            txt.print(" am")
        txt.nl()
    }

    sub print2(ubyte value) {
        txt.chrout('0' + value / 10)
        txt.chrout('0' + value % 10)
    }

    sub printbcd(ubyte value) {
        txt.chrout('0' + (value >> 4))
        txt.chrout('0' + (value & 15))
    }
}
