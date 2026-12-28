#!/usr/bin/env python3
"""Shared helper of the language flag check (0.5.14+) on Mac and Windows.

  pill-flag.py config FILE on|off    two Quick switch languages (English, Dutch) in the app's
                                     settings file, or none; the dictation language is English
  pill-flag.py compare DURING AFTER  two screenshots (PNG) of one dictation, about 1 s and 4 s in.
                                     Prints what is in color where the pill is (bottom middle of the
                                     screen) in the first and gone in the second. The pill itself is
                                     black, white and grey, so only a flag is. Exit code 0: a flag.
"""
import json
import struct
import sys
import zlib


def config(path, mode):
    cfg = json.load(open(path, encoding="utf-8"))
    cfg["dictationLanguage"] = "en"
    cfg["favoriteLanguages"] = ["en", "nl"] if mode == "on" else []
    json.dump(cfg, open(path, "w", encoding="utf-8"))


def read_png(path):
    """(width, height, bytes per pixel step, rows): 8 or 16 bits, RGB or RGBA, as screenshots are."""
    data = open(path, "rb").read()
    pos, idat = 8, b""
    while pos < len(data):
        size, kind = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + size]
        if kind == b"IHDR":
            width, height, depth, color = struct.unpack(">IIBB", body[:10])
        elif kind == b"IDAT":
            idat += body
        pos += 12 + size
    if color not in (2, 6):
        raise SystemExit(f"unexpected PNG color type {color}")
    step = (3 if color == 2 else 4) * depth // 8
    raw, stride, rows, prev = zlib.decompress(idat), width * step, [], bytearray(width * step)
    for y in range(height):
        start = y * (stride + 1)
        f, row = raw[start], bytearray(raw[start + 1:start + 1 + stride])
        if f == 1:
            for i in range(step, stride):
                row[i] = (row[i] + row[i - step]) & 255
        elif f == 2:
            row = bytearray((a + b) & 255 for a, b in zip(row, prev))
        elif f == 3:
            for i in range(stride):
                row[i] = (row[i] + (((row[i - step] if i >= step else 0) + prev[i]) >> 1)) & 255
        elif f == 4:
            for i in range(stride):
                a, b, c = (row[i - step] if i >= step else 0), prev[i], (prev[i - step] if i >= step else 0)
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                row[i] = (row[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        rows.append(row)
        prev = row
    return width, height, step, depth // 8, rows


def compare(during, after):
    w, h, step, wide, a = read_png(during)
    w2, h2, step2, wide2, b = read_png(after)
    if (w, h) != (w2, h2):
        raise SystemExit("the screenshots differ in size")
    hits = []
    for y in range(h * 3 // 4, h):
        for x in range(w // 2 - w // 16, w // 2 + w // 16):
            p = [a[y][x * step + i * wide] for i in range(3)]
            if max(p) - min(p) < 60:
                continue
            q = [b[y][x * step2 + i * wide2] for i in range(3)]
            # What it became is the pill (the flag closes inside it), not wallpaper the wider pill's
            # edge had covered.
            if max(q) - min(q) < 30 and max(abs(m - n) for m, n in zip(p, q)) >= 40:
                hits.append((x, y))
    if not hits:
        print(f"no color came and went where the pill is ({w}x{h})")
        return False
    xs, ys = [p[0] for p in hits], [p[1] for p in hits]
    bw, bh = max(xs) - min(xs) + 1, max(ys) - min(ys) + 1
    print(f"{len(hits)} colored pixels in {bw}x{bh} at {min(xs)},{min(ys)} of {w}x{h}, gone 3 s later")
    return len(hits) >= 40 and bw <= w // 24 and bh <= h // 24


if __name__ == "__main__":
    if sys.argv[1] == "config":
        config(*sys.argv[2:])
    elif sys.argv[1] == "compare":
        sys.exit(0 if compare(*sys.argv[2:]) else 1)
    else:
        sys.exit(__doc__)
