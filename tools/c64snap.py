#!/usr/bin/env python3
"""
c64snap - save what a C64 Ultimate shows in text mode as a PNG.

Reads the VIC setup ($dd00 bank, $d018 screen and character set, $d021
background), the screen and color RAM through the Ultimate's REST API and
draws it with the character ROM (tools/petscii.py; needs numpy and Pillow).
Only the ROM character sets are drawn, in standard text mode.

    python3 tools/c64snap.py out.png [--host ADDRESS]    (or C64U_HOST)
"""

import argparse
import os
import sys
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))


def readmem(host, address, length):
    url = f"http://{host}/v1/machine:readmem?address={address:04X}&length={length}"
    with urllib.request.urlopen(url, timeout=10) as r:
        data = r.read()
    if len(data) != length:
        raise IOError(f"read {address:04x}: got {len(data)} of {length} bytes")
    return data


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("out", help="PNG file to write")
    ap.add_argument("--host", default=os.environ.get("C64U_HOST"), help="Ultimate address (or C64U_HOST)")
    ap.add_argument("--scale", type=int, default=2)
    args = ap.parse_args()
    if not args.host:
        sys.exit("give --host or set C64U_HOST")

    import numpy as np
    from PIL import Image
    import petscii

    dd00 = readmem(args.host, 0xDD00, 1)[0]
    d018 = readmem(args.host, 0xD018, 1)[0]
    background = readmem(args.host, 0xD021, 1)[0] & 15
    bank = (3 - (dd00 & 3)) * 0x4000
    screen_addr = bank + (d018 >> 4) * 0x400
    lowercase = (d018 & 0x02) != 0
    screen = readmem(args.host, screen_addr, 1000)
    color = readmem(args.host, 0xD800, 1000)

    conv = petscii.Converter(background=background, lowercase=lowercase)
    img = conv.render(screen, bytes(c & 15 for c in color))
    im = Image.fromarray(img)
    if args.scale > 1:
        im = im.resize((im.width * args.scale, im.height * args.scale), Image.NEAREST)
    im.save(args.out)
    print(f"screen ${screen_addr:04x} ({'lower' if lowercase else 'upper'}case), "
          f"background {background}: {args.out}")


if __name__ == "__main__":
    main()
