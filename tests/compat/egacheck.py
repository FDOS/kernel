#!/usr/bin/env python3
"""Check a screendump of tests/compat/ega.c in a 16 colour mode: red above,
green in the middle, light magenta below, the yellow stripe, the white
line, the text.

The emulated VGA card shows the mode at its size (lines twice in the 200
line modes, 320 pixels twice); the monitor's VGA on a UEFI boot enlarges it
by a whole factor in the middle of the framebuffer.

Usage: egacheck.py shot.ppm mode(hex)"""
import sys

SIZE = {0x0d: (320, 200), 0x0e: (640, 200), 0x10: (640, 350), 0x12: (640, 480)}


def main():
    d = open(sys.argv[1], "rb").read()
    mode = int(sys.argv[2], 16)
    w, h = SIZE[mode]
    parts = d.split(b"\n", 3)
    iw, ih = map(int, parts[1].split())
    px = parts[3]
    if ih <= 480:                       # the card's picture
        xs, ys, x0, y0 = iw // w, ih // h, 0, 0
    else:                               # in the middle of a framebuffer
        ya = 2 if mode == 0x0e else 1
        xs = min(iw // w, ih // (h * ya))
        ys = xs * ya
        x0, y0 = (iw - w * xs) // 2, (ih - h * ys) // 2
    if xs < 1 or ys < 1:
        print("     %dx%d: not a picture of mode %02Xh" % (iw, ih, mode))
        return 1

    def at(x, y):
        o = ((y0 + y * ys + ys // 2) * iw + x0 + x * xs + xs // 2) * 3
        return tuple(px[o:o + 3])

    def near(c, want):
        return all(abs(a - b) <= 14 for a, b in zip(c, want))

    third = h // 3
    red, green, magenta, yellow, white, grey = (170, 0, 0), (0, 170, 0), (255, 85, 255), (255, 255, 85), \
        (255, 255, 255), (170, 170, 170)
    checks = [
        ("red above", at(w * 3 // 4, third // 2), red),
        ("green in the middle", at(w * 3 // 4, h // 2 + 6), green),
        ("light magenta below", at(w * 3 // 4, h - third // 2), magenta),
        ("the stripe's yellow half", at(10 * 8 + 6, third // 2), yellow),
        ("the stripe's other half", at(10 * 8 + 1, third // 2), red),
        ("the stripe below", at(15 * 8 + 5, h - third // 2), yellow),
        ("the white line", at(w // 2 + 50, h // 2), white),
        ("beside the line", at(w // 2 + 150, h // 2), green),
    ]
    bad = [(n, c) for n, c, want in checks if not near(c, want)]
    ch = 8 if h == 200 else 14 if h == 350 else 16
    text = sum(1 for y in range(ch, 2 * ch) for x in range(8, 24) if near(at(x, y), grey))
    dark = sum(1 for y in range(ch, 2 * ch) for x in range(8, 24) if near(at(x, y), (0, 0, 0)))
    if not (16 * ch // 16 <= text <= 16 * ch * 6 // 10 and dark >= 16 * ch * 35 // 100):
        bad.append(("the text (%d grey, %d black pixels)" % (text, dark), None))
    print("     mode %02Xh, %dx%d: %s" % (mode, iw, ih, "as expected" if not bad else
                                          "; ".join("%s is %s" % (n, c) if c else n for n, c in bad)))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
