;
; The F256K2's way to its WIZnet W6100 (wired Ethernet), for socket_w6100.
;
; The FPGA has a bridge in front of the chip: nine registers at $D8C0-$D8C8
; in I/O page 0 (MMU_IO_CTRL at $0001 is 0 while they are used), $F018C0
; in the flat address space.  Found by trying them (2026-12-24):
;   $D8C0 control: bit 0 on, bits 3-1 the transfer (000 write one byte,
;         001 write a burst, 100 read one byte, 101 read a burst), bit 4
;         empties the FIFOs, bit 5 starts it (it stays set), bit 7 is set
;         while it runs (never seen: a burst of 2 KB took about 330 reads
;         of the register)
;   $D8C1 the SPI frame's control byte: the W6100's block select (BSB) in
;         bits 7-3; bits 2-0 (read/write, the length) the bridge sets itself
;   $D8C3 the byte of a single transfer
;   $D8C4, $D8C5 the W6100's 16 bit address, low and high
;   $D8C6, $D8C7 written: a burst's length; read: the bytes in the receive
;         FIFO (11 bits: 2048 reads 0)
;   $D8C8 the FIFO: a burst write's bytes go in before the start (put in
;         after it, the chip got the first byte over and over); a burst
;         read's come out after it.  2048 bytes at most: 4096 failed
; 64 KB moved in 6 jiffies each way (about 650 KB/s) with these loops.
;
socket_w6100_port {
    %option ignore_unused

    const uword CTRL = $d8c0
    const uword BLOCK = $d8c1
    const uword ONE = $d8c3
    const uword ADDR_LO = $d8c4
    const uword ADDR_HI = $d8c5
    const uword SIZE_LO = $d8c6
    const uword SIZE_HI = $d8c7
    const uword FIFO = $d8c8

    const ubyte ON = $01
    const ubyte WRITE_ONE = $00
    const ubyte WRITE_BURST = $02
    const ubyte READ_ONE = $08
    const ubyte READ_BURST = $0a
    const ubyte RESET_FIFOS = $10
    const ubyte START = $20
    const ubyte BUSY = $80

    ; the most one read() or write() moves
    const uword MAX_BURST = 2048

    ; transfers that were still busy after the wait (they should not be)
    uword stuck

    sub init() -> bool {
        return true
    }

    ; n (1-2048) bytes from the chip's address addr in block (the control
    ; byte: BSB << 3) to buf
    sub read(uword addr, ubyte block, uword buf, uword n) {
        ubyte save = start_read(addr, block, n)
        socket_w6100_fifo.fifo_in(buf, n)
        @($0001) = save
    }

    ; the same to a 24-bit address (dest_lo, dest_bank) of the flat
    ; memory: f256flat only (socket_w6100_fifo.far())
    sub read_far(uword addr, ubyte block, uword dest_lo, ubyte dest_bank, uword n) {
        ubyte save = start_read(addr, block, n)
        socket_w6100_fifo.fifo_in_far(dest_lo, dest_bank, n)
        @($0001) = save
    }

    ; a burst read started (I/O page 0 set): returns the page that was set
    sub start_read(uword addr, ubyte block, uword n) -> ubyte {
        ubyte save = @($0001)
        @($0001) = 0
        setup(addr, block)
        @(SIZE_LO) = lsb(n)
        @(SIZE_HI) = msb(n)
        @(CTRL) = ON | READ_BURST
        @(CTRL) = ON | READ_BURST | START
        wait()
        return save
    }

    ; n (1-2048) bytes from buf to the chip's address addr in block
    sub write(uword addr, ubyte block, uword buf, uword n) {
        ubyte save = @($0001)
        @($0001) = 0
        setup(addr, block)
        @(CTRL) = ON | WRITE_BURST
        socket_w6100_fifo.fifo_out(buf, n)
        @(SIZE_LO) = lsb(n)
        @(SIZE_HI) = msb(n)
        @(CTRL) = ON | WRITE_BURST | START
        wait()
        @($0001) = save
    }

    sub read_byte(uword addr, ubyte block) -> ubyte {
        ubyte save = @($0001)
        @($0001) = 0
        setup(addr, block)
        @(CTRL) = ON | READ_ONE
        @(CTRL) = ON | READ_ONE | START
        wait()
        ubyte value = @(ONE)
        @($0001) = save
        return value
    }

    sub write_byte(uword addr, ubyte block, ubyte value) {
        ubyte save = @($0001)
        @($0001) = 0
        setup(addr, block)
        @(ONE) = value
        @(CTRL) = ON | WRITE_ONE
        @(CTRL) = ON | WRITE_ONE | START
        wait()
        @($0001) = save
    }

    sub setup(uword addr, ubyte block) {
        @(CTRL) = ON | RESET_FIFOS
        @(CTRL) = ON
        @(BLOCK) = block
        @(ADDR_LO) = lsb(addr)
        @(ADDR_HI) = msb(addr)
    }

    sub wait() {
        uword n = 0
        while @(CTRL) & BUSY != 0 {
            n++
            if n == 20000 {
                stuck++
                return
            }
        }
    }
}

; The FIFO's loops, in a block of their own so that they stay in bank 0
; when socket_w6100_port goes into an overlay on f256flat: run from code
; in another bank, each read of the FIFO gives the byte before (the first
; one twice), whether the address is absolute or long (K2, core 02020113,
; 2026-12-26).  Writes and the other registers are right from any bank.
socket_w6100_fifo {
    %option ignore_unused

    asmsub fifo_in(uword buf @R0, uword n @R1) clobbers(A, X, Y) {
        %asm {{
        ldy  #0
        ldx  cx16.r1H
        beq  _rest
_page   lda  $d8c8
        sta  (cx16.r0),y
        iny
        bne  _page
        inc  cx16.r0+1
        dex
        bne  _page
_rest   ldx  cx16.r1L
        beq  _done
-       lda  $d8c8
        sta  (cx16.r0),y
        iny
        dex
        bne  -
_done   rts
        }}
    }

    ; true where fifo_in_far() is there: in the 65816's native mode with
    ; flat memory (f256flat)
    asmsub far() -> bool @A {
        %asm {{
        .if p8_f256_native != 0
        lda  #1
        .else
        lda  #0
        .endif
        rts
        }}
    }

    ; n bytes of the FIFO to the 24-bit address dest (bank: its top byte),
    ; with the 65816's long indirect store.  Without native mode (f256) it
    ; does nothing: far() is false there
    asmsub fifo_in_far(uword dest @R0, ubyte bank @R1, uword n @R2) clobbers(A, X, Y) {
        %asm {{
        .if p8_f256_native != 0
        .cpu "65816"
        ldy  #0
        ldx  cx16.r2H
        beq  _rest
_page   lda  $d8c8
        sta  [cx16.r0],y
        iny
        bne  _page
        inc  cx16.r0+1
        bne  +
        inc  cx16.r0+2
+       dex
        bne  _page
_rest   ldx  cx16.r2L
        beq  _done
-       lda  $d8c8
        sta  [cx16.r0],y
        iny
        dex
        bne  -
_done
        .endif
        rts
        }}
    }

    asmsub fifo_out(uword buf @R0, uword n @R1) clobbers(A, X, Y) {
        %asm {{
        ldy  #0
        ldx  cx16.r1H
        beq  _rest
_page   lda  (cx16.r0),y
        sta  $d8c8
        iny
        bne  _page
        inc  cx16.r0+1
        dex
        bne  _page
_rest   ldx  cx16.r1L
        beq  _done
-       lda  (cx16.r0),y
        sta  $d8c8
        iny
        dex
        bne  -
_done   rts
        }}
    }
}
