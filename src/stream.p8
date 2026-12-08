;
; stream - show a screen stream from tools/streamd.py (text mode).
;
;   python3 tools/streamd.py --frames 600
;
; Every frame is three parts with no headers in between (see streamd.py):
; 33 bytes of control (flags, colors, SID registers), 1000 bytes of screen
; codes and 1000 bytes of colors.  The VIC uses bank 2 ($8000-$bfff) with
; two screens, at $8000 and $8800, and the character ROM at $9000.  The
; server picks one of two layouts in its OK line:
;
;   contiguous  (C) each screen has its control block right before it and
;               its colors right after it, so a whole frame is one receive
;               of 2033 bytes, three recv() calls:
;                 $7fdf control  $8000 screen A  $83e8 colors
;                 $87df control  $8800 screen B  $8be8 colors
;   split       (S) three receives: control, screen, then colors into a
;               buffer at $9000 (or, with COLOR_DIRECT, straight into
;               $d800); five recv() calls
;
; Colors are copied to $d800 when the screens flip.
;
; With VSYNC the flip, the color copy and the SID writes wait for the beam
; to leave the text area.  RUN/STOP ends the stream.
;
; C64 only: it programs the VIC, CIA 2 and SID directly.  The program and
; its variables must end below $8000 (make checks the build).
;
%zeropage basicsafe
%import textio
%import conv
%import strings
%import net_platform
%import nettest_config

main {
    const uword SCREEN_A = $8000
    const uword SCREEN_B = $8800
    const uword COLORBUF = $9000        ; split layout; the copy moves 1024 bytes
    const uword COLORRAM = $d800
    const uword CELLS    = 1000

    const ubyte CTRL_SIZE = 33
    const uword FRAME_SIZE = CTRL_SIZE + 2 * CELLS
    const ubyte FLAG_END          = 1
    const ubyte FLAG_VSYNC        = 2
    const ubyte FLAG_SID          = 4
    const ubyte FLAG_COLOR_DIRECT = 8
    const ubyte FLAG_LOWERCASE    = 16
    const ubyte FLAG_WARMUP       = 32

    ubyte[CTRL_SIZE] ctrl
    str line = "?" * 80
    str msg = "?" * 80
    ubyte fd
    bool contiguous

    ; statistics
    uword frames
    uword reads
    uword empty

    ; display state to restore
    ubyte saved_d018
    ubyte saved_dd00
    ubyte saved_border
    ubyte saved_background

    sub start() {
        txt.lowercase()
        txt.print("stream: connecting to ")
        txt.print(cfg.server)
        txt.nl()
        if not socket.init() {
            fail("no network")
            return
        }
        fd = socket.create(socket.SOCK_STREAM)
        if not socket.connect(fd, cfg.server, cfg.port + 1) {
            fail("connect")
            void socket.close(fd)
            return
        }
        void strings.copy(iso:"STREAM TEXT 1", msg)
        send_line()
        if socket.recv_line(fd, line, len(line) - 1) == socket.SOCKET_ERROR or not strings.startswith(line, iso:"OK") {
            fail("no ok from server")
            void socket.close(fd)
            return
        }
        ; "OK TEXT 1 C" or "OK TEXT 1 S"
        contiguous = strings.length(line) > 10 and line[10] == $43

        uword jiffies = run()
        bool ended = (ctrl[4] & FLAG_END) != 0
        ubyte err = socket.errno            ; why it stopped, before more calls

        ; report, then show the result
        void strings.copy(iso:"STATS ", msg)
        void strings.append(msg, conv.str_uw(frames))
        void strings.append(msg, iso:" ")
        void strings.append(msg, conv.str_uw(jiffies))
        void strings.append(msg, iso:" ")
        void strings.append(msg, conv.str_uw(reads))
        void strings.append(msg, iso:" ")
        void strings.append(msg, conv.str_uw(empty))
        send_line()
        void socket.recv_line(fd, line, 2)  ; give the server time to read it
        void socket.close(fd)

        txt.clear_screen()
        txt.print("stream ")
        if ended
            txt.print("finished\n")
        else {
            txt.print("stopped: ")
            if err == socket.EOK
                txt.print("run/stop or server closed")
            else
                txt.print(socket.strerror(err))
            txt.nl()
        }
        txt.print_uw(frames)
        txt.print(" frames in ")
        txt.print_uw(jiffies)
        txt.print(" jiffies\n")
        if jiffies != 0 {
            uword fps10 = ((frames as long) * 600 / jiffies) as uword
            txt.print_uw(fps10 / 10)
            txt.chrout('.')
            txt.print_uw(fps10 % 10)
            txt.print(" frames/s, ")
            txt.print(conv.str_l((frames as long) * (CTRL_SIZE + 2 * CELLS) * 60 / jiffies))
            txt.print(" bytes/s\n")
        }
        txt.print_uw(reads)
        txt.print(" reads, ")
        txt.print_uw(empty)
        txt.print(" empty\n")
    }

    ; receive and show frames until END, an error or RUN/STOP.
    ; Returns the jiffies it took.
    sub run() -> uword {
        save_display()
        sys.memset(SCREEN_A, CELLS, $20)
        sys.memset(SCREEN_B, CELLS, $20)
        show(SCREEN_A, 0)
        uword back = SCREEN_B
        uword t0 = cbm.RDTIM16()
        repeat {
            uword colors
            ubyte flags
            if contiguous {
                ; the whole frame in one go, control block in front of the screen
                if not recv_exact(back - CTRL_SIZE, FRAME_SIZE)
                    break
                sys.memcopy(back - CTRL_SIZE, ctrl, CTRL_SIZE)
                if not magic_ok()
                    break
                flags = ctrl[4]
                if flags & FLAG_END != 0 {
                    apply_control(flags)
                    break
                }
                colors = back + CELLS
            } else {
                if not recv_exact(ctrl, CTRL_SIZE)
                    break
                if not magic_ok()
                    break
                flags = ctrl[4]
                if flags & FLAG_END != 0 {
                    apply_control(flags)
                    break
                }
                if not recv_exact(back, CELLS)
                    break
                colors = COLORBUF
                if flags & FLAG_COLOR_DIRECT != 0
                    colors = COLORRAM
                if not recv_exact(colors, CELLS)
                    break
            }

            if flags & FLAG_WARMUP != 0 {
                ; statistics start after the warm-up frames
                t0 = cbm.RDTIM16()
                reads = 0
                empty = 0
            }
            if flags & FLAG_VSYNC != 0
                wait_vblank()
            show(back, flags)
            if colors != COLORRAM
                copy_colors(colors)
            apply_control(flags)

            if back == SCREEN_A
                back = SCREEN_B
            else
                back = SCREEN_A
            if flags & FLAG_WARMUP == 0
                frames++
        }
        uword jiffies = cbm.RDTIM16() - t0
        restore_display()
        return jiffies
    }

    sub magic_ok() -> bool {
        if ctrl[0] == $43 and ctrl[1] == $53        ; "CS" in ascii
            return true
        socket.errno = socket.EIO
        return false
    }

    ; receive exactly size bytes to dest; false on EOF, error or RUN/STOP
    sub recv_exact(uword dest, uword size) -> bool {
        uword got = 0
        while got < size {
            uword n = socket.recv(fd, dest + got, min(size - got, socket.MAX_RECV))
            if n == socket.SOCKET_ERROR {
                if socket.errno != socket.EWOULDBLOCK
                    return false
                empty++
                if @($91) == $7f {          ; RUN/STOP (KERNAL keyboard scan)
                    socket.errno = socket.EOK
                    return false
                }
                continue
            }
            if n == 0
                return false
            got += n
            reads++
        }
        return true
    }

    ; border, background and SID from the control block
    sub apply_control(ubyte flags) {
        c64.EXTCOL = ctrl[5]
        c64.BGCOL0 = ctrl[6]
        if flags & FLAG_SID != 0 {
            ubyte i
            for i in 0 to 24
                @($d400 + i) = ctrl[8 + i]
        }
    }

    ; wait for the beam to be below the text area (raster line 251 or more)
    sub wait_vblank() {
        repeat {
            if @($d011) & $80 != 0 or @($d012) >= 251
                return
        }
    }

    ; show the screen at 'screen' (in VIC bank 2), character ROM at $9000/$9800
    sub show(uword screen, ubyte flags) {
        ubyte charset = $04
        if flags & FLAG_LOWERCASE != 0
            charset = $06
        c64.VMCSB = (msb(screen - $8000) << 2) | charset
    }

    sub save_display() {
        saved_d018 = c64.VMCSB
        saved_dd00 = c64.CIA2PRA
        saved_border = c64.EXTCOL
        saved_background = c64.BGCOL0
        c64.CIA2DDRA |= 3
        c64.CIA2PRA = (c64.CIA2PRA & $fc) | %01     ; VIC bank 2: $8000-$bfff
    }

    sub restore_display() {
        c64.CIA2PRA = (c64.CIA2PRA & $fc) | (saved_dd00 & 3)
        c64.VMCSB = saved_d018
        c64.EXTCOL = saved_border
        c64.BGCOL0 = saved_background
        @($d418) = 0                                ; SID volume off
    }

    ; 1024 bytes from src to color RAM (the last 24 are unused nibbles)
    asmsub copy_colors(uword src @R0) clobbers(A, Y) {
        %asm {{
            lda  cx16.r0
            sta  P8ZP_SCRATCH_W1
            lda  cx16.r0+1
            sta  P8ZP_SCRATCH_W1+1
            ldy  #0
-           lda  (P8ZP_SCRATCH_W1),y
            sta  $d800,y
            iny
            bne  -
            inc  P8ZP_SCRATCH_W1+1
-           lda  (P8ZP_SCRATCH_W1),y
            sta  $d900,y
            iny
            bne  -
            inc  P8ZP_SCRATCH_W1+1
-           lda  (P8ZP_SCRATCH_W1),y
            sta  $da00,y
            iny
            bne  -
            inc  P8ZP_SCRATCH_W1+1
-           lda  (P8ZP_SCRATCH_W1),y
            sta  $db00,y
            iny
            bne  -
            rts
        }}
    }

    ; send msg (ascii) with a LF
    sub send_line() {
        ubyte n = strings.length(msg)
        msg[n] = $0a
        void socket.send_all(fd, msg, n + 1)
        msg[n] = 0
    }

    sub fail(uword what) {
        txt.print(what)
        txt.print(": ")
        txt.print(socket.strerror(socket.errno))
        txt.nl()
    }
}
