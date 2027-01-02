#!/bin/bash
here="$(cd "$(dirname "$0")" && pwd)"; source "$here/lib.sh"
python3 - "$OUT/freeze.tsv" "$(app_log)" <<'PY'
import os, re, sys
rows = [l.rstrip("\n").split("\t") for l in open(sys.argv[1])] if os.path.exists(sys.argv[1]) else []
ms = sorted(int(r[1]) for r in rows)
esc = lambda s: re.sub(r"[\w.+-]+@[\w-]+\.\w+", "<email>", s).replace("%", "%25").replace("\n", "%0A")
if ms:
    out = ["asked %d times: middle %d ms, 9 in 10 under %d ms, slowest %d ms; over 4 s: %d" % (len(ms), ms[len(ms)//2], ms[int(len(ms)*.9)], ms[-1], sum(m > 4000 for m in ms))]
    out += ["%s %s ms load %s" % (r[0], r[1], r[2]) for r in rows if int(r[1]) > 4000][:40]
    print("::notice title=How fast Blip answers::" + esc("\n".join(out)))
for i, r in enumerate([r for r in rows if len(r) > 3 and r[3]][:12]):
    print("::notice title=Frozen %d::" % (i + 1) + esc("%s, %s ms: %s" % (r[0], r[1], r[3])))
log = sys.argv[2]
if os.path.exists(log):
    hit = [l.strip()[:230] for l in open(log, errors="replace") if "was blocked" in l or "speed check" in l]
    print("::notice title=The app on its own freezes (%d)::" % len(hit) + esc("\n".join(hit[:40])))
PY
exit 0
