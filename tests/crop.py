import importlib.util, os, struct, sys, zlib
spec = importlib.util.spec_from_file_location("pf", os.path.join(os.path.dirname(os.path.abspath(__file__)), "pill-flag.py"))
pf = importlib.util.module_from_spec(spec); spec.loader.exec_module(pf)
w, h, step, wide, rows = pf.read_png(sys.argv[1])
x0, x1, y0, y1 = w // 2 - 100, w // 2 + 100, h * 3 // 4 + 20, h - 40
raw = b"".join(b"\0" + bytes(rows[y][x * step + i * wide] for x in range(x0, x1) for i in range(3)) for y in range(y0, y1))
c = lambda k, d: struct.pack(">I", len(d)) + k + d + struct.pack(">I", zlib.crc32(k + d))
open(sys.argv[2], "wb").write(b"\x89PNG\r\n\x1a\n" + c(b"IHDR", struct.pack(">IIBBBBB", x1 - x0, y1 - y0, 8, 2, 0, 0, 0)) + c(b"IDAT", zlib.compress(raw, 9)) + c(b"IEND", b""))
