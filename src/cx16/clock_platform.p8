;
; Set and show the clock: Commander X16 real time clock (date and time).
;

clock {
    %option ignore_unused

    str name = "real time clock"

    ; weekday 0 = sunday
    sub set(uword year, ubyte month, ubyte day, ubyte hours, ubyte minutes, ubyte seconds, ubyte tenths, ubyte weekday) {
        cx16.clock_set_date_time(mkword(month, lsb(year - 1900)), mkword(hours, day),
                                 mkword(seconds, minutes), mkword(weekday + 1, tenths * 6))
    }

    ; print the clock: "yyyy-mm-dd hh:mm:ss"
    sub show() {
        cx16.r0, cx16.r1, cx16.r2, cx16.r3 = cx16.clock_get_date_time()
        txt.print_uw(1900 + cx16.r0L)
        txt.chrout('-')
        print2(cx16.r0H)
        txt.chrout('-')
        print2(cx16.r1L)
        txt.chrout(' ')
        print2(cx16.r1H)
        txt.chrout(':')
        print2(cx16.r2L)
        txt.chrout(':')
        print2(cx16.r2H)
        txt.nl()
    }

    sub print2(ubyte value) {
        txt.chrout('0' + value / 10)
        txt.chrout('0' + value % 10)
    }
}
