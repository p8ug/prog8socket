# What the socket library needs from a shared REU library

The socket library (BSD style sockets on the Ultimate's command interface,
and the X16's Calypso) does not use the REU yet.  This document lists what
it would want from one shared library for the REU, so that it can share the
REU with the compiler's overlays, uilib, the editor's page store and the
rest.  It is one project's requirements, written to be collected with the
others' (uilib's `REU-REQUIREMENTS.md`, the editor's `REU.md` and
`XMEM-DESIGN.md`).

It also has what was found while testing p8p8's overlays on a C64 Ultimate
(`docs/overlays.md`), since the overlays are already a user of the REU and
the shared library has to live with them.

## Since: p8p8's `xmem` (2026-12-08)

p8p8's library now has `reu`, `xmem` (regions by name, a catalog in the
REU, kept regions from the REU's end down) and `xstream`; see `reu.md`
and `xmem.md` in p8p8's `lib/docs`.  They answer requirements 1, 2 (the
stream; not the ring yet), 4, 5 (not overlays found from an earlier run)
and 7.  The overlays now come after a catalog of $1000 bytes: overlay n
at `n * $1000` from the start of the area (address 0, or $080000 on an
REU of 2 MB or more), not `(n - 1) * $1000` as below.

`demo/xmemtest.p8` (and `xmemtestovl.p8`, its download and check code and
`xstream` in an overlay) tried them on a C64 Ultimate with a 16 MB REU,
all tests passing at 1 MHz and at 64 MHz:

| | 1 MHz | 64 MHz |
|---|---|---|
| 256 KB download into main memory | 32 KB/s | 270 KB/s |
| the same, each `recv()` appended to an `xstream` | 30 KB/s | 270 KB/s |
| the stream read back and checked byte by byte (Prog8 loop) | 13 KB/s | 700 KB/s |

- The area started at bank 8 ($080000); the stream at $081000 without
  overlays and at $082000 with one, behind it.
- A kept region's counter went up by one on each run of either program
  (each upload resets the C64), so kept regions survive the reset and are
  shared between programs.
- Reads at a position, and across 64 KB banks of the REU, are right.
- `xmem.overlays_size()` counts the catalog as well as the overlays.
- Long `%` is not supported on the 6502 (`position % 251`), as with
  `prog8c`.

## What the socket library would keep in the REU

| Use | Size | How it is used | Step |
|---|---|---|---|
| A download, received now, written to a file later | up to the REU's size, often more than 64 KB | a stream: appended to in pieces of up to 892 bytes (one `recv()`), read from the front in pieces for `diskio`; 24-bit positions | 1 |
| A download kept for another program, or for an REU snapshot | as above | a named region that is still there after the program ends (and after a reset), with its length and a name | 2 |
| An upload from the REU (files sent to a server: `demo/nk.p8` sends a project's sources to a compile server; an IDE would keep them in the REU) | KB to hundreds of KB | read in pieces of up to 893 bytes (one `send()`) | 2 |
| A receive buffer that fills while the main program does something else (disk I/O, a long redraw) | 16-64 KB | a ring: the receiving side appends, the main program takes from the front; the receiving side might later run in an interrupt | 3 |
| Media streaming (`demo/stream.p8`: 2033-byte frames and 4-bit audio, from a ring in main RAM at `$9400-$bfff`) | 64 KB and more | a ring of frames, fetched one at a time | 3 |

Step 1 is the one wanted soon.

### What it costs (measured on a C64 Ultimate)

- The network: about 240 KB a second into main RAM at 64 MHz (nettest
  "bench down", 892 bytes a `recv()`).
- The REU's DMA: about 1.25 us a byte at 1 MHz and about 0.27 us a byte at
  64 MHz (fetches of a 3.8 KB overlay).  The DMA gets about 4.6 times
  faster with the CPU's 64.
- So stashing each `recv()` (892 bytes, about 0.24 ms at 64 MHz) adds about
  7% to a download at full speed.  At 1 MHz the DMA is about 1.1 ms a
  `recv()`; the network rate at 1 MHz has not been measured yet.

## What the socket library does with no REU

Sockets must keep working without an REU: the REU buffers are a feature,
switched on by a constant in `socket_features.p8` (as `TRACK_SOCKETS` is
now), so their code folds out of builds that do not want them.  With the
feature on and no REU (or one too small), the routines that need it fail
with an error (`ENOMEM` or `EOPNOTSUPP`), and a program that cannot do
without says so at startup, with the shared library's standard message.

## Requirements

### 1. Copies that are safe whatever else runs

The most important one, because the REU has several users that do not know
about each other:

- **One call sets every register it depends on and starts the transfer**,
  including the address control register (`$DF0A`) and the interrupt mask
  (`$DF09`), with interrupts off between the first register write and the
  command.  No "set the address now, transfer later" at the lowest level.
- Why: a call into an overlay fetches the overlay by DMA as a side effect,
  in the middle of ordinary code (p8p8's thunk), and p8p8's overlay loader
  writes `$DF0A` and `$DF09` itself.  An interrupt that uses the REU (music,
  a network receive) can come between two register writes of the main
  program.
- NMIs cannot be masked: the rule is that an NMI routine uses the REU only
  if it saves and restores all its registers.  `demo/stream.p8` plays audio
  from an NMI; it reads main RAM now, but a version with the audio in the
  REU would be such a routine.

### 2. Streams and rings in the REU

What the socket library would use most, and what it would rather not write
itself:

- **A stream** in a region: `append(ptr, len)`, `read(ptr, len)` from the
  front (or at a position), `length` as a `long`, `clear()`.  More than 64
  KB, so positions are 24 or 32 bits.
- **A ring** in a region: as the stream, but the front is dropped as it is
  read, with `level` and `room`.  For a ring that the receiving side fills
  from an interrupt, `append` and `read` must be safe against each other
  (only the writer moves the end, only the reader the front).
- Pieces of any length up to the size of the main RAM buffer; the library
  splits a copy where the ring wraps and where a 64 KB REU bank ends.

The socket library would add on top: `recv_to_reu(fd, stream, max)` and
`send_from_reu(fd, stream, ...)`, through its own receive buffer.

### 3. Between files and the REU

- `file_to_reu(name, region)` and `reu_to_file(name, region or stream,
  length)`, through a buffer in main RAM, with `diskio`.
- On the Ultimate, the command interface's DOS target may be able to load
  a file into the REU by itself (to be checked).  That would make this
  fast on the Ultimate, and would help the overlays too (below).

### 4. Regions by name, and a catalog in the REU

As uilib asks: named regions laid out when the program is compiled, their
addresses constants, a total for the startup check, and a report of who
uses what.  For the socket library's step 2 (a download kept for another
program, or for a snapshot) also:

- **A catalog in the REU**, at a place that does not depend on how the
  program was built: a signature, a version, a checksum, and for each
  region its name, owner, address, length used, size, flags (scratch or
  persistent) and a format or build id.
- **Persistent regions are found through the catalog**, not through the
  addresses of the build: a program built later, or another program (a make
  tool after the editor, a file writer after a download), must find them
  where they are.
- **Host tools** can then read an REU image (VICE's `-reuimage` with
  `-reuimagerw`, the C64 Ultimate's REU save and its "REU Preload Image")
  and take a region out of it by name.  That is the "snapshot" way of
  getting a large download onto the PC.

### 5. Living with the overlays

p8p8 keeps overlay n at `(n - 1) * $1000` in the REU, from address 0, and
what the program keeps in the REU "belongs behind the last overlay".

- **The compiler should export where the overlays end** (a constant such
  as `sys.REU_OVERLAYS_END`), and the shared library lays out the
  program's scratch regions from there.
- **Persistent data cannot be "behind the last overlay"**: a build with one
  more overlay would move it.  The editor's recovery headers at "the start
  of extended memory" collide with overlay 1 already.  Persistent data
  belongs where the catalog says, at a place that the overlays never reach
  (for example from the top of the REU down).
- **The overlays as a user of the catalog**: they could be entered as a
  region with the program's name and a build id.  A program that finds its
  overlays already in the REU and intact would not read its `.non` file
  again.  Now every run reads it: 25 seconds for 7951 bytes from the C64
  Ultimate's emulated 1541 (about 320 bytes a second).  A preloaded REU
  image could then carry the overlays too.

### 6. The socket tracking record must not move to the REU as it is

The UCI driver keeps a record of open firmware sockets in the cassette
buffer (`socket_features.TRACK_SOCKETS`), so that `socket.init()` can close
what an earlier program left open.  It works because a reset clears that
RAM, and a reset is also when the Ultimate closes its sockets.  The REU
keeps its contents over a reset: a record there would make `init()` close
handles that the firmware has given to someone else since.  If it ever
moves to the REU, it needs a way to tell that a reset came in between (a
boot id in main RAM, say).  Until then it stays where it is.

### 7. The usual details

- **Lengths**: the REU's length register is 16 bits and 0 means 64 KB.
  Longer copies are split by the library.
- **64 KB REU banks**: whether a copy goes on into the next bank or wraps
  inside its own differs between the 1700/1750/1764, VICE and the Ultimate:
  the library splits there rather than rely on either.
- **The main RAM side sees the CPU's memory map** (`$01`): a stash from under
  a ROM saves the ROM, a copy to `$D000-$DFFF` reaches I/O when I/O is in,
  a fetch under a ROM writes the RAM.  The library either sets `$01` for a
  copy (a flag) or says that the caller must.
- **All four commands**: stash, fetch, swap and compare (verify: for tests
  and checksums of a region), and both fixed address modes: a fixed main
  RAM address for an I/O port or a fill, a fixed REU address for a fill
  from one byte.
- **A fixed main RAM address and the network**: the UCI's data port is one
  address (`$DF1F`).  A DMA from it, with the main RAM address fixed, might
  move received data into the REU without the CPU, if a DMA read moves the
  port on as a CPU read does.  To be tried on an Ultimate before anything
  depends on it.

### 8. Testing

As uilib: VICE with every REU size from 128 KB to 16 MB and without an REU.
Also, for the socket library:

- a C64 Ultimate, at 1 MHz and at 64 MHz: VICE did not show the things
  that went wrong there (the speed of the drive, the DMA in turbo);
- a download of several hundred KB into a stream and out to a file,
  compared with the server's copy;
- a program with overlays and a stream in the REU together, both intact
  after a long transfer;
- a persistent region found again after a reset and after another program
  ran in between.

`tools/nettestd.py` can serve the data (its `SOURCE n` sends n bytes of a
known pattern), and `tools/c64u_nettest.sh` runs a program on the C64
Ultimate.

## What the socket library does not need

- **Swapping code in and out**: that is what the overlays do.
- **Allocation that frees in any order**: a stream or a ring per transfer,
  in a region reserved when the program is compiled (or taken from an
  arena and given back as a whole), is enough.
- **Direct access to the REU's registers**: the routines above are enough,
  apart from the experiment with the UCI's data port.
