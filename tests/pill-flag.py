#!/usr/bin/env python3
"""Shared helper of the language flag check (0.5.14+) on Mac and Windows.

  pill-flag.py config FILE on|off    two Quick switch languages (English, Dutch) in the app's
                                     settings file, or none; the dictation language is English
  pill-flag.py compare START LATER GONE   three screenshots (PNG) of one dictation: about 1 s in,
                                     about 4 s in, and once its text is typed and the pill is gone.
                                     Prints what is in color left of the pill (bottom middle of the
                                     screen), the same in the first two and gone in the third. The pill
                                     itself is black, white and grey, so only the flag in its circle
                                     is. Exit code 0: a flag, there for the whole dictation; 1: none; 2: no
                                     pill on the screenshots.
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


def compare(start, later, gone):
    shots = [read_png(p) for p in (start, later, gone)]
    w, h = shots[0][:2]
    if any(s[:2] != (w, h) for s in shots):
        raise SystemExit("the screenshots differ in size")

    def pixel(shot, x, y):
        _, _, step, wide, rows = shot
        return [rows[y][x * step + i * wide] for i in range(3)]

    def differ(p, q):
        return max(abs(m - n) for m, n in zip(p, q))

    # Not the taskbar's rows: its icons come and go too (one did, on Windows 2025, with and without a flag).
    rows = range(h * 3 // 4, h - max(48, h // 16))
    left, right = w // 2 - w // 10, w // 2 + w // 25
    colored, dark = [[], []], [0, 0]
    for y in rows:
        for x in range(left, right):
            q = pixel(shots[2], x, y)
            for n in (0, 1):
                p = pixel(shots[n], x, y)
                if max(p) < 48 and differ(p, q) >= 10:
                    dark[n] += 1            # the pill (or its circle) over what is there without it
                if x < w // 2 and max(p) - min(p) >= 60 and differ(p, q) >= 40:
                    colored[n].append((x, y))
    # The pill is up at once, but a screenshot 1 s after the key can still be ahead of it on a slow runner.
    up = [d >= 400 for d in dark]
    first, second = (set(c) for c in colored)
    note = (f"pill {'up' if up[0] else 'NOT up'} 1 s in and {'up' if up[1] else 'NOT up'} 3 s later; "
            f"colored pixels beside it {len(first)} and {len(second)}, {len(first & second)} in the same place ({w}x{h})")
    if second:
        xs, ys = [p[0] for p in second], [p[1] for p in second]
        bw, bh = max(xs) - min(xs) + 1, max(ys) - min(ys) + 1
        note += f", {bw}x{bh} at {min(xs)},{min(ys)}"
    print(note)
    if not up[1]:
        sys.exit(2)   # nothing to say about the flag
    # The circle with the pill's edge is about 50x32 points; a few pixels of its edges over a bright
    # wallpaper can count as well, a flag is far more.
    if len(second) < 60 or bw > max(64, w // 24) or bh > max(48, h // 24):
        return False
    # On a slow runner the first screenshot can catch the pill still opening, so smaller and a few points
    # off (macOS 15): then the flag is there too, but not on the same pixels.
    return not up[0] or len(first) >= 0.5 * len(second)


if __name__ == "__main__":
    if sys.argv[1] == "config":
        config(*sys.argv[2:])
    elif sys.argv[1] == "compare":
        sys.exit(0 if compare(*sys.argv[2:]) else 1)
    else:
        sys.exit(__doc__)
