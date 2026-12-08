#!/usr/bin/env python3
"""
c64snap - save what a C64 Ultimate shows in text mode as a PNG.

Reads the VIC setup ($dd00 bank, $d011/$d016 mode, $d018 screen, bitmap
and character set, $d021 background), the screen, bitmap and color RAM
through the Ultimate's REST API and draws it (tools/petscii.py; needs numpy
and Pillow).  Standard text mode with the ROM character sets, hires and
multicolor bitmap mode.

The REST API reads memory as the CPU sees it, so RAM under the KERNAL ROM
($e000-$ffff) reads as the ROM.  A bitmap there (stream.p8's second buffer)
cannot be read: the snapshot waits for the other buffer, and it also retries
when the VIC bank changes while it reads (a page flip mid-snapshot).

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

    for attempt in range(20):
        dd00 = readmem(args.host, 0xDD00, 1)[0]
        d011 = readmem(args.host, 0xD011, 1)[0]
        d016 = readmem(args.host, 0xD016, 1)[0]
        d018 = readmem(args.host, 0xD018, 1)[0]
        background = readmem(args.host, 0xD021, 1)[0] & 15
        bank = (3 - (dd00 & 3)) * 0x4000
        screen_addr = bank + (d018 >> 4) * 0x400
        lowercase = (d018 & 0x02) != 0
        bitmap_mode = (d011 & 0x20) != 0
        multi = (d016 & 0x10) != 0
        bitmap_addr = bank + (0x2000 if d018 & 0x08 else 0)
        if bitmap_mode and bitmap_addr >= 0xE000:
            continue                    # under the KERNAL ROM: wait for a flip
        screen = readmem(args.host, screen_addr, 1000)
        color = bytes(c & 15 for c in readmem(args.host, 0xD800, 1000))
        bitmap = readmem(args.host, bitmap_addr, 8000) if bitmap_mode else None
        if readmem(args.host, 0xDD00, 1)[0] == dd00:
            break                       # no flip while reading
    else:
        sys.exit("no consistent snapshot (the shown buffer is under ROM, or it flips too fast)")

    if bitmap_mode:
        if multi:
            conv = petscii.MultiConverter(background=background)
            img = conv.render(screen, color, bitmap)
            what = f"multicolor bitmap ${bitmap_addr:04x}"
        else:
            img = petscii.HiresConverter().render(screen, bitmap)
            what = f"hires bitmap ${bitmap_addr:04x}"
    else:
        conv = petscii.Converter(background=background, lowercase=lowercase)
        img = conv.render(screen, color)
        what = f"text ({'lower' if lowercase else 'upper'}case)"
    im = Image.fromarray(img)
    if args.scale > 1:
        im = im.resize((im.width * args.scale, im.height * args.scale), Image.NEAREST)
    im.save(args.out)
    print(f"{what}, screen ${screen_addr:04x}, background {background}: {args.out}")


if __name__ == "__main__":
    main()
