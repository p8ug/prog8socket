#!/usr/bin/env python3
"""
c64screen - print the text screen of a C64 Ultimate as plain text.

Reads screen memory ($0400-$07E7) with 'c64u machine read-mem' and turns
the screen codes into ASCII (lowercase character set: codes 1-26 are
lowercase letters, 65-90 uppercase).  Reverse video is ignored.

    python3 tools/c64screen.py            # whole screen, trailing blanks trimmed
    python3 tools/c64screen.py --base 0400
"""

import argparse
import subprocess
import sys


def screencode_to_ascii(code: int) -> str:
    code &= 0x7F                      # drop reverse video
    if code == 0:
        return "@"
    if 1 <= code <= 26:
        return chr(ord("a") + code - 1)
    if 32 <= code <= 63:
        return chr(code)              # space, digits, punctuation
    if 65 <= code <= 90:
        return chr(ord("A") + code - 65)
    return {27: "[", 28: "\\", 29: "]", 30: "^", 31: "<", 64: "-"}.get(code, ".")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--base", default="0400", help="screen memory address (hex)")
    ap.add_argument("--device", help="c64u device name from its config")
    args = ap.parse_args()

    cmd = ["c64u"]
    if args.device:
        cmd += ["--device", args.device]
    cmd += ["machine", "read-mem", args.base, "--length", "1000", "--raw"]
    data = subprocess.run(cmd, check=True, capture_output=True).stdout
    if len(data) != 1000:
        sys.exit(f"expected 1000 bytes, got {len(data)}")
    lines = []
    for row in range(25):
        lines.append("".join(screencode_to_ascii(b) for b in data[row * 40:(row + 1) * 40]).rstrip())
    while lines and not lines[-1]:
        lines.pop()
    print("\n".join(lines))


if __name__ == "__main__":
    main()
