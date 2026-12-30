# Built files

Two files the drivers load from the machine's SD card at `init()`, built,
so that a program that uses the library can hand them out without 64tass
or mega-ip.  `make check` builds them again and fails when these differ
(`check-bins`); `make bins` copies new builds here.

| File | Bytes | MD5 | Built from |
|---|---|---|---|
| `ETHML.BIN` | 22474 | `cbb4a68fdec87da4c682960cfdf1d534` | mega-ip at `9a22d06` (branch `prog8`), `make build/ETHML.BIN MEGAIP_DIR=<mega-ip>` |
| `NETZI.BIN` | 6197 | `6d8482976248a2b2decc2821adb4d9b2` | `netzi/` of this repository (last changed in `4e11914`), `make build/NETZI.BIN` |

## ETHML.BIN

The MEGA65's TCP/IP stack, for `socket_megaip` ([docs/mega65.md](../docs/mega65.md)).
It is [mega-ip](https://github.com/mega65-c65/mega-ip), **by Scott Hutter**,
built for bank 1, without what only BASIC uses, with three TCP sockets.
mega-ip is public domain (`src/eth.asm`: "Released under the PUBLIC
DOMAIN - Hack as ye will").  The build needs the `prog8` branch of the fork
[gillham/mega-ip](https://github.com/gillham/mega-ip), commit `9a22d06`,
which lets 64tass's `-D` choose the banks, `ML_ONLY` and the sockets;
`make check` builds it again only where `MEGAIP_DIR` has mega-ip; a
difference names mega-ip's commit and this one (the Makefile's
`ETHML_COMMIT`).

Put it on the MEGA65's SD card next to the `*.M65` files, in capitals.

## NETZI.BIN

The Calypso's `net.bin` API for the X16's serial / WiFi card with
ZiModem ([docs/netzi.md](../docs/netzi.md)), built from `netzi/` with
`p8c` and 64tass.  Put it in the SD card's root as `NETZI.BIN`.
