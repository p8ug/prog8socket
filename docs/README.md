# socket: documentation

A BSD socket style network library for [Prog8](https://github.com/irmen/prog8)
on 8-bit Commodore machines.

| Document | What is in it |
|----------|---------------|
| [Getting started](getting-started.md) | Adding the library to a program, compiler flags, a first program |
| [API reference](api.md) | Every subroutine, constant and error code |
| [Drivers](drivers.md) | The Ultimate (UCI) and Calypso drivers: limits, firmware behavior, feature switches |
| [Demos and tools](demos.md) | The example programs in `demo/`, the host side test servers and the test runs |

Supported hardware:

| Machine | Network hardware | Driver | State |
|---------|------------------|--------|-------|
| C64, C128 (C64 mode) | Commodore 64 Ultimate, Ultimate 64, Ultimate-II+ (UCI) | `socket_uci` | Tested on a C64 Ultimate |
| Commander X16 | Calypso board (`net.bin`) | `socket_calypso` | Builds; not tested on hardware |
