# Overlays (p8p8, C64)

p8p8 can put blocks and subroutines in *overlays*.  On the C64 their code is
kept in a RAM Expansion Unit and copied into a window of main memory
(`$C000`-`$CFE0`, 4064 bytes) when it is called.  These notes come from
`demo/ovltest.p8` and `demo/nettestovl*.p8`, run on a C64 Ultimate
(2026-12-08).  p8p8's own guide is `docs/OVERLAYS.md` in its repository.

## How to use them

```prog8
myblock {
    %overlay 1              ; the whole block in overlay 1
    ...
}
```

or, for blocks of other modules (such as a library), a list at the top of
the program's module, with commas:

```prog8
%overlay 1, socket_uci_hw
%overlay 2, socket
```

The compiler writes `name.prg` and `name.non` (the overlays).  On the first
call into an overlay the program reads `name.non` from the disk it was
loaded from into the REU.  `p8c -meminfo` shows the size of each overlay,
`p8c -overlayinfo` what could go into one.

## What works

All of these pass on a C64 Ultimate, at 1 MHz and at 64 MHz:

- Calls into an overlay, with arguments and return values; an overlay
  calling another overlay; a chain overlay 1 -> 2 -> main -> 3 that goes on
  correctly in each one after the calls return.
- Variables and strings of an overlay's block: they stay in main memory
  (only code goes into the REU), keep their values and stay valid while
  other overlays are in the window.
- Overlays calling each other recursively (5 bytes of stack per call).
- `&sub` of an overlay's subroutine gives the address of its way in, so
  `call()` through a pointer fetches the overlay first.
- A callback into main memory from an overlay, which itself calls another
  overlay.
- `asmsub` in an overlay: register arguments, and results in A and in the
  carry flag.
- `defer` in an overlay's subroutine (p8p8 from 2026-12-08; before, it did
  not build).
- The socket library from an overlay: the whole nettest suite passes with
  `socket_uci_hw` in an overlay, and with `socket` and `socket_uci_hw` in two
  different overlays.

## What does not

- **The overlay file's name** is the one the build wrote (with `-o
  build/ovltestc64.prg`: `ovltestc64.non`); a renamed `.non` file is not
  found (`?cannot load the program's overlays`).  (p8p8 before 2026-12-08
  asked for the source module's name whatever `-o` said;
  `tools/c64u_nettest.sh` takes the name from the generated assembly, so it
  works with both.)
- **Deep recursion between overlays** overruns the 6502 stack: 80 nested
  calls crashed; 16 took 85 bytes.
- **An overlay's subroutine cannot be an interrupt handler** (the compiler
  refuses `cbm.CINV = &overlay.sub`).
- **Unused code in an overlay is removed** like elsewhere, which matters
  when padding an overlay to test sizes.
- The socket library (`socket` and `socket_uci_hw`, about 5.2 KB of code)
  does not fit in one overlay; it is about 1200 bytes too large.

## What it costs

Main memory: about 530 bytes for the overlay support, plus about 32 bytes
for each subroutine that is called from outside its overlay (`-meminfo`:
"the ways in").

Time per call (`demo/ovltest.p8`, a loop of empty subroutines):

| Call | 1 MHz | 64 MHz |
|------|-------|--------|
| a subroutine in main memory (with the loop) | 36.5 us | 0.5 us |
| an overlay that is in the window | 100.5 us | 1.5 us |
| small overlays (251 and 51 bytes) by turns | 430 us | 53 us |
| overlay 1 calling overlay 2 (two fetches) | 847 us | 106 us |
| 3.8 KB overlays by turns | 4.8 ms | 1.0 ms |

Fetching takes about 1.25 us a byte at 1 MHz and 0.27 us at 64 MHz: the
REU's DMA does not get 64 times faster.

**The window comes back.**  When a call into an overlay returns, the
overlay that was in the window before is fetched back, also when the caller
is in main memory and needs none ("speed 2 only, from main": 121 us a call
at 64 MHz, where a call into the overlay in the window takes 1.5 us).  So the first overlay main memory calls
stays "at home", and every call from main memory into another overlay costs
two fetches (in and back).  Keep what main memory calls often in one
overlay, and let code in an overlay call into its own overlay.

Network throughput with the library in overlays (nettest at 64 MHz, bytes
a second):

| Test | Library in main memory | `socket_uci_hw` in overlay 1 | `socket` in 1, `socket_uci_hw` in 2 |
|------|------|------|------|
| bench down 32k | 245760 | 245760 | 218453 |
| bench up 32k | 393216 | 393216 | 245760 |
| bidir 8k | 54613 | 54613 | 36408 |
| bench bidir 16k | 63421 | 63421 | 56173 |
| main program | 22889 | 20833 | 18574 |

With only the hardware layer in an overlay (`%overlay 1, socket_uci_hw`)
there is no measurable cost, and it saves about 2 KB of main memory.
Splitting the library over two overlays costs up to a third of the
throughput, because nearly every call goes from one overlay to the other.

## Loading the overlays

The first call reads `name.non` with the KERNAL (OPEN, CHKIN, CHRIN).  On
a C64 Ultimate with an emulated 1541 that is about 320 bytes a second: 25 s
for ovltest's 7951 bytes.  Make the first overlay call early (at start up,
behind a message), so the wait is not in the middle of the program.

`tools/c64u_nettest.sh` puts a program and its overlays on a disk image,
mounts it on drive A (device 8) and runs the program with the REST API.
The REST upload sets the device number (`$BA`) to 8, so the overlays are
read from that disk.  Wait a moment after mounting before running.
