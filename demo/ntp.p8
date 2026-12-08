;
; ntp - set the clock from an internet time server (SNTP, RFC 4330).
;
; Sends one 48 byte NTP request over UDP port 123, takes the server's
; transmit time, corrects it by half the round trip, and sets the clock
; (clock_platform.p8: TI$ and the CIA 1 TOD clock on the C64).
;
; Set tz_minutes below to your offset from UTC for local time.
;
%zeropage basicsafe
%import textio
%import conv
%import socket_platform
%import clock_platform

main {
    str ntp_server = "pool.ntp.org"
    const uword NTP_PORT = 123

    ; offset from UTC in minutes, e.g. -300 for US eastern standard time
    word @shared tz_minutes = 0

    ubyte[48] packet

    sub start() {
        txt.lowercase()
        txt.print("ntp: asking ")
        txt.print(ntp_server)
        txt.nl()

        if not socket.init() {
            fail("no network")
            return
        }
        defer socket.close_all()            ; on every way out, also sys.exit()
        ubyte fd = socket.create(socket.SOCK_DGRAM)
        if not socket.connect(fd, ntp_server, NTP_PORT) {
            fail("connect")
            return
        }

        socket.timeout = 2 * 60
        bool ok = false
        uword rtt
        repeat 3 {
            sys.memset(packet, len(packet), 0)
            packet[0] = $1b                 ; no leap warning, version 3, client
            uword t0 = cbm.RDTIM16()
            if socket.send(fd, packet, len(packet)) != len(packet) {
                fail("send")
                break
            }
            uword n = socket.recv_wait(fd, packet, len(packet))
            rtt = cbm.RDTIM16() - t0
            ; a server reply (mode 4) that is not a "kiss of death" (stratum 0)
            if n == len(packet) and (packet[0] & 7) == 4 and packet[1] != 0 {
                ok = true
                break
            }
            if n == socket.SOCKET_ERROR
                fail("no reply")
            else
                txt.print("bad reply\n")
        }
        void socket.close(fd)
        if not ok
            return

        ; transmit timestamp: seconds since 1900 (big endian), then fraction
        long secs = mklong(packet[40], packet[41], packet[42], packet[43])
        ; to seconds since 1970, which stays positive until 2038: minus
        ; 2208988800 is, in 32 bits, plus 2^32 - 2208988800
        secs += 2085978496
        secs += (tz_minutes as long) * 60

        ; tenths, plus half the round trip (jiffies / 12 = tenths / 2)
        ubyte tenths = msb((packet[44] as uword) * 10) + lsb(rtt / 12)
        while tenths >= 10 {
            tenths -= 10
            secs++
        }

        long days_long = secs / 86400
        long daysecs = secs - days_long * 86400
        uword days = days_long as uword
        ubyte weekday = ((days + 4) % 7) as ubyte      ; 1970-01-01 was a thursday
        ubyte hours = (daysecs / 3600) as ubyte
        uword rest = (daysecs - (hours as long) * 3600) as uword
        ubyte minutes = lsb(rest / 60)
        ubyte seconds = lsb(rest % 60)

        uword year = 1970
        repeat {
            uword ydays = 365
            if leap(year)
                ydays = 366
            if days < ydays
                break
            days -= ydays
            year++
        }
        ubyte month = 1
        repeat {
            uword mdays = month_days[month - 1]
            if month == 2 and leap(year)
                mdays = 29
            if days < mdays
                break
            days -= mdays
            month++
        }
        ubyte day = lsb(days) + 1

        clock.set(year, month, day, hours, minutes, seconds, tenths, weekday)

        txt.print_uw(year)
        txt.chrout('-')
        print2(month)
        txt.chrout('-')
        print2(day)
        txt.spc()
        txt.print(weekdays[weekday])
        txt.spc()
        print2(hours)
        txt.chrout(':')
        print2(minutes)
        txt.chrout(':')
        print2(seconds)
        txt.chrout('.')
        txt.chrout('0' + tenths)
        if tz_minutes == 0
            txt.print(" utc\n")
        else
            txt.print(" local\n")
        txt.print("stratum ")
        txt.print_ub(packet[1])
        txt.print(", round trip ")
        txt.print_uw(rtt * 50 / 3)
        txt.print(" ms\n")
        txt.print("set ")
        txt.print(clock.name)
        txt.print(":\n")
        sys.wait(60)
        clock.show()
    }

    ubyte[] month_days = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    str[] weekdays = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]

    sub leap(uword year) -> bool {
        return (year % 4 == 0 and year % 100 != 0) or year % 400 == 0
    }

    sub print2(ubyte value) {
        txt.chrout('0' + value / 10)
        txt.chrout('0' + value % 10)
    }

    sub fail(uword what) {
        txt.print(what)
        txt.print(": ")
        txt.print(socket.strerror(socket.errno))
        txt.nl()
    }
}
