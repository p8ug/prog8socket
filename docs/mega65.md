# MEGA65 networking: memory, pitfalls and testing

What we learned getting the socket library onto the MEGA65's Ethernet
(the `socket_megaip` driver, with mega-ip as the TCP/IP stack), and how to
test networking in Xemu and on a real machine.  Written for anyone
porting a program to the MEGA65 with this library.  The driver's own
reference (limits, feature switches, results) is in
[drivers.md](drivers.md#mega-ip-mega65-ethernet).

## The pieces

- **mega-ip** (Scott Hutter's TCP/IP stack for BASIC 65, public domain)
  is built with 64tass into `ETH.BIN` (`make build/ETH.BIN`, from
  `MEGAIP_DIR`, default `../mega-ip`).  It is a binary blob with a jump
  table; the program never links it.
- **`src/socket_megaip.p8`** loads `ETH.BIN` in `init()`, and calls it
  through a small stub that maps it in and out.
- The **MEGA65's Ethernet controller** (45E100) has no TCP of its own,
  unlike the C64 Ultimate or the Calypso: everything runs on the 45GS02,
  and only while the program calls the library.

## Memory map

What networking takes, in the MEGA65's 28-bit (physical) addresses.
Keep the program's own data, p8p8's overlays and anything loaded by DMA
out of these.

| Physical | What | Notes |
|---|---|---|
| `$42000-$477BF` | mega-ip's code, jump tables, state | `ETH.BIN` is loaded here (about 22 KB; `$42000-$477C9` today) |
| `$47600-$477BF` | mega-ip's ML jump table | part of the above |
| `$477C0-$477FF` | mega-ip's ML call staging area | |
| `$47800-$47FFF` | mega-ip's send ring (2 KB) | |
| `$50000-$50FFF` | mega-ip's receive ring (4 KB) | bank 5 |
| `$51000-$515FF` | one saved out-of-order segment (1460 bytes) | bank 5 |
| `$01E00-$01EFF` | the driver's stub (copied in by `init()`) | free KERNAL memory, below the program; must stay outside `$2000-$7FFF` |
| `$FFDE800-` | the controller's frame buffers | I/O, not RAM |
| `$D6E0-$D6EF` | the controller's registers | MAC address at `$D6E9-$D6EE` |

So, with networking: **banks 4 and 5 from `$42000` to `$515FF` belong to
mega-ip.**  The rest of banks 4 and 5 is free, but keeping out of both
banks is the simple rule.

### What this means for p8p8

- p8p8 keeps **overlays** in the attic RAM (`$8000000-$801FFFF`) on the
  MEGA65, and copies them into the window at `$A000-$BFFF`: no conflict.
  The target file's `overlay_store` can move them to `$40000` (banks 4
  and 5), the other place p8p8 documents: **that does conflict with
  mega-ip**.  Do not use it in a program with networking.
- The program itself runs in bank 0 from `$2001`, up to `$A000` with
  overlays.  While mega-ip runs, the stub maps CPU `$2000-$7FFF` to bank
  4; the program's code and data there are out of sight until the call
  returns.  Buffers handed to `send()`/`recv()` are reached by physical
  address (bank 0), so they can be anywhere in bank 0.
- p8p8's virtual registers (`cx16.r0` ...) are at `$1FE0-$1FFF`, above
  the stub.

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

mega-ip runs with CPU `$2000-$7FFF` mapped to `$42000` (MAP A=$00
X=$E4 Y=$00 Z=$83: the KERNAL stays at `$E000`).  The stub at `$1E00`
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
  card (the long name, as the PC wrote it): `eth.bin` is not found,
  `ETH.BIN` is.  Xemu's virtual SD card does not care, so this shows only
  on the machine.
- **The MAC address** comes from the SD card's config sector; Xemu's may
  hold none, and frames sent from MAC 0 are dropped by a Linux bridge.
  The driver makes one up (`02:4D:36:35:xx:xx`) when the registers read
  0.

## mega-ip pitfalls

- **One TCP connection**, no UDP.  `listen()` uses that same connection.
- **Timeouts counted in polls, not time.**  ARP gives up after 15 polls
  times 8 tries: polled as fast as the machine runs, the first connect to
  a host failed long before its ARP reply could come.  The driver polls
  once a frame while ARP is pending (connect and DNS).
- **Local ports start at 49153 on every load** (and the count runs on
  past 65535 to 0).  A program run again reused the ports of its last
  run, which the server still kept in TIME_WAIT, and connects failed.
  The driver picks a random start and keeps the count itself.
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
MEGA65's system files.  Or use a card reader.  `ETH.BIN` goes next to the
`*.M65` files, in capitals.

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
  loads (`ETH.BIN` goes there).  `-dumpscreen` writes the screen as text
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
