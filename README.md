# socket: a network library for Prog8

A BSD socket style network library for [Prog8](https://github.com/irmen/prog8)
programs on 8-bit Commodore machines: TCP and UDP clients, name lookup,
waiting and line reading helpers, with one API for every network device.

| Machine | Network hardware | State |
|---------|------------------|-------|
| C64, C128 | Commodore 64 Ultimate, Ultimate 64, Ultimate-II+ | Tested on a C64 Ultimate |
| Commander X16 | Calypso board | Tested on an X16; the patched firmware is recommended (see [Calypso firmware](docs/calypso.md)) |

```prog8
%import socket_platform
...
if not socket.init() {
    txt.print("no network\n")
    return
}
defer socket.close_all()
ubyte fd = socket.create(socket.SOCK_STREAM)
if socket.connect(fd, "example.com", 80) {
    void socket.send_string(fd, iso:"HEAD / HTTP/1.0\x0d\x0a\x0d\x0a")
    ...
}
```

**Documentation is in [docs/](docs/README.md):** [getting started](docs/getting-started.md),
[API reference](docs/api.md), [drivers](docs/drivers.md) and
[demos and tools](docs/demos.md).

## Layout

| Directory | What is in it |
|-----------|---------------|
| `src/` | The library (a [p8lib](docs/getting-started.md#p8lib) package named `socket`); `src/c64`, `src/c128`, `src/cx16` per target |
| `demo/` | Example and test programs that use it; `demo/<target>` per target |
| `tools/` | Host side test and stream servers, C64 Ultimate helpers |
| `docs/` | Documentation |

`p8lib check` checks `src/` against the p8lib naming rules: every file
and block of the library is named `socket` or `socket_...`.

## AI assisted development

This repository started from a Prog8 template that gives AI coding agents
the upstream Prog8 reference material, downloaded by `setup.py`.  The
`AGENTS.md` file references upstream documents and adds information for
writing Prog8 and inline 6502 assembly.  The upstream compiler repository,
under the GPLv3 license, is here: https://github.com/irmen/prog8

`setup.py` does a sparse, shallow download of only the agent skills, docs,
grammar, standard library and example code, matching the version of the
installed `prog8c` compiler.

## Prerequisites

- **Java 17 or newer** to run the Prog8 compiler.  Check with `java -version`.
  [Adoptium](https://adoptium.net/temurin/releases) has OpenJDK builds for
  all platforms.
- **The Prog8 compiler**, run as `prog8c`.  Download `prog8c-<version>-all.jar`
  from the [Prog8 releases](https://github.com/irmen/prog8/releases), or see
  the [installation docs](https://prog8.readthedocs.io/en/latest/compiling.html)
  for other options.  Use v12.2 or newer.
- **The 64tass assembler**, which the compiler runs to assemble its output.
  Binaries are on [SourceForge](https://sourceforge.net/projects/tass64/files/binaries/),
  and most Linux distributions and Homebrew have a `64tass` package.
- **git**, **make** and **Python 3**.
- **p8c** (the p8p8 compiler) builds the programs; `prog8c` checks them.
- **p8lib** to check the library against the package rules.
- *Optional:* a C64 Ultimate (or Ultimate 64 / Ultimate-II+) to run the
  tests, and the [VICE emulator](https://vice-emu.sourceforge.io/) for
  `make emu`.

The `Makefile` and `setup.py` both expect `prog8c` in your `PATH`.  If you
downloaded the jar, a small wrapper script does the job.  On Linux or macOS
save this as `prog8c` somewhere in your `PATH` and `chmod +x` it:
```
#!/bin/sh
exec java -jar /path/to/prog8c-12.3.4-all.jar "$@"
```
On Windows save this as `prog8c.cmd` in a folder on your `PATH`:
```
@java -jar C:\path\to\prog8c-12.3.4-all.jar %*
```

## Quick start

1. Download the Prog8 reference material for your installed compiler
   (agents need it; the build does not):
   ```
   python3 setup.py
   ```
   (On Windows use `py setup.py` or `python setup.py`.)
2. Build the demos for the C64 and the X16 and check them with both
   compilers:
   ```
   make
   make check
   ```
3. Run the test suite on a C64 Ultimate (see [demos and tools](docs/demos.md)):
   ```
   C64U_HOST=192.168.1.64 make run-nettest
   ```

`setup.py` puts the reference material in `.prog8-reference`, which is in
`.gitignore` so it is never committed.  Run it again whenever you install
a different version of the compiler.

The builds use `p8c` (the p8p8 compiler); `make check` also runs `prog8c`
as a second opinion.  The useful `make` targets are:

| Target | What it does |
|--------|--------------|
| `make` | Build every demo for the C64 and the X16, and a disk image |
| `make check` | Check every demo with both compilers |
| `make run-nettest` | Run the test suite on a C64 Ultimate |
| `make run-soak` | Run the connection soak test on a C64 Ultimate |
| `make run-stream` | Stream video to a C64 Ultimate |
| `make clean` | Remove everything in `build/` |

## How the AI context works

`AGENTS.md` is the single source of instructions for AI agents.  The other
agent files only point at it, so most tools pick it up without extra setup:

| File                              | Tool                       |
|-----------------------------------|----------------------------|
| `CLAUDE.md`                       | Claude Code                |
| `GEMINI.md`                       | Gemini CLI                 |
| `.github/copilot-instructions.md` | GitHub Copilot             |
| `.cursor/rules/prog8.mdc`         | Cursor                     |
| `.aiassistant/rules/AGENT_RULES.md` | JetBrains AI Assistant   |

`AGENTS.md` sends agents to the upstream skills, docs, grammar, standard
library and examples in `.prog8-reference`.  The files in `.context/` add
only what the upstream material doesn't already cover.  `setup.py` also
links the upstream skills into `.claude/skills/` so Claude Code loads them
automatically.

If the reference material is missing, `AGENTS.md` tells the agent to stop
and ask you to run `setup.py`.

## Customizing

- **A different compiler:** to match a beta or a locally built compiler
  (such as `prog8c-beta`), change `PROG8C` at the top of `setup.py`
  and `PCC` in the `Makefile`.  Snapshot builds are matched by commit, so
  for a compiler built from a fork or another branch also change
  `TARGET_REPO` and `TARGET_BRANCH`.
- **Library code** goes in `src/`, with every file and block named
  `socket` or `socket_...`; code for one target only goes in `src/c64/`,
  `src/cx16/` and so on.  **Programs** go in `demo/`.  See `AGENTS.md`
  for the conventions.

## License

The socket library, its demos, tools and documentation are released under
the [MIT license](LICENSE).

The Prog8 material that `setup.py` downloads into `.prog8-reference` comes
from the [Prog8 repository](https://github.com/irmen/prog8) and is under
the GPLv3 license.  It is not part of this repository and is never
committed to it.
