;
; stream - show a screen stream from tools/streamd.py: text (PETSCII),
; hires bitmap or multicolor bitmap, as the server's --mode chooses.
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
; Bitmap modes (frame: control, screen, [colors,] bitmap) use two VIC banks,
; one per buffer, laid out alike, so a flip is one write to $dd00:
;   bank 1  $43df control  $4400 screen  $47e8 colors  $6000 bitmap
;   bank 3  $c3df control  $c400 screen  $c7e8 colors  $e000 bitmap
;           (under the KERNAL ROM: the VIC reads that RAM, writes go there)
; Control, screen and colors are one receive, the bitmap a second one.
;
; Protocol 3 has flow control: after each frame the C64 sends one byte
; (".") back, and the server keeps at most a few frames unanswered.  So the
; Ultimate's large TCP buffer stays nearly empty, and the server's clock
; tells how far the C64 is (for dropping late video frames and timing the
; audio).
;
; With VSYNC the flip, the color copy and the SID writes wait for the beam
; to leave the text area.  RUN/STOP ends the stream.
;
; Audio (protocol 3, when the server has some): every frame starts with a
; count and that many bytes of 4 bit samples for $d418, two per byte (high
; nibble first), received into a ring buffer at $9400-$bfff (11 KB: 2.8 s at
; 8 kHz; no display mode uses it, and the BASIC ROM is switched out while
; streaming so the RAM under it can be read).  The first chunk is the server's lead (audio sent
; ahead of the video); the buffer is kept at most a quarter over it, so a
; backlog (after underruns) is dropped instead of putting the sound late.  A CIA 2 timer NMI
; plays one sample per tick (the CIA counts the 1 MHz bus clock, also in
; turbo), starting with the first samples: ~8 kHz on a fast CPU (turbo),
; ~4 kHz at 1 MHz, where a tick costs about 60 of the 256 cycles.  An empty buffer holds the
; last sample (an underrun); samples for a full buffer are dropped.
;
; C64 only: it programs the VIC, CIA 2 and SID directly.  The program and
; its variables must end below $43df (make checks the build).
;
%zeropage basicsafe
%import textio
%import conv
%import strings
%import socket_platform
%import nettest_config

main {
    ; text mode: VIC bank 2
    const uword SCREEN_A = $8000
    const uword SCREEN_B = $8800
    const uword COLORBUF = $9000        ; split layout; the copy moves 1024 bytes
    const uword COLORRAM = $d800
    const uword CELLS    = 1000

    ; bitmap modes: buffer A in VIC bank 1, B in bank 3
    const uword BM_SCREEN_A = $4400
    const uword BM_SCREEN_B = $c400
    const uword BM_BITMAP_A = $6000
    const uword BM_BITMAP_B = $e000
    const ubyte BANK1 = %10             ; $dd00 bits: VIC bank 1 ($4000)
    const ubyte BANK3 = %00             ; VIC bank 3 ($c000)
    const uword BITMAP_SIZE = 8000

    const ubyte CTRL_SIZE = 33
    const uword FRAME_SIZE = CTRL_SIZE + 2 * CELLS
    const ubyte FLAG_END          = 1
    const ubyte FLAG_VSYNC        = 2
    const ubyte FLAG_SID          = 4
    const ubyte FLAG_COLOR_DIRECT = 8
    const ubyte FLAG_LOWERCASE    = 16
    const ubyte FLAG_WARMUP       = 32

    ; audio
    const uword RING     = $9400
    const uword RING_END = $c000
    const uword RING_SIZE = RING_END - RING
    const uword NMI_VECTOR = $0318      ; the KERNAL's NMI entry jumps through it
    uword @requirezp @shared audio_rd   ; the NMI's read pointer
    ubyte @shared nibble                ; 0: play the high nibble next, 1: the low
    uword @shared audio_wr = RING       ; where received samples go
    uword @shared underruns
    uword overruns
    uword audio_rate
    uword audio_latch                   ; CIA 2 timer A latch: clock / rate - 1
    bool audio                          ; the server sends audio
    bool audio_running
    uword saved_nmi
    uword alen
    uword fill_max                      ; first chunk (the lead) and a quarter
    uword start_jiffies
    ubyte saved_01
    ubyte[128] discard
    ubyte credit = $2e                  ; "." : one frame received

    ubyte[CTRL_SIZE] ctrl
    str line = "?" * 80
    str msg = "?" * 80
    ubyte fd
    bool contiguous
    ubyte mode                          ; 'T', 'H' or 'M' (ascii from the server)
    uword frame_size

    ; statistics
    uword frames
    uword reads
    uword empty

    ; display state to restore
    ubyte saved_d018
    ubyte saved_dd00
    ubyte saved_border
    ubyte saved_background
    ubyte saved_d011
    ubyte saved_d016

    sub start() {
        start_jiffies = socket.jiffies()
        ; BASIC ROM out (the audio ring buffer reaches into $a000-$bfff),
        ; the KERNAL stays
        saved_01 = @($01)
        @($01) = (saved_01 & $f8) | %110
        defer @($01) = saved_01
        txt.lowercase()
        txt.print("stream: connecting to ")
        txt.print(cfg.server)
        txt.nl()
        if not socket.init() {
            fail("no network")
            return
        }
        defer socket.close_all()            ; on every way out, also sys.exit()
        fd = socket.create(socket.SOCK_STREAM)
        if not socket.connect(fd, cfg.server, cfg.port + 1) {
            fail("connect")
            return
        }
        ; from the bus clock (NTSC 1022727 Hz, PAL 985248 Hz): ~8 kHz, or
        ; ~4 kHz when the CPU runs at the bus clock (no turbo)
        bool pal = @($02a6) != 0            ; KERNAL: 1 = PAL
        txt.print("cpu speed...\n")
        if fast_cpu() {
            audio_latch = 127
            audio_rate = 7990
            if pal {
                audio_latch = 122
                audio_rate = 8010
            }
        } else {
            audio_latch = 255
            audio_rate = 3995
            if pal {
                audio_latch = 245
                audio_rate = 4005
            }
        }
        audio_rd = RING
        audio_wr = RING
        void strings.copy(iso:"STREAM 3 ", msg)
        void strings.append(msg, conv.str_uw(audio_rate))
        send_line()
        if socket.recv_line(fd, line, len(line) - 1) == socket.SOCKET_ERROR or not strings.startswith(line, iso:"OK") {
            fail("no ok from server")
            void socket.close(fd)
            return
        }
        ; "OK <TEXT|HIRES|MULTI> 3 <C|S>[A]"
        mode = line[3]
        ubyte last = strings.length(line) - 1
        audio = line[last] == $41
        ubyte sp
        sp, void = strings.rfind(line, $20)
        contiguous = line[sp + 1] == $43
        uword jiffies
        when mode {
            $48 -> {
                frame_size = CTRL_SIZE + CELLS + BITMAP_SIZE
                jiffies = run_bitmap(false)
            }
            $4d -> {
                frame_size = CTRL_SIZE + 2 * CELLS + BITMAP_SIZE
                jiffies = run_bitmap(true)
            }
            else -> {
                frame_size = FRAME_SIZE
                jiffies = run()
            }
        }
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
        void strings.append(msg, iso:" ")
        void strings.append(msg, conv.str_uw(underruns))
        void strings.append(msg, iso:" ")
        void strings.append(msg, conv.str_uw(overruns))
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
            txt.print(conv.str_l((frames as long) * frame_size * 60 / jiffies))
            txt.print(" bytes/s\n")
        }
        txt.print_uw(reads)
        txt.print(" reads, ")
        txt.print_uw(empty)
        txt.print(" empty\n")
        if audio {
            txt.print("audio ")
            txt.print_uw(audio_rate)
            txt.print(" hz: ")
            txt.print_uw(underruns)
            txt.print(" underruns, ")
            txt.print_uw(overruns)
            txt.print(" dropped\n")
        }
    }

    ; receive and show frames until END, an error or RUN/STOP.
    ; Returns the jiffies it took.
    sub run() -> uword {
        save_display()
        sys.memset(SCREEN_A, CELLS, $20)
        sys.memset(SCREEN_B, CELLS, $20)
        show(SCREEN_A, 0)
        uword back = SCREEN_B
        uword t0 = socket.jiffies()
        repeat {
            uword colors
            ubyte flags
            if audio and not recv_audio()
                break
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

            void socket.send(fd, &credit, 1)    ; ready for the next frame
            if flags & FLAG_WARMUP != 0 {
                ; statistics start after the warm-up frames
                t0 = socket.jiffies()
                reads = 0
                empty = 0
                underruns = 0
                overruns = 0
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
        uword jiffies = socket.jiffies() - t0
        stop_audio()
        restore_display()
        return jiffies
    }

    sub magic_ok() -> bool {
        if ctrl[0] == $43 and ctrl[1] == $53        ; "CS" in ascii
            return true
        socket.errno = socket.EIO
        return false
    }

    ; Bitmap modes: receive and show frames until END, an error or RUN/STOP.
    ; Returns the jiffies it took.
    sub run_bitmap(bool multi) -> uword {
        save_display()
        saved_d011 = c64.SCROLY
        saved_d016 = c64.SCROLX
        sys.memset(BM_SCREEN_A, CELLS, 0)
        sys.memset(BM_SCREEN_B, CELLS, 0)
        sys.memset(BM_BITMAP_A, BITMAP_SIZE, 0)
        sys.memset(BM_BITMAP_B, BITMAP_SIZE, 0)
        c64.EXTCOL = 0
        c64.BGCOL0 = 0
        wait_vblank()
        c64.CIA2PRA = (c64.CIA2PRA & $fc) | BANK1
        c64.VMCSB = $18                     ; screen at +$0400, bitmap at +$2000
        c64.SCROLY |= $20                   ; bitmap mode
        if multi
            c64.SCROLX |= $10               ; multicolor
        uword first = CTRL_SIZE + CELLS     ; control and screen in one receive
        if multi
            first += CELLS                  ; and the colors
        bool back_b = true
        uword t0 = socket.jiffies()
        repeat {
            uword screen = BM_SCREEN_A
            uword bitmap = BM_BITMAP_A
            ubyte bank = BANK1
            if back_b {
                screen = BM_SCREEN_B
                bitmap = BM_BITMAP_B
                bank = BANK3
            }
            if audio and not recv_audio()
                break
            if not recv_exact(screen - CTRL_SIZE, first)
                break
            sys.memcopy(screen - CTRL_SIZE, ctrl, CTRL_SIZE)
            if not magic_ok()
                break
            ubyte flags = ctrl[4]
            if flags & FLAG_END != 0 {
                apply_control(flags)
                break
            }
            if not recv_exact(bitmap, BITMAP_SIZE)
                break
            void socket.send(fd, &credit, 1)    ; ready for the next frame
            if flags & FLAG_WARMUP != 0 {
                t0 = socket.jiffies()
                reads = 0
                empty = 0
                underruns = 0
                overruns = 0
            }
            if flags & FLAG_VSYNC != 0
                wait_vblank()
            c64.CIA2PRA = (c64.CIA2PRA & $fc) | bank
            if multi
                copy_colors(screen + CELLS)
            apply_control(flags)
            back_b = not back_b
            if flags & FLAG_WARMUP == 0
                frames++
        }
        uword jiffies = socket.jiffies() - t0
        stop_audio()
        c64.SCROLY = saved_d011
        c64.SCROLX = saved_d016
        restore_display()
        return jiffies
    }

    ; A frame's audio: a count, then the samples into the ring buffer.  What
    ; does not fit the free space (measured once: waiting for the player to
    ; free more would pace the whole stream by the audio) is dropped.
    ; Starts playing with the first samples.
    sub recv_audio() -> bool {
        if not recv_exact(&alen, 2)
            return false
        if fill_max == 0
            fill_max = min(alen + alen / 4, RING_SIZE - 1)
        uword rd = read_rd()
        uword fill = audio_wr - rd
        if rd > audio_wr
            fill += RING_SIZE
        uword keep = 0
        if fill < fill_max
            keep = min(alen, fill_max - fill)
        uword n = keep
        while n != 0 {                      ; at most two pieces (the wrap)
            uword chunk = min(n, RING_END - audio_wr)
            if not recv_exact(audio_wr, chunk)
                return false
            uword w = audio_wr + chunk
            if w == RING_END
                w = RING
            audio_wr = w                    ; the NMI only compares it with audio_rd
            n -= chunk
        }
        n = alen - keep
        overruns += n
        while n != 0 {
            uword part = min(n, len(discard))
            if not recv_exact(discard, part)
                return false
            n -= part
        }
        if not audio_running and alen != 0
            start_audio()
        return true
    }

    ; the NMI's read pointer, read again until no tick changed it meanwhile
    ; (assembly: the compiler would take the second read for the first)
    asmsub read_rd() -> uword @AY {
        %asm {{
-           lda  p8v_audio_rd
            ldy  p8v_audio_rd+1
            cmp  p8v_audio_rd
            bne  -
            rts
        }}
    }

    sub start_audio() {
        ; the voices at full output (test bit, pulse, gate, sustain 15): a DC
        ; level that the volume register then modulates, louder on 8580s
        ubyte v
        for v in 0 to 14 step 7 {
            @($d402 + v) = $ff
            @($d403 + v) = $0f
            @($d405 + v) = $00
            @($d406 + v) = $f0
            @($d404 + v) = $49
        }
        nibble = 0
        saved_nmi = peekw(NMI_VECTOR)
        c64.CIA2ICR = $7f                   ; no CIA 2 interrupts while switching
        cx16.r0L = c64.CIA2ICR
        pokew(NMI_VECTOR, &audio_nmi)
        c64.CIA2TAL = lsb(audio_latch)
        c64.CIA2TAH = msb(audio_latch)
        c64.CIA2CRA = %00010001             ; load the latch, continuous, start
        c64.CIA2ICR = $81                   ; timer A underflow -> NMI
        audio_running = true
    }

    sub stop_audio() {
        if not audio_running
            return
        c64.CIA2ICR = $7f
        c64.CIA2CRA = 0
        cx16.r0L = c64.CIA2ICR
        pokew(NMI_VECTOR, saved_nmi)
        audio_running = false
        ubyte v
        for v in 0 to 14 step 7
            @($d404 + v) = 0
    }

    ; timer NMI: the next sample (nibble) to the volume register.  Entered
    ; from the KERNAL's NMI entry through $0318 (nothing saved yet).
    asmsub audio_nmi() {
        %asm {{
            pha
            tya
            pha
            lda  p8v_audio_rd
            cmp  p8v_audio_wr
            bne  _play
            lda  p8v_audio_rd+1
            cmp  p8v_audio_wr+1
            beq  _empty
_play       ldy  #0
            lda  (p8v_audio_rd),y
            ldy  p8v_nibble
            bne  _low
            lsr  a                          ; the high nibble first
            lsr  a
            lsr  a
            lsr  a
            sta  $d418
            inc  p8v_nibble
            bne  _ack                       ; (always)
_low        and  #$0f                       ; then the low one, and the next byte
            sta  $d418
            dey
            sty  p8v_nibble
            inc  p8v_audio_rd
            bne  _ack
            inc  p8v_audio_rd+1
            lda  p8v_audio_rd+1
            cmp  #>p8c_RING_END
            bne  _ack
            lda  #>p8c_RING
            sta  p8v_audio_rd+1
_ack        lda  $dd0d                      ; acknowledge the timer
            and  #$10                       ; and pass the WiC64's handshake on
            ora  p8b_socket.p8v_cia2_icr    ; (the read cleared it)
            sta  p8b_socket.p8v_cia2_icr
            pla
            tay
            pla
            rti
_empty      inc  p8v_underruns
            bne  _ack
            inc  p8v_underruns+1
            jmp  _ack
        }}
    }

    ; true when the CPU runs much faster than the 1 MHz bus clock (turbo).
    ; The C64U starts a program after a reset (run_prg) at 1 MHz and turbo
    ; only takes effect ~2.4 s later: wait up to 3 s after the start for it.
    sub fast_cpu() -> bool {
        repeat {
            ; 128000 cycles: ~7.5 jiffies at 1 MHz, 1 or less from 8 MHz
            uword t = socket.jiffies()
            repeat 100 {
                %asm {{
                    ldx  #0
-                   dex
                    bne  -
                }}
            }
            if socket.jiffies() - t <= 3
                return true
            if socket.jiffies() - start_jiffies >= 180
                return false
        }
    }

    ; receive exactly size bytes to dest; false on EOF, error or RUN/STOP.
    ; RUN/STOP is looked at before every read: a C64 slower than the
    ; stream always finds data waiting, so an empty read may never come
    sub recv_exact(uword dest, uword size) -> bool {
        uword got = 0
        while got < size {
            if @($91) == $7f {              ; RUN/STOP (KERNAL keyboard scan)
                socket.errno = socket.EOK
                return false
            }
            uword n = socket.recv(fd, dest + got, min(size - got, socket.MAX_RECV))
            if n == socket.SOCKET_ERROR {
                if socket.errno != socket.EWOULDBLOCK
                    return false
                empty++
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
