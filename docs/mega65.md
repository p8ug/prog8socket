# MEGA65 networking: memory, pitfalls and testing

What we learned getting the socket library onto the MEGA65's Ethernet
(the `socket_megaip` driver, with mega-ip as the TCP/IP stack), and how to
test networking in Xemu and on a real machine.  Written for anyone
porting a program to the MEGA65 with this library.  The driver's own
reference (limits, feature switches, results) is in
[drivers.md](drivers.md#mega-ip-mega65-ethernet).

## The pieces

- **mega-ip** (Scott Hutter's TCP/IP stack for BASIC 65, public domain)
  is built with 64tass into **`ETHML.BIN`** (`make build/ETHML.BIN`, from
  `MEGAIP_DIR`, default `../mega-ip`): mega-ip built to run from bank 1
  instead of the stock bank 4 (see [below](#why-bank-1)), without
  what only BASIC uses ([the ML-only build](#the-ml-only-build)), and
  with three TCP sockets ([several sockets](#several-sockets)).  It
  needs the `prog8` branch of the fork gillham/mega-ip, which lets
  64tass's `-D` choose the banks, `ML_ONLY` and the sockets.  A build is
  in `bin/ETHML.BIN` (from commit `9a22d06`, [bin/README.md](../bin/README.md)),
  so a program can hand it out without mega-ip or 64tass.  It is a binary blob with a jump table; the
  program never links it.
- **`src/socket_megaip.p8`** loads `ETHML.BIN` in `init()`, and calls it
  through a small stub that maps it in and out.  It refuses any other
  build, such as the stock `ETH.BIN` or the earlier `ETH1.BIN`
  (`ENODEV`).
- The **MEGA65's Ethernet controller** (45E100) has no TCP of its own,
  unlike the C64 Ultimate or the Calypso: everything runs on the 45GS02,
  and only while the program calls the library.

## Memory map

What networking takes, in the MEGA65's 28-bit (physical) addresses.
Keep the program's own data, p8p8's overlays and anything loaded by DMA
out of these.

| Physical | What | Notes |
|---|---|---|
| `$12000-$177BF` | mega-ip's code, jump tables, state | `ETHML.BIN` is loaded here (about 22 KB, `$12000-$177C9`) |
| `$17600-$177BF` | mega-ip's ML jump table | part of the above |
| `$177C0-$177FF` | mega-ip's ML call staging area | |
| `$17800-$17FFF` | free in mega-ip's window, for its code to grow into | the send ring before it moved |
| `$18000-$18FFF` | mega-ip's receive ring (4 KB) | |
| `$19000-$195B3` | one saved out-of-order segment (1460 bytes) | |
| `$19600-$19671` | socket 0's context, while another is in use | 114 bytes |
| `$19800-$19FFF` | mega-ip's send ring (2 KB) | aligned to its size |
| `$1A000-$1AFFF` | not mega-ip's: `mega65_fb`'s cells | |
| `$1B000-$1CFFF` | socket 1: receive ring `$1B000`, send ring `$1C000`, saved segment `$1C800`, context `$1CE00` | |
| `$1D000-$1EFFF` | socket 2, the same at `$1D000` | |
| `$01E00-$01EFF` | the driver's stub (copied in by `init()`) | free KERNAL memory, below the program; must stay outside `$2000-$7FFF` |
| `$FFDE800-` | the controller's frame buffers | I/O, not RAM |
| `$D6E0-$D6EF` | the controller's registers | MAC address at `$D6E9-$D6EE` |

So, with networking: **bank 1 from `$12000` to `$19FFF` and from
`$1B000` to `$1EFFF` belongs to mega-ip.**  The receive ring, saved
segment and send ring in the rows from `$18000` are socket 0's.  That is BASIC 65's variable space, which a compiled program
does not use (BASIC's variables are gone after the program).  Banks 4
and 5 are all the program's.

### Why bank 1

The stock mega-ip runs from bank 4 (`$42000`), with its receive ring in
bank 5, because it was written for BASIC programs, whose variables are in
bank 1.  For a Prog8 program that is the wrong way round: banks 4 and 5
are where `mega65_fb` keeps its two pages and `mega65_tiles` its tiles,
and bank 1's `$12000-$1F7FF` (about 54 KB between the DOS's variables at
`$10000-$11FFF` and the colour RAM showing through at `$1F800`) is free.

**It can only be at `$12000`.**  The code is assembled at `$2000`, and its
DMA lists name its own buffers as `EXEC_BANK` and the buffer's CPU
address: CPU `$2xxx` must be `$x2xxx` of its bank.  The first try loaded
it at `$13000` (to keep clear of `mega65_fb`'s cells, then at `$12000`):
its DMA went 4 KB low, no ARP reply was ever read, and every connect
failed.  So mega-ip takes `$12000-$17FFF`, all of its window; the
receive ring, the saved segment and the send ring can be anywhere in the
bank and follow from `$18000`.  `mega65_fb`'s cells moved to `$1A000` instead (p8p8 lib
branch `fb-cells-1a000`).

The build (`make build/ETHML.BIN`):

```
64tass eth.asm --nostart -D EXEC_BANK=1 -D RING_BUFFER_BANK=1 \
    -D 'RING_BUFFER_BASE=$8000' -D 'TCP_OOO_BUFFER_BASE=$9000' \
    -D ML_ONLY=1 -D TX_RING_BANK=1 -D 'TX_RING_BASE=$9800' \
    -D TCP_SOCKETS=3 -D 'EXTRA_SOCKETS_BASE=$B000' -o ETHML.BIN
```

Without `ML_ONLY` (the first bank 1 build, `ETH1.BIN`) it differs from
the stock build in 26 bytes, all of them those banks and bases.  The
driver maps CPU `$2000-$7FFF` to `$12000` (MAP A=`$00` X=`$E1`), and
checks at build time that its load address is `$2000` in the bank it
expects.  mega-ip's ML table entry `$7609` returns the bank a build was
made for, plus `$80` in the ML-only build (0 in builds from before it),
and `init()` refuses anything but `$81`.

Tested: nettest and a soak on a MEGA65 (60 minutes) and in Xemu (5), and a
program that drew on both `mega65_fb` pages, ran traffic and loaded a
file into bank 4 during a connection: pages, cells and data all intact.

### The ML-only build

What limits mega-ip is the window, not bank 1.  Everything it reaches with
the CPU must fit in CPU `$2000-$7FFF` (24 KB, `$12000-$17FFF`).  The stock
build fills it but for about 360 bytes (93 now).  `-D ML_ONLY=1` leaves out the
code no machine-language caller needs, about 1.3 KB: the BASIC string
calls (`ETH_TCP_SEND`, `ETH_TCP_SEND_STRING`, the BASIC string DNS
calls), PETSCII translation, the byte-at-a-time receive (`RBUF_GET`), the
staged call path (`ETH_ML_CALL_STAGED`), `ETH_INIT_ML_SAFE`, and the
getters for the gateway, netmask, DNS server and remote address (the
driver can read those in bank 1 itself).  Their jump table entries stay
where they are and return zero, so the other entries keep their
addresses.

What was left out was found by reachability: everything the driver's
calls cannot reach, through calls, jumps, branches, references and
running on into the next label (also through mega-ip's inline DMA lists,
`sta $D707` followed by the list).  The builds without `ML_ONLY` are
byte for byte what they were.

### The send ring out of the window

`TX_RING_BANK` and `TX_RING_BASE` (`-D`; by default `$7800` of
`EXEC_BANK`, the stock place) say where the send ring is.  mega-ip
reaches it with a 28-bit pointer (`[$FB],z`, `$FB-$FE` saved and put
back, as for the receive ring) instead of CPU addresses, so it can be
outside the window.  `ETHML.BIN` has it at `$19800`, the 2 KB-aligned
slot below `mega65_fb`'s cells, which frees `$7800-$7FFF` of the window.
Build-time checks keep it clear of mega-ip's code, the receive ring and
the saved segment.

The pointer costs 70 bytes of code and a little time per queued byte; no
difference showed in the benchmarks on the MEGA65 (download 16, upload
23, both ways 22 jiffies for 32 KB, the same as with the ring in the
window, on the same day).

### Room in the window

In `ETHML.BIN`:

| CPU | What | Free |
|---|---|---|
| `$2000-$73CF` | public jump table, state, two 1600-byte packet buffers, code | |
| `$73D0-$75FF` | | 560 bytes |
| `$7600-$76B3` | ML jump table and the routines after it | |
| `$76B4-$77BF` | | 268 bytes |
| `$77C0-$77FF` | ML call staging area | |
| `$7800-$7FFF` | | 2048 bytes |

So about 2.8 KB for new code (as of December 2026, with the sockets,
which took 572 bytes), against 11 bytes before the ML table and 121
after it in the stock build: code that both builds have and that does
not fit goes after the table (the receive DMA routine is there).  New code past `$7800` needs its own `* = $7800` block,
since the ML table and the staging area sit in between.  Bank 1 has room
after mega-ip at `$1F000-$1F7FF` (and more with fewer sockets), but
only for what mega-ip reaches by pointer or DMA, like the rings.

If a feature needs more room for code still, in order of effort:

1. **Move the two packet buffers out**: about 3 KB.  Harder: the code
   reads and writes them with the CPU.
2. **Map `$8000-$9FFF` as well** during calls, a 32 KB window.  The
   program's code there is out of sight during a call, like `$2000-$7FFF`
   now.  But the DMA rule puts that block at `$18000`: the receive ring and
   the saved segment would move up, and `mega65_fb`'s cells would be in the
   way again.  `$0000-$1FFF` cannot be mapped (the stub is at `$1E00`).

### Several sockets

mega-ip has one TCP connection.  `-D TCP_SOCKETS=n` (1 to 8; 1 is the
stock build) gives it n, one at a time in its state, as a CPU switches
processes:

- Everything one connection keeps from one call to the next (ports and
  addresses, sequence numbers, timers, the rings' indexes and places,
  latched events) is now one block of 114 bytes, the context.  Each
  socket keeps a copy of it in the ring bank; **switching** saves the
  block to the socket's copy and loads another's, two DMA copies.
- Each socket has its own **rings**: socket 0 the ones a one-socket build
  has, socket n `$2000` bytes at `EXTRA_SOCKETS_BASE + (n-1) * $2000`
  (receive ring, send ring, saved segment, context).
- The caller **selects** a socket (ML table `$760C`, A = the socket; C=1
  for none such, X = the number of sockets); the calls that follow act
  on it.  `$7612` reads the selected socket's events, as the status
  poll returns them.
- A received **TCP segment** goes to the socket with its addresses and
  ports, or else to one listening on its port: that socket is switched
  in while the segment is handled, and the selected one back after.  A
  segment for none gets a reset, as before.
- The **status poll** runs the timers and sends of every socket with
  work to do (data queued or unacknowledged, a close or handshake under
  way, a window update due), switching each in and back; an idle
  connection is not switched in.  It returns the selected socket's
  events in A, as before, and in X a bit for each other socket with
  events waiting (or closed), so the driver reads only those.
- ARP, DNS, DHCP, ping and the deferred frame stay the stack's, not a
  socket's.  The driver waits for `connect()` and `resolve()` and makes
  one at a time, so they never overlap.

It takes 572 bytes of code and tables (only in the ML-only build: the stock build
has no room).  mega-ip's own tests (`tests/test_sockets.py`, on its
simulator) cover data and resets reaching the right socket, sends and
retransmits of a socket that is not selected, a full ring in one and
not the other, a listener beside a connection, and a segment for no
socket; the whole suite passes on the one-socket build.

The driver keeps which fd has which socket, `MAX_CONNECTIONS` is 3, and
the listener sits in a free socket: one taken by `accept()` moves the
listener to another.

### What this means for p8p8

- p8p8 keeps **overlays** in the attic RAM (`$8000000-$801FFFF`) on the
  MEGA65, and copies them into the window at `$A000-$BFFF`: no conflict.
  `overlay_store = $40000` (banks 4 and 5), the other place p8p8
  documents, is fine too now.
- The program itself runs in bank 0 from `$2001`, up to `$A000` with
  overlays.  While mega-ip runs, the stub maps CPU `$2000-$7FFF` to
  `$12000`; the program's code and data there are out of sight until the
  call returns.  Buffers handed to `send()`/`recv()` are reached by
  physical address (bank 0), so they can be anywhere in bank 0.
- p8p8's virtual registers (`cx16.r0` ...) are at `$1FE0-$1FFF`, above
  the stub.  Nothing else in p8p8's library uses `$1E00-$1FDF`.

### p8p8's library modules

What the modules of p8p8's MEGA65 library use, against mega-ip's
`$12000-$19FFF` and `$1B000-$1EFFF`:

| Module | Memory it uses | With networking |
|---|---|---|
| overlays | attic RAM `$8000000-$801FFFF` (or banks 4 and 5 with `overlay_store = $40000`) | fine |
| `xmem` | attic RAM from `$8020000` | fine |
| `mega65_fb` | its two pages at `$40000` and `$50000`, their cells at `$1A000` and `$1A800` | fine, with the cells moved (lib branch `fb-cells-1a000`; before it they were at `$12000` and `$12800`: **conflict**) |
| `mega65_tiles` | the tiles' pixels from `$40000` on, the cells at `$5E000` | fine |
| `mega65_sprites` | the pointer list in the program (bank 0); the pictures where the program puts them | fine with the pictures outside mega-ip's memory |
| `mega65_audio` samples, `mega65_files.load`, `mega65_dma`, `farmem` | the addresses the program gives | the same rule |
| `cx16.rambank(n)` | maps bank 1, 4 or 5 in at `$A000` | **conflict**, see below |

Free in bank 1 with networking: `$1A000-$1AFFF` (`mega65_fb`'s cells)
and `$1F000-$1F7FF`.

**`cx16.rambank()`.**  p8p8's `syslib` for the MEGA65 has the X16's RAM
banks by mapping bank 1, 4 or 5 in at `$A000`.  Two problems with
networking:

- The stub maps the program back with fixed values (A=X=Y=0, Z=`$83`),
  not with what was mapped before.  After any socket call a RAM bank
  that was chosen is no longer mapped in, while `cx16.current_bank`
  still says it is.  Call `cx16.rambank(n)` again after a socket call,
  or do not use it.
- The X16 banks that fall in bank 1 from `$12000` are mega-ip's memory
  (not tried).

Overlays do not have this problem: p8p8 runs with the mapping the stub
puts back, and an overlay comes into `$A000-$BFFF` by a DMA copy, not by
mapping.

### Zero page

| Address | Used by mega-ip | Notes |
|---|---|---|
| `$45-$48` | its 32-bit DMA/block pointer | mega-ip saves and restores them itself; the stub's send loop does the same |
| `$FB-$FE` | its receive-ring pointer | **not** saved: any call into mega-ip overwrites them |

p8p8 puts `P8ZP_SCRATCH_W1` and `P8ZP_SCRATCH_W2` at `$FB-$FE` on this
target.  They are scratch (never kept across a call), so the library
works, but assembly of your own must not keep a value there across a
socket call.

## The calling stub and interrupts

mega-ip runs with CPU `$2000-$7FFF` mapped to `$12000` (MAP A=$00
X=$E1 Y=$00 Z=$83: the KERNAL stays at `$E000`).  The stub at `$1E00`
maps it in, calls it, and maps the program back (A=X=Y=0, Z=$83).

**Interrupts must be off while mega-ip is mapped in.**  With them on, the
KERNAL's interrupt handler ran with mega-ip in place of the program, and
the program died at a random point: in Xemu, 2 runs of 3 stopped with
the CPU looping in the KERNAL (`$E783`).  It had not shown before, and
never showed on the machine, which is why it took a while to find.  The
stub sets I before mapping in and gives the caller its I flag back
after mapping out; mega-ip itself only ever `php`/`sei`/`plp`s.  A
program with its own raster interrupts gets them late by the length of
one call, not lost.

## MEGA65 pitfalls (not networking-specific)

- **`cbm.RDTIM` is the time of day**, not a jiffy counter: a timeout
  built on it waits forever.  Use the frame counter at `$D7FA` (one per
  frame); the library's `socket.jiffies()` does, on every target.
- **The hardware random number generator** (`$D7EF`) has a ready bit:
  wait until `$D7FE` bit 7 is clear before reading (mega-ip does; the
  driver does too, for its random local port).
- **Hyppo's file load finds only names that are all capitals** on the SD
  card (the long name, as the PC wrote it): `ethml.bin` is not found,
  `ETHML.BIN` is.  Xemu's virtual SD card does not care, so this shows only
  on the machine.
- **The MAC address** comes from the SD card's config sector; Xemu's may
  hold none, and frames sent from MAC 0 are dropped by a Linux bridge.
  The driver makes one up (`02:4D:36:35:xx:xx`) when the registers read
  0.

## mega-ip pitfalls

- **TCP only**, no UDP.  The stock build has one connection; ETHML.BIN
  is built with three (see "Several sockets"), and `listen()` takes one
  of them.
- **ARP requests were never answered** on real hardware.  mega-ip drops
  frames the core marks multicast, and the core marks a broadcast as
  multicast too (its group bit is set), so every "who-has" was lost.
  It went unseen while the peer still had the MEGA65 in its ARP cache:
  a Mac forgets it after about 20 minutes, and then the soak failed
  with every connect refused.  Xemu marks a broadcast as broadcast
  only, so it never showed there.  Fixed in this project's mega-ip:
  only frames marked multicast and not broadcast are dropped.
- **Timeouts counted in polls, not time.**  ARP gives up after 15 polls
  times 8 tries: polled as fast as the machine runs, the first connect to
  a host failed long before its ARP reply could come.  The driver polls
  once a frame while ARP is pending (connect and DNS).
- **Local ports start at 49153 on every load** (and the count runs on
  past 65535 to 0).  A program run again reused the ports of its last
  run, which the server still kept in TIME_WAIT, and connects failed.
  The driver picks a random start and keeps the count itself, and it
  skips the ports of its other open connections (after 16384 connects
  the count comes round to one kept open all along).
- **DNS:** with a static address and no DNS server set, mega-ip uses
  8.8.8.8, which does not know names that only the LAN's server has.
- Nothing runs in the background: the program must keep calling the
  library (`recv()`, `send()`, `accept()`), or frames wait in the
  controller (it holds three) and the peer retransmits.

## Testing on a real MEGA65

The MEGA65 takes programs over Ethernet with **`etherload`** (part of
mega65-tools, also inside M65Connect):

1. On the MEGA65, press **SHIFT + £**: the power light blinks yellow and
   green.  It needs DIP switch 2 on the mainboard (on from the factory
   since 2024).
2. `etherload -D` lists the MEGA65s that answer (IPv6 link-local, UDP
   port 4510).  The firewall on the PC must allow `etherload` and
   `mega65_ftp` (they get the answers on UDP 4510); with Little Snitch
   both needed a rule.
3. `etherload -r prg` sends a program and runs it.  `-i <address>%<if>`
   names the machine instead of looking for it.
4. After the program ends at `READY.` **the MEGA65 is still listening**,
   so the next `etherload -r` works without touching it.  A reset or
   power cycle ends it: SHIFT + £ again.

Copying files to the SD card: `mega65_ftp -e` (and `etherload -b`, which
halts the machine) need `ETHLOAD.M65` in the card's root, one of the
MEGA65's system files (`mega65_ftp -i <address> -c 'put ETHML.BIN'` from
`build/`; it worked once the firewall let it through).  Or use a card
reader.  `ETHML.BIN` goes next to the `*.M65` files, in capitals.

In this project, with the MEGA65 listening:

```
make run-m65-nettest M65_ADDRESS=192.168.1.65 M65_GATEWAY=192.168.1.1 \
    M65_DNS=192.168.1.1 SERVER_NAME=myhost.lan ETHERLOAD=/path/to/etherload
make run-m65-soak SOAK_MINUTES=5 ...
```

`M65_ADDRESS` and friends give a static address; leave them out for
DHCP (it works on the machine).  `tools/m65_nettest.sh` starts
`nettestd.py`, sends the program and prints the results.

## Testing in Xemu

The macOS `xmega65` has **no Ethernet**: networking needs a Linux build
of Xemu, which has `-ethertap`.  Ours runs on a Linux host on the LAN:

- **A TAP device in a bridge** with the LAN: `tap0` persistent and owned
  by the user, a port of `br0`.  With STP off (`stp_state` and
  `forward_delay` 0) the port forwards as soon as Xemu opens it; no wait
  needed after starting Xemu.
- **Run it headless:**

  ```
  xmega65 -headless -besure -ethertap tap0 -prg test.prg \
      -hdosvirt -hdosdir sd -dumpscreen screen.txt
  ```

  `-hdosvirt -hdosdir sd` makes a host directory the SD card for file
  loads (`ETHML.BIN` goes there).  `-dumpscreen` writes the screen as text
  when Xemu exits: the way to read a test's results.  Xemu's log ends
  with `CPU: Execution ended at PC=$xxxx`: where the program was when it
  was stopped (in the KERNAL around `$E1xx` is `READY.`, anywhere else is
  a program that never finished).
- **A new SD card image shows the onboarding screen** and waits for a
  key; headless, it never gets past it.  Copy sector 1 (the config
  sector) from an image that has been through it (back the image up
  first).
- **DHCP did not work in Xemu** although the bridge is on the same LAN
  where the machine gets an address; a static address
  (`M65_ADDRESS=...`) does.  Cause not found.
- In this project: `make run-xemu-nettest` / `run-xemu-soak`, with
  `XEMU_HOST=<linux host>` to run it there over ssh (the files go to
  `~/libnet_m65`).  See [demos](demos.md#running-in-xemu).
- If the Linux host's login shell is not sh-like (fish), send commands
  as `ssh host bash -s <<'EOF' ... EOF` or `bash -c`.
- **Xemu is not the machine.**  Timing differs (Xemu was 2-7 times
  slower per transfer here), the SD card is case-blind, the MAC may be 0,
  and the interrupt bug above showed only in Xemu.  Test on the machine
  before trusting a result.

## Ways to find out what went wrong

- **First suspect for odd corruption: zero page `$FB-$FE`.**  mega-ip
  overwrites them on every call without saving them, and p8p8 keeps its
  scratch words `P8ZP_SCRATCH_W1`/`W2` there.  Scratch may be clobbered
  by a subroutine call, and nothing has been seen to break, so the stub
  does not save them (it would cost every call).  If a value goes wrong
  around a socket call, check whether code (generated or your own)
  keeps something there across it; saving the 4 bytes in the stub
  (`mip_call`, `mip_send`) is the fix to try.

- **A scratch program that reports to the server.**  `nettestd.py`
  prints `LOG <text>` lines it gets on a connection, so a small program
  can send what it saw (state bits, times in frames) without anyone
  reading the MEGA65's screen.
- **Print mega-ip's status bits**: `CONNECT_POLL`'s bits showed the
  first connect failing at once with ARP still pending, which led to the
  ARP fix.
- **Run it several times.**  The interrupt bug passed one run, then hung
  two; one passing run proves little.
- **Bisect with worktrees**: `git worktree add --detach <dir> <commit>`,
  build there, run the old build the same way.  An old commit that now
  fails tells you the cause is older than the change you suspect.
