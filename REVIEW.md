# Review: `src/libnet_uci.p8` vs. the UCI specs

Reviewed `src/libnet_uci.p8`, plus `src/socket.p8` and `src/main.p8` where
they use it, against:

- `uci_docs/command interface.docx` (Command Interface Register API v1.1)
- `uci_docs/uci_network_target.docx` (UCI Network Target v1.0)
- `uci_docs/ultimateii-dos-lib/src/lib/ultimate_lib.c`

Status: compiles for C64 (`prog8c -check -srcdirs src -target c64`; there
is no `check` target in the Makefile). Not tested on hardware.

## Likely bugs

### 1. `sendcommand` stops waiting before the reply is ready (`libnet_uci.p8:251`)

After the push, `while isbusy() {}` waits on CMD_BUSY (bit 0). The spec only
says that bit means "there is a pending command in the command memory." The
state that matters is the STATE field: the reply is ready when it leaves
`01` (Command Busy) for `10` (Data Last) or `11` (Data More). The C library
waits on exactly that: `while (state1==0 && state0==1)`.

If CMD_BUSY clears as soon as the Ultimate takes the command, but before it
has built the reply, then:

- `readdata()` and `readstatus()` find nothing and return 0.
- `accept()` writes DATA_ACC, which the spec says is ignored outside a data
  state.
- The reply arrives later. The state machine then sits in Data Last until
  the next `sendcommand`, which goes into its "not idle → abort" loop.

This would also explain why `main.p8` polls `socket.success()` for 180
jiffies after connecting. That poll does nothing useful: `success()` only
looks at the `uii_status` buffer and never reads the hardware again.

**Fix:** wait while `(status_reg & $30) == $10`.

### 2. `connect()` always returns 0 instead of the socket handle (`:288`)

The spec says OPEN_TCP and OPEN_UDP return the socket handle in the first
data byte. The C library does `return uii_data[0]`. `socket.create()` also
hardcodes 0. If the firmware hands out any other handle, which is likely
after a reconnect, every read, write and close goes to the wrong socket.

### 3. `readdata()` cap cuts off full reads (`:169`)

The loop stops at `MAX_SOCKET_READ` (892). But `socketread` allows a request
of 892 bytes, and that reply is 2 header bytes plus 892 data bytes, 894 in
total. The last 2 data bytes are left in the queue and thrown away by
`accept()`, while the header still says 892. The buffer holds
`DATA_QUEUE_SZ*2` bytes, so the cap should be `DATA_QUEUE_SZ` (or the buffer
size minus 1 for the terminator).

### 4. A retry after an error sends the wrong bytes (`:239-249`)

`i` is only zeroed when the sub is entered. Prog8 does re-zero locals on each
call, so the first attempt is fine. But if ERROR is set and the `while` loop
goes round again, it sends `buffer[count..2*count-1]`. Reset `i = 0` inside
the loop.

### 5. `socketread` can return a stale length (`:342`)

If the reply has fewer than 2 data bytes (an error status, or bug #1),
`uii_data[1]` still holds the previous call's value. Check `readdata()`'s
return value is at least 2 first.

Note that the `$FFFF` "no data yet" value is not in the v1.0 network spec.
It only shows up as a convention in the C library (`uii_tcp_nextchar` loops
on `-1`).

### 6. `socketwrite` overflows for lengths over 252 (`:356-362`)

- `for i in 0 to length` copies `length+1` bytes. That's harmless at 252 or
  less.
- For `length` 253–255, `i+3` wraps as a ubyte and overwrites
  `uii_cmdbuf[0..2]`, the target, command and socket bytes.
- `$03 + length` also wraps the count.

Only a comment enforces the 252 limit. It also always returns `length`, but
the spec returns the actual bytes sent as a 2-byte little-endian value in
`uii_data[0..1]`. As a result, `send_chunks`' `if sent == 0 break` can never
fire.

## Deviations from the spec / robustness

### 7. Recovery when the state isn't idle (`:218-226`)

The code spins writing ABORT and printing on every pass. If the state is
Data Last or Data More because an earlier reply was never accepted, the
right recovery is DATA_ACC. ABORT is for a command still being processed.
Something like: in a data state, drain and ACK; in Command Busy, ABORT and
wait for ABORT_P (bit 2) to clear.

### 8. `abort()` wait is far too short (`:97`)

`repeat 20` lasts tens of microseconds. The spec says the Ultimate software
polls the abort flag, so it may take milliseconds. It also tests
`status_reg == $00`, when it should test for ABORT_P clear and STATE idle.
Use a jiffy-based timeout.

### 9. A hard halt on the error bit (`:235`)

`repeat {}` locks the machine if ERROR is set while waiting for busy to
clear. It would be better to clear the error and return a failure.

### 10. `accept()` could hang

If DATA_ACC is written outside a data state, it isn't clear from the spec
that status bit 1 ever clears. Combined with bug #1, this could spin forever
while printing "wait for ack." There should be a timeout and no printing in
that loop.

### 11. Detection ignores the IRQ case (`:116`)

v1.1 says the ID register reads `$49` instead of `$C9` while an IRQ is
active. That's fine for now because the IRQ bit is never set, but
`(id_reg & $7F) == $49` is more future-proof.

### 12. Unchecked sizes

- Hostname length isn't checked: `4 + len + 1` must fit in the 256-byte
  `uii_cmdbuf`.
- `readstatus` uses a `ubyte i`, so a full 256-byte status queue would wrap
  it and overwrite `uii_status[0]` with the terminator. This is unlikely in
  practice.

### 13. Multi-block replies aren't handled

Neither library deals with the Data More state (`11`): after the ACK the
state returns to Command Busy and another block follows. This is fine as
long as each reply stays at 896 bytes or less, which holds for the current
commands.

## Where this code is more correct than the C library

Don't copy these from `ultimate_lib.c`:

- **It checks the wrong bit for ERROR.** It tests `(*statusreg & 4)`, which
  is ABORT_P. ERROR is bit 3 (`$08`). `STAT_ERROR = 8` here is correct.
- **It does read-modify-write on the control register.**
  `*controlreg |= 0x01` reads `$DF1C`, which returns the *status* register,
  and writes it back with the bit ORed in. For example, if DATA_AV (bit 7)
  is set, this writes the DMA bit (bit 7 of the control register). The plain
  stores here (`control_reg = CMD_PUSH_CMD`) are correct.

## v1.0 vs v1.1 notes

- **Queue sizes:** v1.1 says the command queue is 896 bytes, not 256 as in
  `uci_docs/network.txt`. With a `uword` count and a larger `uii_cmdbuf`,
  writes could go up to 893 bytes per command instead of 252, which would
  also simplify `send_chunks`.
- **Interface index:** `NET_CMD_GET_IPADDR` ($05) takes an interface index
  byte, and the C library's `uii_getipaddress` loops over every interface.
  This matters if it gets added.
- **Debug output:** the debug `txt.print` calls in `accept`, `sendcommand`
  and `isbusydebug` will skew timing and the read benchmark in `main.p8`.
  Put them behind a debug flag.

## Suggested order

Fix #1 first. It probably explains the odd behaviour, and #7 and #10 are
partly side effects of it.

## Resolved

All findings above were addressed over several review passes. Status:
compiles for C64 (`prog8c -check`, no errors or warnings). Not yet tested on
hardware.

| # | Finding | Resolution |
|---|---------|------------|
| 1 | Post-push wait used CMD_BUSY | `isbusy()` now checks STATE == `01` (Command Busy) |
| 2 | `connect()` returned 0 | Returns `uii_data[0]`, or `NET_ERROR` on empty reply / non-`00` status |
| 3 | `readdata()` capped at 892 | Capped at `DATA_QUEUE_SZ` |
| 4 | Retry resent wrong bytes | `i = 0` reset inside the retry loop |
| 5 | Stale `socketread` length | Returns `NET_ERROR` if fewer than 2 data bytes; ACK and target restore always run |
| 6 | `socketwrite` overflow / wrong return | Zero-length guard, 252-byte cap, returns `mkword(uii_data[1], uii_data[0])` or 0 on failure |
| 7 | Not-idle recovery | Drains + ACKs data states, aborts otherwise, max 10 tries |
| 8 | `abort()` too short | Waits up to ~20 jiffies for ABORT_P clear and idle (`isclear()`) |
| 9 | Hard halt on error | Removed; `sendcommand` returns `bool` and callers return `NET_ERROR` |
| 10 | `accept()` could hang | 5000-iteration spin timeout, no printing |
| 11 | ID ignored IRQ case | `(id_reg & $7f) == $49` |
| 12 | Unchecked sizes | Hostname > 250 returns `NET_ERROR`; `readstatus` stops at 255 |
| 13 | Data More not handled | Unchanged; fine while replies fit in 896 bytes |

### Added in later passes

- **Return codes:** `NET_ERROR` (`$fffe`), `NET_NODATA` (`$ffff`, the
  firmware's "nothing available yet") and `NET_CLOSED` (`$fffd`).
  `socketread` checks for status `01` (connection closed) before the length
  check.
- **`socketclose`:** returns `NET_ERROR` unless the status is `00`.
- **`sendcommand`:** the push retry is capped at 3. The redundant drain
  block, the dead `while isbusy()` loop and the debug prints are removed.
- **`socket.p8`:** `send_chunks` returns as soon as a write fails and never
  adds `NET_ERROR` to its count. `send_byte` and `send_string` return
  `uword`.
- **`main.p8`:** uses the returned handle to decide "connected" and only
  closes the socket it opened. Both read sites handle `NET_NODATA`,
  `NET_ERROR` and `NET_CLOSED`. The connect polling loop and the
  `print_status_reg` calls are removed.

### Open items

- **Optional:** skip the read benchmark if the first read returns
  `NET_CLOSED`, but still call `socket.close()`.
- **No push timeout:** `while isbusy() {}` after the push has no timeout.
  This was left as is on purpose, since connecting to a slow host can take a
  long time.

### Check on hardware

- What the firmware returns from a read when no data is waiting (the C
  library expects `$FFFF`).
- Whether the post-push wait ever hangs on a slow or unreachable host.
- Whether the `accept()` timeout ever triggers.
