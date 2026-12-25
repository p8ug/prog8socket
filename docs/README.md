# socket: documentation

A BSD socket style network library for [Prog8](https://github.com/irmen/prog8)
on 8-bit Commodore machines.

| Document | What is in it |
|----------|---------------|
| [Getting started](getting-started.md) | Adding the library to a program, compiler flags, a first program |
| [API reference](api.md) | Every subroutine, constant and error code |
| [MEGA65](mega65.md) | MEGA65 networking: the memory mega-ip takes, pitfalls, testing on the machine and in Xemu |
| [Drivers](drivers.md) | Choosing a driver; the Ultimate (UCI), Calypso, ZiModem, WiC64, Meatloaf, MEGA65 (mega-ip), RP6502, W6100 and WizFi360 (F256K2) and MicroKernel (F256K) drivers: limits, firmware behavior, feature switches |
| [Serial design](serial-design.md) | The serial driver design (ZiModem, later SwiftLink), and ZiModem as seen on the X16 card |
| [NETZI.BIN](netzi.md) | The Calypso `net.bin` API on the ZiModem card: one driver (and any Calypso program) for both X16 cards |
| [Demos and tools](demos.md) | The example programs in `demo/`, the host side test servers and the test runs |
| [Calypso firmware](calypso.md) | What the X16's Calypso board does wrong, how the driver copes, suggested firmware fixes |
| [Overlays](overlays.md) | p8p8 overlays in the REU (C64): what works, what does not, what they cost; the library in an overlay |
| [REU requirements](reu-requirements.md) | What the library would need from a shared REU library (for the p8p8 design) |

Supported hardware:

| Machine | Network hardware | Driver | State |
|---------|------------------|--------|-------|
| C64, C128 (C64 mode) | Commodore 64 Ultimate, Ultimate 64, Ultimate-II+ (UCI) | `socket_uci` | Tested on a C64 Ultimate |
| Commander X16 | Calypso board (`net.bin`) | `socket_calypso` | Tested on an X16 with the upstream, bug-fix and full firmwares; UDP and half-close need the full one, long uploads a patched one |
| Commander X16 | Serial / WiFi card with ZiModem | `socket_zimodem` | Tested on an X16 (ZiModem v4.0.2), TCP only; [chosen at compile time](drivers.md#choosing-a-driver) |
| C64 | WiC64 (user port) | `socket_wic64` | Tested in VICE 3.10 (with two fixes to its WiC64 code), TCP only, one connection; [chosen at compile time](drivers.md#choosing-a-driver) |
| C64 | Meatloaf (IEC bus, FujiNet's "N:" device 16) | `socket_meatloaf` | Tested on a C64 Ultimate at 1 MHz (Lolin D32 Pro and Freenove S3 boards, stock and JiffyDOS KERNALs), TCP only, four connections; needs a firmware with the upstream fixes of December 2026 ([details](drivers.md#meatloaf-c64-iec-bus)); [chosen at compile time](drivers.md#choosing-a-driver) |
| MEGA65 | Its Ethernet, with mega-ip (`ETHML.BIN`) | `socket_megaip` | Tested on a MEGA65 and in Xemu, TCP only, three connections |
| RP6502 | Wi-Fi of a Pi Pico 2 W as the RIA | `socket_rp6502` | Tested on the machine (p8c only), TCP only, four connections |
| Foenix/Wildbits F256K2 | Its W6100, wired Ethernet | `socket_w6100` | Tested on the machine (p8c only), TCP and UDP, DHCP, listen, four connections, about 250 KB/s ([details](drivers.md#w6100-foenixwildbits-f256k2)) |
| Foenix/Wildbits F256K2 | Its WizFi360 Wi-Fi module | `socket_wizfi` | Tested on the machine (p8c only), TCP and UDP, four connections, 11 KB/s; [chosen at compile time](drivers.md#choosing-a-driver); the program must call the library often while data comes ([details](drivers.md#wizfi360-foenixwildbits-f256k2)) |
| Foenix F256K, F256 Jr. | The MicroKernel's network (SLIP) | `socket_f256` | Not run on a machine yet (p8c only); [chosen at compile time](drivers.md#choosing-a-driver) |
