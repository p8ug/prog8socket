;
; ovltest - what works in p8p8's overlays (C64: code in the REU, fetched
; into the window $c000-$cfe0 on demand), and what it costs.
;
; Overlays 1 and 2 are small; 3 and 4 are about 3.8 KB each, to see what
; fetching a full window costs.  An overlay holds code only: the variables
; and strings of an overlay's block stay in main memory.
;
; Results go to tools/nettestd.py like nettest's (RESULT lines, then DONE),
; so tools/c64u_nettest.sh runs it.  The overlays are read from the disk
; the program came from: the script mounts a disk image with them on drive
; 8 (needs C64U_HOST).
;
;   C64U_HOST=192.168.1.64 make run-ovltest
;
;
; "speed 2 only, from main" calls overlay 2 again and again from main memory
; with overlay 1 in the window before: as fast as "speed overlay 1 again" if
; nothing is fetched back after a call from main memory, two fetches a call
; if overlay 1 is.
;
%zeropage basicsafe
%import textio
%import conv
%import strings
%import socket_platform
%import nettest_config

main {
    const ubyte PASS = 0
    const ubyte FAIL = 1
    const ubyte SKIP = 2

    str detail = "?" * 100
    str msg = "?" * 160
    str line = "?" * 80
    ubyte logfd = socket.INVALID_SOCKET
    ubyte passed
    ubyte failed
    ubyte skipped

    ; set by the overlays' code, checked here
    ubyte deferred
    ubyte sp_deepest = $ff

    sub start() {
        txt.lowercase()
        txt.print("ovltest: p8p8 overlays in the reu\n\n")
        detail[0] = 0
        if not socket.init() {
            txt.print("no network\n")
            return
        }
        defer socket.close_all()
        logfd = open_cmd("ping")
        if logfd == socket.INVALID_SOCKET
            txt.print("(no server: results on screen only)\n")

        run("call and return", t_call())
        run("state across swaps", t_state())
        run("string of an overlay", t_string())
        run("chain 1-2-main-3", t_chain())
        run("ping-pong 1-2 depth 8", t_pingpong())
        run("function pointer", t_funcptr())
        run("callback into main", t_callback())
        run("asmsub registers", t_registers())
        run("defer in overlay", t_defer())
        run("network from overlay", t_network())
        run("speed main sub", t_speed(0))
        run("speed overlay 1 again", t_speed(1))
        run("speed 1,2 alternating", t_speed(2))
        run("speed 3,4 alternating", t_speed(3))
        run("speed 2 from 1 kept", t_speed(4))
        ovone.tiny()                        ; overlay 1 in the window
        run("speed 2 only, from main", t_speed(5))

        void strings.copy("done ", msg)
        void strings.append(msg, conv.str_ub(passed))
        void strings.append(msg, " ")
        void strings.append(msg, conv.str_ub(failed))
        void strings.append(msg, " ")
        void strings.append(msg, conv.str_ub(skipped))
        log_send()
        if logfd != socket.INVALID_SOCKET
            void socket.recv_line(logfd, line, len(line) - 1)
        txt.print("\npassed ")
        txt.print_ub(passed)
        txt.print(" failed ")
        txt.print_ub(failed)
        txt.nl()
    }

    ; ------------------------------------------------------------------
    ; tests
    ; ------------------------------------------------------------------

    sub t_call() -> ubyte {
        uword a = ovone.add(1000, 234)
        uword b = ovtwo.twice(21)           ; overlay 2 calls overlay 1
        detn(a)
        det(" ")
        detn(b)
        if a == 1234 and b == 42
            return PASS
        return FAIL
    }

    ; a variable of an overlay's block keeps its value while other
    ; overlays are in the window
    sub t_state() -> ubyte {
        ovone.counter = 0
        repeat 3 {
            ovone.count()
            void ovtwo.twice(1)
            void ovthree.big()
        }
        detn(ovone.counter)
        if ovone.counter == 3
            return PASS
        return FAIL
    }

    ; a string of an overlay's block is in main memory: the pointer stays
    ; good after another overlay was fetched
    sub t_string() -> ubyte {
        uword s = ovone.greeting()
        void ovthree.big()
        det(s)
        if strings.compare(s, "hello from overlay 1") == 0
            return PASS
        return FAIL
    }

    ; overlay 1 -> 2 -> main -> 3, and each one goes on after the call
    ; returns (in the right overlay)
    sub t_chain() -> ubyte {
        uword r = ovone.chain1()
        detn(r)
        if r == 1111
            return PASS
        return FAIL
    }

    sub resident() -> uword {
        return ovthree.chain3() + 100
    }

    ; overlays 1 and 2 calling each other 8 deep (16 calls from one overlay
    ; into the other), and the stack that takes.  (40 deep overran the 6502's
    ; 256 byte stack and crashed.)
    const ubyte PINGPONG = 8
    sub t_pingpong() -> ubyte {
        sp_deepest = $ff
        ubyte sp0 = get_sp()
        ubyte r = ovone.ping(PINGPONG)
        ubyte used = sp0 - sp_deepest
        detn(r)
        det(", stack ")
        detn(used)
        det(" bytes, ")
        detn(used / (PINGPONG * 2))
        det(" a call")
        if r == PINGPONG
            return PASS
        return FAIL
    }

    asmsub get_sp() -> ubyte @A {
        %asm {{
            tsx
            txa
            rts
        }}
    }

    ; &sub of an overlay's subroutine is the address of its way in
    sub t_funcptr() -> ubyte {
        uword f = &ovone.seven
        void ovtwo.twice(1)                 ; overlay 2 in the window
        uword r = call(f)
        detn(r)
        if r == 7
            return PASS
        return FAIL
    }

    ; overlay 1 calls a subroutine of main through a pointer, which uses
    ; overlay 2; overlay 1 must be back when that returns
    sub t_callback() -> ubyte {
        uword r = ovone.apply(&cb, 5)
        detn(r)
        if r == 1010 + 1
            return PASS
        return FAIL
    }

    uword cb_arg

    sub cb() -> uword {
        return ovtwo.twice(cb_arg) + 1000
    }

    sub t_registers() -> ubyte {
        ubyte r = ovone.sum3(10, 20, 30)
        bool c1 = ovone.is_odd(7)
        bool c2 = ovone.is_odd(8)
        detn(r)
        if c1
            det(" odd")
        if not c2
            det(" even")
        if r == 60 and c1 and not c2
            return PASS
        return FAIL
    }

    ; (p8p8 before 2026-12-08 did not build this)
    sub t_defer() -> ubyte {
        deferred = 0
        ubyte r = ovone.with_defer()
        detn(r)
        det(" deferred ")
        detn(deferred)
        if r == 5 and deferred == 2
            return PASS
        return FAIL
    }

    ; the socket library (in main memory) used from an overlay
    sub t_network() -> ubyte {
        if logfd == socket.INVALID_SOCKET
            return SKIP
        bool ok = ovone.net_ping(logfd)
        if ok
            return PASS
        det("no pong")
        return FAIL
    }

    ; calls a second for: 0 a subroutine in main memory, 1 one in overlay
    ; 1 (stays in the window), 2 overlays 1 and 2 by turns (small), 3
    ; overlays 3 and 4 by turns (3.8 KB each), 4 overlay 1 calling one of
    ; overlay 2 (fetched and 1 fetched back each time)
    sub t_speed(ubyte kind) -> ubyte {
        long calls = 0
        uword t0 = cbm.RDTIM16()
        uword jiffies
        do {
            repeat 50 {
                when kind {
                    0 -> tiny()
                    1 -> ovone.tiny()
                    2 -> {
                        ovone.tiny()
                        ovtwo.tiny()
                    }
                    3 -> {
                        void ovthree.big()
                        void ovfour.big()
                    }
                    4 -> ovone.call_two()
                    5 -> ovtwo.tiny()
                }
            }
            calls += 50
            if kind == 2 or kind == 3
                calls += 50
            jiffies = cbm.RDTIM16() - t0
        } until jiffies >= 60
        long rate = calls * 60 / jiffies
        det(conv.str_l(rate))
        det("/s, ")
        ; microseconds per call, to 0.1 (a jiffy is 16667 us)
        long tenths = (jiffies as long) * 166667 / calls
        det(conv.str_l(tenths / 10))
        det(".")
        det(conv.str_ub(lsb(tenths - tenths / 10 * 10)))
        det(" us")
        return PASS
    }

    sub tiny() {
    }

    ; ------------------------------------------------------------------
    ; reporting (as nettest)
    ; ------------------------------------------------------------------

    sub run(uword name, ubyte result) {
        txt.print(name)
        txt.print(": ")
        when result {
            PASS -> {
                passed++
                txt.print("pass")
            }
            SKIP -> {
                skipped++
                txt.print("skip")
            }
            else -> {
                failed++
                txt.print("FAIL")
            }
        }
        txt.spc()
        txt.print(detail)
        txt.nl()
        void strings.copy("result ", msg)
        void strings.append(msg, name)
        when result {
            PASS -> void strings.append(msg, " pass ")
            SKIP -> void strings.append(msg, " skip ")
            else -> void strings.append(msg, " fail ")
        }
        void strings.append(msg, detail)
        log_send()
        detail[0] = 0
    }

    sub det(uword text) {
        if strings.length(detail) + strings.length(text) < len(detail) - 1
            void strings.append(detail, text)
    }

    sub detn(uword value) {
        det(conv.str_uw(value))
    }

    sub log_send() {
        if logfd == socket.INVALID_SOCKET
            return
        if not send_line(logfd, msg) {
            void socket.close(logfd)
            logfd = socket.INVALID_SOCKET
        }
    }

    ; send a petscii text as an ascii line ending in LF
    sub send_line(ubyte fd, uword text) -> bool {
        if text != msg
            void strings.copy(text, msg)
        socket.to_ascii(msg, msg)
        ubyte n = strings.length(msg)
        msg[n] = $0a
        bool ok = socket.send_all(fd, msg, n + 1) == n + 1
        msg[n] = 0
        return ok
    }

    sub open_cmd(uword cmd) -> ubyte {
        ubyte fd = socket.create(socket.SOCK_STREAM)
        if not socket.connect(fd, cfg.server, cfg.port) {
            void socket.close(fd)
            return socket.INVALID_SOCKET
        }
        if not send_line(fd, cmd) or socket.recv_line(fd, line, len(line) - 1) == socket.SOCKET_ERROR {
            void socket.close(fd)
            return socket.INVALID_SOCKET
        }
        return fd
    }
}

ovone {
    %overlay 1

    ubyte counter
    str hello = "hello from overlay 1"

    sub add(uword a, uword b) -> uword {
        return a + b
    }

    sub count() {
        counter++
    }

    sub greeting() -> str {
        return hello
    }

    sub chain1() -> uword {
        uword r = ovtwo.chain2()
        return r + 1
    }

    sub ping(ubyte n) -> ubyte {
        if n == 0 {
            ubyte sp = main.get_sp()
            if sp < main.sp_deepest
                main.sp_deepest = sp
            return 0
        }
        return ovtwo.pong(n - 1) + 1
    }

    sub seven() -> uword {
        return 7
    }

    sub apply(uword f, uword v) -> uword {
        main.cb_arg = v                 ; (call() passes no arguments)
        uword r = call(f)
        return r + 1                    ; runs in overlay 1 again
    }

    asmsub sum3(ubyte a @A, ubyte x @X, ubyte y @Y) -> ubyte @A {
        %asm {{
            stx  P8ZP_SCRATCH_B1
            clc
            adc  P8ZP_SCRATCH_B1
            sty  P8ZP_SCRATCH_B1
            adc  P8ZP_SCRATCH_B1
            rts
        }}
    }

    asmsub is_odd(ubyte v @A) -> bool @Pc {
        %asm {{
            lsr  a
            rts
        }}
    }

    sub with_defer() -> ubyte {
        main.deferred = 1
        defer main.deferred = 2
        return 5
    }

    sub net_ping(ubyte fd) -> bool {
        if not main.send_line(fd, "ping")
            return false
        if socket.recv_line(fd, main.line, len(main.line) - 1) == socket.SOCKET_ERROR
            return false
        return strings.compare(main.line, iso:"PONG") == 0
    }

    sub tiny() {
    }

    sub call_two() {
        ovtwo.tiny()
    }
}

ovtwo {
    %overlay 2

    sub twice(uword v) -> uword {
        return ovone.add(v, v)
    }

    sub chain2() -> uword {
        uword r = main.resident()
        return r + 10
    }

    sub pong(ubyte n) -> ubyte {
        return ovone.ping(n)
    }

    sub tiny() {
    }
}

ovthree {
    %overlay 3

    sub chain3() -> uword {
        return 1000
    }

    asmsub big() -> ubyte @A {
        %asm {{
            lda  #3
            rts
            .fill  3800, $ea        ; makes the overlay about 3.8 KB
            ; !notreached!
        }}
    }
}

ovfour {
    %overlay 4

    asmsub big() -> ubyte @A {
        %asm {{
            lda  #4
            rts
            .fill  3800, $ea
            ; !notreached!
        }}
    }
}
