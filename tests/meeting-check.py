#!/usr/bin/env python3
"""Checks a finished Blip meeting (the JSON the app saves in <userData>/meeting-notes/)
against the scripted conversation the release test played (tests/meeting-script.json).

Shared by tests/mac/meeting.sh, tests/windows/meeting.ps1 and tests/linux/meeting.sh. Prints
one line per check, STATUS<TAB>check<TAB>detail (the same format as results.tsv), and writes
the timings to the file named by --timings as key=value lines.

  meeting-check.py MEETING_JSON SCRIPT_JSON --platform mac|windows|linux --wall-ms N
                   [--mic-hears-call yes|no] [--audio FILE] [--turns TSV] [--ref TSV]
                   [--timings OUT] [--notes-expected yes|no]

--mic-hears-call says whether the runner's virtual mic also hears what plays on the default
output. Windows' one virtual cable is both (default yes there): the mic lines are copies of
the call and must be marked as echoes. On the Mac the mic is its own device (default no): each
side is checked on its own channel. Linux decides from how its PulseAudio is wired.

--turns names the play window of each turn (turn, start and end in epoch ms, the speech's
own length in ms), so a turn missing from the transcript can be told apart: silent in the
recording (the test's playback stalled or failed), or recorded but not transcribed. --ref
names the test's own recordings of the virtual devices (name, wav, start and stop epoch ms), so a
turn the device never carried can be told from one the app's capture lost.

Word-error bound: the voices are synthetic and reach the app over a clean digital path,
where Whisper large-v3-turbo misses about 2-5 % of words. Each turn must keep at least 60 %
of its words (a turn that was dropped, cut in half or hidden as an echo fails), and the
whole script at least 85 % (all channels together; on Windows the virtual cable puts both
voices on both channels, and the overlap mixes them there, so a little more is lost).
Numbers are checked as facts, not as words, because Whisper writes "42" for "forty two".
"""
import argparse, array, json, math, os, re, subprocess, sys, tempfile, wave

def words(s):
    return re.findall(r"[a-z0-9']+", (s or "").lower().replace("’", "'"))

NUMBER_WORDS = {"one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                "eleven", "twelve", "twenty", "thirty", "forty", "fifty", "hundred", "thousand",
                "twelfth", "first", "second", "third"}

def recall(expected, have):
    want = [w for w in words(expected) if w not in NUMBER_WORDS]
    if not want:
        return 100
    return round(100 * sum(w in have for w in want) / len(want))

def own_lines(entries, turns, at):
    """Each turn's words, from the transcript sentences that are its own. A sentence goes to
    the turn it matches best (ties: the turn nearest it in time), so a turn is scored on its
    own lines, not on a neighbour's line that shares its words. On runners whose tap also
    hears the You player, the next You turn ("Okay, so we move the launch to next week.")
    repeats the end of a Them turn and would hide its loss. at: turn → start (recording ms)."""
    key = lambda s: [w for w in words(s) if w not in NUMBER_WORDS and not w.isdigit()]
    tw = {n: set(key(turns[n - 1]["text"])) for n in at}
    got = {n: set() for n in at}
    if not tw:
        return got
    for e in entries:
        ms = int(e.get("startMs") or 0)
        for s in re.split(r"(?<=[.?!])\s+", (e.get("text") or "").strip()):
            sw = key(s)
            if sw:
                best = max(tw, key=lambda n: (sum(w in tw[n] for w in sw) / len(sw), -abs(at[n] - ms)))
                got[best].update(words(s))
    return got

def out(status, check, detail=""):
    detail = re.sub(r"[\t\r\n]+", " ", str(detail))[:400]
    print(f"{status}\t{check}\t{detail}")

def audio_seconds(path):
    for cmd in (["afinfo", path], ["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path]):
        try:
            text = subprocess.run(cmd, capture_output=True, text=True, timeout=60).stdout
        except Exception:
            continue
        m = re.search(r"estimated duration:\s*([0-9.]+)", text) or re.search(r"^([0-9.]+)\s*$", text.strip())
        if m:
            return float(m.group(1))
    return None

def pcm16k(path):
    """The recording as 16 kHz mono 16-bit samples (afconvert on macOS, else ffmpeg), or None."""
    fd, tmp = tempfile.mkstemp(suffix=".wav")
    os.close(fd)
    try:
        for cmd in (["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", path, tmp],
                    ["ffmpeg", "-v", "error", "-y", "-i", path, "-ac", "1", "-ar", "16000", "-f", "wav", tmp]):
            try:
                if subprocess.run(cmd, capture_output=True, timeout=120).returncode == 0 and os.path.getsize(tmp) > 44:
                    with wave.open(tmp, "rb") as w:
                        if w.getsampwidth() != 2 or w.getframerate() != 16000:
                            continue
                        samples = array.array("h", w.readframes(w.getnframes()))
                        if sys.byteorder == "big":
                            samples.byteswap()
                        return samples
            except Exception:
                continue
        return None
    finally:
        try:
            os.remove(tmp)
        except OSError:
            pass

def frame_db(samples, start_ms, end_ms, frame_ms=100):
    """dBFS of each 100 ms frame between start_ms and end_ms."""
    n = 16 * frame_ms
    out = []
    for i in range(max(0, start_ms * 16), min(len(samples), end_ms * 16) - n + 1, n):
        f = samples[i:i + n]
        rms = math.sqrt(sum(x * x for x in f) / n) if n else 0
        out.append(20 * math.log10(rms / 32768) if rms > 0 else -120.0)
    return out

class Track:
    """A recording as 100 ms frames: the app's MP3, or the test's reference recording of a
    virtual device. start is the epoch ms of its first sample."""
    def __init__(self, samples, start):
        self.start = start
        self.db = frame_db(samples, 0, len(samples) // 16) if samples else []
        ranked = sorted(self.db)
        self.floor = ranked[len(ranked) // 10] if ranked else -120.0

    def frames(self, t0, t1):
        i, j = max(0, (t0 - self.start) // 100), max(0, (t1 - self.start) // 100)
        return self.db[i:j]

    def loud(self, db):
        return db > -50 and db > self.floor + 20

    def covers(self, t0, t1):
        """Whether the recording runs over the whole window."""
        return self.start <= t0 and t1 <= self.start + len(self.db) * 100

    def peak(self, t0, t1):
        fr = self.frames(t0, t1)
        return max(fr) if fr else -120.0

    def share(self, t0, t1):
        """The share of the window's frames that have sound, in %."""
        fr = self.frames(t0, t1)
        return round(100 * sum(self.loud(x) for x in fr) / len(fr)) if fr else 0

    def heard(self, t0, t1):
        return self.loud(self.peak(t0, t1))

    def strip(self, t0, t1):
        """One character a second from t0 to t1: '.' not recorded, '-' silent, else the
        level, 0 (-60 dBFS) to 9 (-15 dBFS and up). Groups of 10 s."""
        out = []
        for sec, t in enumerate(range(t0, t1, 1000)):
            if sec and sec % 10 == 0:
                out.append(" ")
            fr = self.frames(t, t + 1000) if t >= self.start else []
            if not fr:
                out.append(".")
            else:
                pk = max(fr)
                out.append(str(max(0, min(9, int((pk + 60) / 5)))) if self.loud(pk) else "-")
        return "".join(out)

def read_refs(path):
    """The test's reference recordings: name (system, mic), wav, start and stop epoch ms.
    Left out, and said so: one with no sound at all (the recorder failed), and one shorter
    than the time it ran (it lost samples, so its later turns sit early: on beta.5's first
    macos-15 run the BlackHole 16ch recording held 190 s of 300)."""
    refs, notes = {}, []
    if not path or not os.path.exists(path):
        return refs
    for line in open(path, encoding="utf-8"):
        f = line.rstrip("\n").split("\t")
        if len(f) not in (3, 4) or not os.path.exists(f[1]):
            continue
        samples = pcm16k(f[1])
        if not samples:
            notes.append(f"{f[0]}: unreadable")
            continue
        t = Track(samples, int(f[2]))
        got = len(samples) / 16
        ran = int(f[3]) - int(f[2]) if len(f) == 4 else None
        held = f"{f[0]} {got / 1000:.1f} s" + (f" of {ran / 1000:.1f} s" if ran else "")
        if not any(t.loud(x) for x in t.db):
            notes.append(f"{held}, no sound at all: not used")
        elif ran and got < ran - max(1000, ran * 0.02):
            notes.append(f"{held}: it lost samples, so not used")
        else:
            refs[f[0]] = t
            notes.append(held)
    if notes:
        out("INFO", "Meeting: the test's recordings of BlackHole", "; ".join(notes))
    return refs

def env10(samples, rate):
    """RMS of each 10 ms frame."""
    n = rate // 100
    return [math.sqrt(sum(x * x for x in samples[i:i + n]) / n) for i in range(0, len(samples) - n + 1, n)]

def corr(x, y):
    n = len(x)
    if n < 2 or len(y) != n:
        return 0.0
    mx, my = sum(x) / n, sum(y) / n
    sxy = sum((p - mx) * (q - my) for p, q in zip(x, y))
    sxx, syy = sum((p - mx) ** 2 for p in x), sum((q - my) ** 2 for q in y)
    return sxy / math.sqrt(sxx * syy) if sxx > 0 and syy > 0 else 0.0

def playback_report(a, m):
    """Tracks playback only: line the test's recording of each BlackHole device up against the
    track the player sent to it, a second of speech at a time. The lag should stay put. If it
    grows, the player was held up (another app playing to the device would have had a gap);
    if it shrinks, the recorder lost samples (another app recording from it would have too).
    Frames of exact digital silence in the recording where the track has speech are dropouts.
    This is how the app's tap rebuilds would show up as disturbing other apps' audio."""
    if not a.tracks or not os.path.exists(a.tracks) or not a.ref or not os.path.exists(a.ref):
        return
    refs = {}
    for line in open(a.ref, encoding="utf-8"):
        f = line.rstrip("\n").split("\t")
        if len(f) >= 3 and os.path.exists(f[1]):
            refs[f[0]] = (f[1], int(f[2]))
    started = int(m.get("startedAt") or 0)
    clock = lambda ms: f"{max(0, ms) // 60000}:{max(0, ms) // 1000 % 60:02d}.{max(0, ms) // 100 % 10}"
    for line in open(a.tracks, encoding="utf-8"):
        f = line.rstrip("\n").split("\t")
        if len(f) != 3 or not os.path.exists(f[1]):
            continue
        who, path, t0 = f[0], f[1], int(f[2])
        name = "system" if who == "them" else "mic"
        if name not in refs:
            continue
        with wave.open(path, "rb") as w:
            rate = w.getframerate()
            tr = array.array("h", w.readframes(w.getnframes()))
        if sys.byteorder == "big":
            tr.byteswap()
        rs = pcm16k(refs[name][0])
        if not rs:
            continue
        te, re_ = env10(tr, rate), env10(rs, 16000)
        off = (t0 - refs[name][1]) // 10   # where track frame 0 should sit in the recording
        thr = max(te) / 30 if te else 0     # speech: within ~30 dB of the track's loudest frame
        lags, prev = [], None
        for c in range(0, len(te) - 100, 100):
            if sum(1 for x in te[c:c + 100] if x > thr) < 30:
                continue
            w0, w1 = max(0, c - 50), min(len(te), c + 150)
            win, best = te[w0:w1], (-1.0, 0)
            span = range(-300, 301) if prev is None else range(prev - 150, prev + 151)
            for lag in span:
                s = w0 + off + lag
                if s < 0 or s + len(win) > len(re_):
                    continue
                r = corr(win, re_[s:s + len(win)])
                if r > best[0]:
                    best = (r, lag)
            if best[0] < 0.6:
                continue
            prev = best[1]
            drop = [k for k in range(c, c + 100) if te[k] > thr and 0 <= k + off + prev < len(re_) and re_[k + off + prev] == 0]
            lags.append((t0 + c * 10 - started, prev * 10, best[0], drop))
        if not lags:
            out("INFO", f"Meeting: playback as BlackHole carried it ({who})", "couldn't line the recording up with the track")
            continue
        # A second that straddles a jump matches neither side well and gets a lag of its own;
        # the lag changes are counted between seconds that agree with a neighbour.
        steady = [x for i, x in enumerate(lags)
                  if any(0 <= j < len(lags) and abs(lags[j][1] - x[1]) < 30 for j in (i - 1, i + 1))] or lags
        parts, base, last = [f"lag {steady[0][1]:+d} ms at {clock(steady[0][0])}"], steady[0][1], steady[0]
        for cur in steady[1:]:
            d = cur[1] - last[1]
            if abs(d) >= 30:
                parts.append(f"{d:+d} ms between {clock(last[0])} and {clock(cur[0])} ("
                             + ("player held up" if d > 0 else "recorder lost samples") + ")")
            last = cur
        drops = [(t, len(d)) for t, _, _, d in lags if d]
        detail = "; ".join(parts) + (f"; net {steady[-1][1] - base:+d} ms over {len(lags)} s of speech" if len(parts) > 1 else f"; steady over {len(lags)} s of speech")
        detail += "; dropouts in speech: " + (", ".join(f"{n * 10} ms near {clock(t)}" for t, n in drops) if drops else "none")
        detail += f"; worst match r={min(x[2] for x in lags):.2f}"
        out("INFO", f"Meeting: playback as BlackHole carried it ({who})", detail)

def device_report(a, m):
    """What devwatch saw while the test played: each audio device's sample rate and running
    state at the start, then every change, as time in the app's recording (like the turns)."""
    if not a.devices or not os.path.exists(a.devices):
        return
    started = int(m.get("startedAt") or 0)
    at_start, changes = [], []
    for line in open(a.devices, encoding="utf-8"):
        f = line.rstrip("\n").split("\t")
        if len(f) != 4 or not f[0].isdigit():
            continue
        if f[2] == "start":
            at_start.append(f"{f[1]} {f[3]}")
        else:
            t = int(f[0]) - started
            sign, t = ("-" if t < 0 else ""), abs(t)
            changes.append(f"{sign}{t // 60000}:{t // 1000 % 60:02d}.{t // 100 % 10} {f[1]}: {f[2]} → {f[3]}")
    if not at_start and not changes:
        return
    out("INFO", "Meeting: audio devices while the test played (devwatch)",
        ("at start: " + "; ".join(at_start) if at_start else "no start state")
        + ("; changes (time in the recording): " + "; ".join(changes[:40]) + (f"; … {len(changes) - 40} more" if len(changes) > 40 else "")
           if changes else "; no change while the test played"))

def tap_lines(a, m):
    """The call-audio helper's lines as (second, text): the app may print every one as
    "[AudioTapManager] <line>" with no cap (on its stdout, or in its log file), while the
    meeting keeps only its last 40 (stats.audio.systemCapture.diag). From each file, only the
    lines after the helper's last start ("0s …") count, so an earlier meeting can't mix in."""
    got = []
    for path in getattr(a, "tap_log", None) or []:
        if not os.path.exists(path):
            continue
        mine = []
        for line in open(path, encoding="utf-8", errors="replace"):
            r = re.search(r"\[AudioTapManager\] (\d+)s\b(.*)", line)
            if r:
                if r.group(1) == "0" and mine and mine[-1][0] > 0:
                    mine = []
                mine.append((int(r.group(1)), (r.group(1) + "s" + r.group(2)).strip()))
        got += mine
    sc = ((m.get("stats") or {}).get("audio") or {}).get("systemCapture") or {}
    diag = sc.get("diag") if isinstance(sc.get("diag"), list) else []
    for d in diag:
        r = re.match(r"(\d+)s\b", d) if isinstance(d, str) else None
        if r:
            got.append((int(r.group(1)), d.strip()))
    return sorted(set(got))

def probe_report(a, m):
    """per-turn-probe: player opens before the meeting (no tap) and with the meeting on (the
    tap reads zeros), each a second of silence with a 6 s limit. Per phase: hangs, and the
    p50, p95 and max open-to-exit time. For the opens during the meeting, the call-audio
    helper's rebuilds inside each one: its "rebuilt: #k" notes (it writes one for the first
    12 rebuilds only) and, past those, its rebuilds=N counter just before and just after the
    open. Helper seconds count from when call audio started (startedAt + startPadMs.system)
    and are whole seconds, so a window is widened by one second at its start."""
    if not a.probe or not os.path.exists(a.probe):
        return
    rows = []
    for line in open(a.probe, encoding="utf-8"):
        f = line.rstrip("\n").split("\t")
        if len(f) == 5 and all(x.lstrip("-").isdigit() for x in f[1:]):
            rows.append((f[0], int(f[1]), int(f[2]), int(f[3]), int(f[4])))
    if not rows:
        return
    started = int(m.get("startedAt") or 0)
    pad = (((m.get("stats") or {}).get("audio") or {}).get("startPadMs") or {}).get("system") or 0
    lines = [(started + pad + sec * 1000, text) for sec, text in tap_lines(a, m)]
    notes = [(t, r.group(1)) for t, text in lines for r in [re.match(r"\d+s rebuilt: (#\d+)", text)] if r]
    counts = [(t, int(r.group(1))) for t, text in lines for r in [re.search(r"\brebuilds=(\d+)", text)] if r]
    def ts(t):
        t -= started
        sign, t = ("-" if t < 0 else ""), abs(t)
        return f"{sign}{t // 60000}:{t // 1000 % 60:02d}.{t // 100 % 10}"
    def is_hung(r):
        return r[4] != 0 or r[3] - r[2] > 4000
    for phase in dict.fromkeys(r[0] for r in rows):
        mine = [r for r in rows if r[0] == phase]
        ms = sorted(t1 - t0 for _, _, t0, t1, _ in mine)
        hung = [r for r in mine if is_hung(r)]
        pick = lambda q: ms[max(0, -(-len(ms) * q // 100) - 1)]
        detail = (f"{len(hung)} of {len(mine)} hung; open-to-exit p50 {pick(50)} ms, p95 {pick(95)} ms, max {ms[-1]} ms"
                  + (f"; hung: " + ", ".join(f"#{k} (exit {rc}, {t1 - t0} ms)" for _, k, t0, t1, rc in hung) if hung else ""))
        lined = []
        if phase == "during" and started:
            first, last = mine[0][2], mine[-1][3]
            since = min((t for t, _ in lines), default=None)
            if since is None or since > last or max(t for t, _ in lines) < last - 1000:
                detail += "; the helper's lines don't cover the probe, so its rebuilds can't be lined up"
            elif not any(first - 1000 <= t <= last for t, _ in notes) and len({n for t, n in counts if first - 1000 <= t <= last + 1000}) <= 1:
                detail += "; the helper's lines cover the probe and show no rebuild in it"
            else:
                if since > first:
                    detail += f"; the helper's lines start at {ts(since)}, so only the opens after that are lined up"
                for r in mine:
                    _, k, t0, t1, rc = r
                    if t0 < since:
                        continue
                    inside = [n for t, n in notes if t0 - 1000 <= t <= t1]
                    before = [n for t, n in counts if t <= t0]
                    after = [n for t, n in counts if t >= t1 - 999]   # floored seconds
                    said = f"#{k} {ts(t0)} {(t1 - t0) / 1000:.1f}s{' HUNG' if is_hung(r) else ''}"
                    if inside:
                        said += f" rebuilt {inside[0]}" + (f"-{inside[-1]}" if len(inside) > 1 else "")
                    if before and after:
                        said += f" rebuilds={before[-1]}→{after[0]}"
                    elif not inside:
                        said += " no rebuild seen"
                    lined.append((k, said))
        out("INFO", f"Meeting: player hang probe, {phase} (per phase)", detail)
        for i in range(0, len(lined), 6):   # each open: start in the recording, time, rebuilds over it
            part = lined[i:i + 6]
            out("INFO", f"Meeting: player hang probe, during, opens {part[0][0]}-{part[-1][0]} against rebuilds", "; ".join(x for _, x in part))

def turn_report(a, m, script, all_words):
    """Per turn: when the test played it, whether the virtual device carried it (the test's
    own recording of BlackHole, when it has one), how much of it is in the app's recording,
    and how much was transcribed. Returns the turns the app never got: the device carried
    nothing there, or (without a reference) the player hung on every try and the recording
    is silent there. A turn the device carried that the recording lacks is the app's, so it
    stays in. Empty when that can't be told."""
    tries = {}
    for line in open(a.turns, encoding="utf-8"):
        f = line.split()
        if len(f) in (4, 5, 6):   # turn, start, end, speech ms[, try[, exit code]]
            n, t0, t1, speech_ms = (int(x) for x in f[:4])
            rc = int(f[5]) if len(f) == 6 else 0
            tries.setdefault(n, []).append((t0, t1, speech_ms, rc != 0 or t1 - t0 > speech_ms + 3000))
    started = int(m.get("startedAt") or 0)
    if not tries or not started:
        out("WARN", "Meeting: each turn's playback and level", f"no play windows ({len(tries)}) or no startedAt in the meeting")
        return set()
    samples = pcm16k(a.audio) if a.audio and os.path.exists(a.audio) else None
    rec = Track(samples, started) if samples else None
    refs = read_refs(a.ref)
    turns = script["turns"]
    entries = [e for e in m.get("entries") or [] if (e.get("text") or "").strip()]
    own = own_lines(entries, turns, {n: tries[n][-1][0] - started for n in tries if 1 <= n <= len(turns)})
    elsewhere = []

    def window(k, ts, speech_ms):
        # A replayed try ends where the next one starts, so it's measured short of that;
        # the try that played gets half a second more for the capture's own delay.
        e0, e1 = ts[k][0], ts[k][1]
        return (e0, e1 - 300) if k < len(ts) - 1 else (e0, e0 + max(e1 - e0, speech_ms) + 500)

    cells, missing, stalls, replays, silent, distrusted, why = [], [], [], [], set(), [], {}
    for n in sorted(tries):
        if n < 1 or n > len(turns):
            continue
        ts = tries[n]
        t0, t1, speech_ms, hung = ts[-1]   # the try that played (or the last one)
        at, took = t0 - started, t1 - t0
        w = window(len(ts) - 1, ts, speech_ms)
        dev = refs.get("system" if turns[n - 1]["who"] == "them" else "mic")
        if dev and not dev.covers(*window(0, ts, speech_ms)[:1] + w[1:]):
            dev = None   # the device recording doesn't reach this turn: no reference for it
        r = recall(turns[n - 1]["text"], own[n])
        r_any = recall(turns[n - 1]["text"], all_words)
        if r_any > r:
            lost = [w for w in words(turns[n - 1]["text"]) if w not in NUMBER_WORDS and w not in own[n]]
            elsewhere.append(f"turn {n}: {r}% in its own lines, {r_any}% anywhere (not in its lines: {' '.join(dict.fromkeys(lost))})")
        cell = f"t{n} {at // 60000}:{at // 1000 % 60:02d} {took / 1000:.1f}/{speech_ms / 1000:.1f}s"
        if rec:
            cell += f" {rec.peak(*w):.0f}dB"
        if dev or rec:
            cell += f" dev {dev.share(*w) if dev else '?'}%/rec {rec.share(*w) if rec else '?'}%"
        cells.append(cell + f" {r}%" + (f" (try {len(ts)})" if len(ts) > 1 else ""))
        for k in range(len(ts) - 1):
            e0, e1 = ts[k][0], ts[k][1]
            first = f"try {k + 1} at {(e0 - started) / 1000:.1f} s hung for {(e1 - e0) / 1000:.1f} s"
            if rec:
                first += (" and was heard anyway, so the turn may show twice" if rec.heard(*window(k, ts, speech_ms))
                          else " with nothing played")
            replays.append(f"turn {n}: {first}")
        if took > speech_ms + 3000:
            stalls.append(f"turn {n}: the player took {took / 1000:.1f} s for {speech_ms / 1000:.1f} s of speech")
        heard = rec is None or any(rec.heard(*window(k, ts, speech_ms)) for k in range(len(ts)))
        carried = dev.share(*w) if dev else None
        dev_heard = dev is None or any(dev.heard(*window(k, ts, speech_ms)) for k in range(len(ts)))
        if dev and not dev_heard and rec and rec.share(*w) >= 50 and r >= 85:
            # The device recording has nothing where the app recorded the turn and it was
            # transcribed: that recording is what lost samples (its later turns sit early, as
            # on beta.6's macos-15 run), so it doesn't decide this turn.
            distrusted.append(f"turn {n} (the app's recording has {rec.share(*w)}% sound there, {r}% transcribed)")
            dev = None
        # With a reference the device decides (the app's recording can hold a neighbouring
        # turn's overlap there); without one, the player must have hung and the recording be silent.
        if (not dev_heard) if dev else (not heard and hung):
            silent.add(n)
            why[n] = "BlackHole carried nothing" if dev else "the player hung on every try and the recording is silent"
        if r < 85:
            got = rec.share(*w) if rec else 0
            if not rec:
                where = "the recording couldn't be read"
            elif dev and not dev_heard:
                where = "BlackHole carried nothing there (the test's own recording of the device), so the test's voice never reached the app"
            elif dev and got < carried / 2:
                where = (f"BlackHole carried it ({carried}% of the window has sound) but the app's recording has {got}%, "
                         "so the app's capture lost it")
            elif heard:
                where = (f"the app's recording has it ({got}% of the window has sound{f', BlackHole {carried}%' if dev else ''}), "
                         "so it was captured but not transcribed")
            elif hung:
                where = "the recording is silent there and the player hung, so the test's voice didn't reach the app"
            else:
                where = "the player finished on time, but the recording is silent there, so the app's capture missed it"
            missing.append(f"turn {n} at {at / 1000:.1f} s is {r}% transcribed; {where}")
    out("INFO", "Meeting: each turn (start in the recording, player time/speech length, peak level, "
        "share with sound on BlackHole/in the app's recording, recall)", " | ".join(cells))
    if replays:
        out("INFO", "Meeting: turns the test played again", "; ".join(replays) + " (the player hung opening the virtual device)")
    if stalls:
        out("WARN", "Meeting: the test played each turn on time", "; ".join(stalls) + " (the virtual device stalled; later turns start late)")
    if distrusted:
        out("WARN", "Meeting: the test's recordings of BlackHole agree with the app's",
            "the test's device recording has no sound at " + "; ".join(distrusted)
            + ": that recording lost samples, so it isn't used for those turns, and its shares are suspect")
    if elsewhere:
        out("WARN", "Meeting: each turn's words are in its own lines",
            "; ".join(elsewhere) + ". The rest appear only in a neighbouring turn's lines, so that part of the turn "
            "was lost; the whole-script check still counts them")
    for line in missing:
        out("INFO", "Meeting: where a turn went", line)
    if rec:
        end = started + len(rec.db) * 100
        out("INFO", "Meeting: the app's recording, a character a second from the start", rec.strip(started, end))
        for name, t in sorted(refs.items()):
            out("INFO", f"Meeting: BlackHole ({name}) as the test recorded it, same scale", t.strip(started, end))
        if silent:
            out("FAIL", "Meeting: the test's voice reached the app",
                "; ".join(f"turn {n}: {why[n]} there" for n in sorted(silent))
                + ", so the runner's virtual audio device didn't play them. A test problem, not the app's; re-run. "
                "The transcript check leaves those turns out")
        else:
            out("PASS", "Meeting: the test's voice reached the app", f"all {len(cells)} turns played"
                + (f", {sum(len(v) > 1 for v in tries.values())} of them after a replay" if replays else "")
                + ("" if refs else "; no reference recording of the devices"))
    return silent

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("meeting")
    ap.add_argument("script")
    ap.add_argument("--platform", required=True, help="mac, windows or linux")
    ap.add_argument("--mic-hears-call", choices=("yes", "no"), default=None,
                    help="the runner's mic also hears the default output (default: yes on windows, no elsewhere)")
    ap.add_argument("--wall-ms", type=int, default=0, help="time between the start and stop keys")
    ap.add_argument("--audio", default="")
    ap.add_argument("--turns", default="", help="play windows: turn, start ms, end ms, speech ms (epoch ms, tab-separated)")
    ap.add_argument("--ref", default="", help="the test's recordings of the virtual devices: name, wav, start and stop epoch ms (tab-separated)")
    ap.add_argument("--tracks", default="", help="tracks playback: who, wav, start epoch ms (tab-separated)")
    ap.add_argument("--devices", default="", help="devwatch lines: epoch ms, device, was, now (tab-separated)")
    ap.add_argument("--probe", default="", help="per-turn-probe opens: phase, try, start ms, end ms, exit code (epoch ms, tab-separated)")
    ap.add_argument("--tap-log", action="append", default=[], help="the app's stdout or log file, with the call-audio helper's lines as [AudioTapManager] <line> (repeatable)")
    ap.add_argument("--timings", default="")
    ap.add_argument("--notes-expected", default="yes")
    a = ap.parse_args()
    # One channel carries both voices (Windows' cable), or each side has its own (Mac, Linux's
    # separate sinks): which mic and echo checks apply.
    shared = (a.mic_hears_call or ("yes" if a.platform == "windows" else "no")) == "yes"
    # The Linux port's session.js (0.5.12) predates some of the Mac's diagnostics (stats.stt,
    # audioDroppedMs, stats.audio): there a missing one is "not recorded", not a failure.
    # Mac and Windows builds record them, so a missing one still fails there.
    def unrecorded(check, what):
        if a.platform != "linux":
            return False
        out("INFO", P + check, f"not recorded by this build (no {what} in the meeting)")
        return True
    m = json.load(open(a.meeting, encoding="utf-8"))
    script = json.load(open(a.script, encoding="utf-8"))
    P = "Meeting: "

    status = m.get("status")
    out("PASS" if status == "done" else "FAIL", P + "status is done", f"status {status}; stopReason {m.get('stopReason')}")
    cap = m.get("capture") or {}
    out("PASS" if cap.get("system") == "on" and cap.get("mic") == "on" else "FAIL", P + "captures the call audio and the mic",
        f"system {cap.get('system')}, mic {cap.get('mic')}")

    entries = [e for e in m.get("entries") or [] if (e.get("text") or "").strip()]
    shown = [e for e in entries if not e.get("echo")]
    by = lambda src, pool: [e for e in pool if e.get("source") == src]
    text_of = lambda pool: " ".join(e.get("text", "") for e in pool)
    sys_text, mic_text = text_of(by("system", shown)), text_of(by("mic", shown))
    echo_text = text_of([e for e in entries if e.get("echo")])
    all_words = set(words(text_of(entries)))
    shown_words = set(words(text_of(shown)))
    info = f"{len(by('system', shown))} Them lines, {len(by('mic', shown))} You lines, {len(entries) - len(shown)} marked as echoes"
    out("INFO", P + "transcript lines", info)

    # Both channels.
    them = [t for t in script["turns"] if t["who"] == "them"]
    you = [t for t in script["turns"] if t["who"] == "you"]
    them_recall = recall(" ".join(t["text"] for t in them), set(words(sys_text)))
    you_on_mic = recall(" ".join(t["text"] for t in you), set(words(mic_text)))
    you_on_sys = recall(" ".join(t["text"] for t in you), set(words(sys_text)))
    out("PASS" if them_recall >= 70 else "FAIL", P + "the other side (call audio) is transcribed", f"{them_recall}% of Them's words on the call-audio channel")
    if shared:
        # VB-CABLE: the default output IS the default mic, so the mic channel hears both
        # voices exactly as the call channel does. Those mic lines must be marked as echoes
        # (one copy shown), not shown twice.
        dup = [e for e in by("mic", shown) if recall(e.get("text", ""), set(words(sys_text))) >= 80 and len(words(e.get("text"))) >= 4]
        if not dup and len(entries) > len(shown):
            out("PASS", P + "mic copies of the call audio are marked as echoes", f"{len(entries) - len(shown)} echo lines hidden, none shown twice")
        elif not dup:
            out("WARN", P + "mic copies of the call audio are marked as echoes", "no mic lines at all, so there was nothing to mark (did the mic channel hear the cable?)")
        else:
            out("FAIL", P + "mic copies of the call audio are marked as echoes", f"{len(dup)} mic line(s) repeat the call audio and are shown: \"{dup[0].get('text','')[:100]}\"")
    else:
        if you_on_mic >= 70:
            out("PASS", P + "your side (mic) is transcribed", f"{you_on_mic}% of You's words on the mic channel")
        elif you_on_sys >= 70:
            out("WARN", P + "your side (mic) is transcribed", f"{you_on_mic}% on the mic channel, but {you_on_sys}% on the call channel: this runner's system-audio tap also hears the test's playback into the virtual mic, so the mic copy is an echo of it. Not the app's fault; a real mic isn't played through the speakers")
        else:
            out("FAIL", P + "your side (mic) is transcribed", f"{you_on_mic}% of You's words on the mic channel ({you_on_sys}% on the call channel)")

    # Every turn, and the whole script. A turn the recording is silent for never reached the
    # app (the turn check above fails for it); the transcript is judged on the turns it heard.
    silent = turn_report(a, m, script, all_words) if a.turns and os.path.exists(a.turns) else set()
    playback_report(a, m)
    device_report(a, m)
    probe_report(a, m)
    heard = [(i, t) for i, t in enumerate(script["turns"], 1) if i not in silent] or list(enumerate(script["turns"], 1))
    worst = None
    for i, t in heard:
        r = recall(t["text"], all_words)
        if worst is None or r < worst[0]:
            worst = (r, i, t["text"])
    total = recall(" ".join(t["text"] for _, t in heard), all_words)
    ok = total >= 85 and worst[0] >= 60
    left_out = f"; left out turn(s) {', '.join(map(str, sorted(silent)))}, which never reached the app" if silent else ""
    out("PASS" if ok else "FAIL", P + "scripted words are in the transcript",
        f"{total}% of the script (need 85%); weakest turn {worst[1]}: {worst[0]}% (need 60%) \"{worst[2][:70]}\"{left_out}")

    # Planted facts.
    flat = " ".join(e.get("text", "") for e in shown).lower()
    for f in script["facts"]:
        hit = re.search(f["pattern"], flat, re.I)
        out("PASS" if hit else "FAIL", P + f"planted fact in the transcript: {f['name']}", hit.group(0) if hit else f"/{f['pattern']}/ not in the shown lines")

    # The reply that reuses the other side's words.
    rep = script["reuse_reply"]
    rep_you = recall(rep, set(words(mic_text)))
    rep_any = recall(rep, shown_words)
    if not shared:
        if rep_you >= 70:
            out("PASS", P + "a reply that repeats the other side's words is shown", f"{rep_you}% of \"{rep}\" in your lines (not hidden as an echo)")
        elif rep_any >= 70:
            out("WARN", P + "a reply that repeats the other side's words is shown", f"shown only on the call channel ({rep_any}%); see the mic check above")
        else:
            hidden = recall(rep, set(words(echo_text)))
            out("FAIL", P + "a reply that repeats the other side's words is shown", f"{rep_any}% shown; {hidden}% of it is in lines marked as echoes")
    else:
        out("PASS" if rep_any >= 70 else "FAIL", P + "a reply that repeats the other side's words is shown", f"{rep_any}% of \"{rep}\" in the shown lines (one channel on this runner)")

    # Stats.
    st = m.get("stats") or {}
    au = st.get("audio") or {}
    warns = [w.get("code") for w in m.get("warnings") or []]
    out("PASS" if st.get("sttFailed", 0) == 0 else "FAIL", P + "no failed transcription parts", f"sttFailed {st.get('sttFailed')}, {st.get('sttFailedMs')} ms")
    gave_up = [w for w in warns if w in ("transcription-failed", "stt-failing", "transcription-incomplete", "stt-start-failed")]
    out("PASS" if not gave_up else "FAIL", P + "no give-up or incomplete warning", f"warnings: {', '.join(warns) or 'none'}")
    # From 0.5.12-beta.5 the Mac call-audio helper queues what the app hasn't read yet and,
    # past 60 s of it, drops the excess and says so at stop ('output_dropped').
    lost = [w for w in warns if w and "output_dropped" in w]
    if cap.get("system") != "on" and not lost:
        # A PASS here would read as if the helper ran; the capture check above already fails.
        out("INFO", P + "the call-audio helper kept every sample", f"not checked: call audio never started (system {cap.get('system')}; warnings: {', '.join(warns) or 'none'})")
    elif lost or "mainLag" in st:
        out("FAIL" if lost else "PASS", P + "the call-audio helper kept every sample", f"warnings: {', '.join(warns) or 'none'}")
    dropped = st.get("audioDroppedMs")
    if not (dropped is None and unrecorded("no audio dropped from the recording", "stats.audioDroppedMs")):
        out("PASS" if dropped == 0 else "FAIL", P + "no audio dropped from the recording", f"audioDroppedMs {dropped}")
    pads = au.get("pads") or {}
    npads = sum(v or 0 for v in pads.values())
    if not ("pads" not in au and unrecorded("no silence padded in after the start", "stats.audio.pads")):
        # The app pads only when a channel delivered nothing for about 4 s. One pad on every
        # channel at once, in a meeting where the app's own main process was also held up
        # for over a second, is the runner stalling (macOS 15 Intel, rc.7, twice), not one
        # channel's capture: WARN. Anything else stays a FAIL. The lag is in the detail
        # either way, since only FAIL and WARN lines can be read without the job log.
        lag = st.get("mainLag") or {}
        stalled = (lag.get("over1s") or 0) >= 1 or (lag.get("maxMs") or 0) >= 1000
        whole_machine = len(pads) >= 2 and all((v or 0) == 1 for v in pads.values()) and stalled
        out("PASS" if npads == 0 else ("WARN" if whole_machine else "FAIL"), P + "no silence padded in after the start",
            f"pads {json.dumps(pads)}, paddedMs {json.dumps(au.get('paddedMs'))}, start pad {json.dumps(au.get('startPadMs'))}, bursts absorbed {json.dumps(au.get('burstsAbsorbed'))}, main process blocked {json.dumps(lag)}"
            + ("; every channel stopped once while the app's main process was blocked too, so the runner stalled" if npads and whole_machine else ""))
        if npads:
            # Which way the Mac call-audio helper went quiet: a restart (restartReasons), a slow
            # tap rebuild on macOS 26 ("rebuilt: #k after X ms of zeros, took Y ms"), or neither.
            sc = au.get("systemCapture") or {}
            diag = [d for d in (sc.get("diag") or []) if isinstance(d, str)]
            notes = [d for d in diag if re.search(r"rebuil|restart|invalidat|not_alive|not become ready", d)]
            quiet = sum(1 for d in diag if "silent peak=0 cb=0" in d)
            summary = next((r.group(0) for d in reversed(diag) for r in [re.search(r"rebuilds=\S+ \([^)]*\)", d)] if r), "")
            out("WARN", P + "what the call-audio helper said about the pad",
                f"restarts {sc.get('restarts')}, reasons {json.dumps(sc.get('restartReasons'))}, restart failures {sc.get('restartFailures')}; "
                f"{summary or 'no rebuilds summary'}; seconds with no callbacks {quiet}; "
                + (" | ".join(n[:110] for n in notes[-8:]) if notes else f"no rebuild or restart notes in the last {len(diag)} diag lines"))
    mix = au.get("mix") or {}
    if not (not mix and unrecorded("no clipped samples in the recording", "stats.audio.mix")):
        out("PASS" if mix and mix.get("clipped", 0) == 0 else ("FAIL" if mix else "WARN"), P + "no clipped samples in the recording",
            f"clipped {mix.get('clipped')}, limited {mix.get('limited')}, inputClipped {json.dumps(mix.get('inputClipped'))}" if mix else "no stats.audio.mix in the meeting")
    stt = st.get("stt") or {}
    have = all(k in stt for k in ("passes", "avgPassMs", "drainMs"))
    if not ("stt" not in st and unrecorded("transcriber timings recorded (stats.stt)", "stats.stt")):
        out("PASS" if have and stt.get("passes", 0) > 0 else "FAIL", P + "transcriber timings recorded (stats.stt)", json.dumps(stt)[:600])
    out("INFO", P + "audio rate", json.dumps(au.get("rate"))[:200])
    if "systemRetries" in au or "systemStartedLateMs" in au:   # after beta.9: call audio retried after a failed start
        late = au.get("systemStartedLateMs")
        out("INFO", P + "call audio retried after a failed start",
            f"retries {au.get('systemRetries')}; " + (f"started {late / 1000:.1f} s into the meeting" if isinstance(late, (int, float)) and late > 0
                                                       else "it never started" if cap.get("system") != "on" else "started on time"))
    if "systemCapture" in au:   # the Mac call-audio helper's own counters
        sc = dict(au.get("systemCapture") or {})
        diag = sc.pop("diag", None)   # from 0.5.12-beta.7; the job log prints it in full
        out("INFO", P + "system capture (the helper's counters)", json.dumps(sc)[:400]
            + (f"; diag: {len(diag)} lines, in the job log's \"Call-audio helper diag\" group" if isinstance(diag, list) else ""))
        if isinstance(diag, list):   # from 0.5.12-beta.8: a second tap on the default output device
            note = next((d for d in diag if isinstance(d, str) and "device_tap" in d), None)
            def num(d, key):
                m = re.search(rf"\b{key}=(\d+)", d)
                return int(m.group(1)) if m else None
            rescued = [d.split()[0] for d in diag if isinstance(d, str)
                       and num(d, "global") == 0 and (num(d, "device") or 0) > 0 and (num(d, "deviceCb") or 0) > 0]
            if note or rescued:
                out("INFO", P + "call-audio device tap", (note or "no device_tap line")
                    + (f"; it carried sound the global tap had as silent at {', '.join(rescued)}" if rescued
                       else "; no moment where it carried sound the global tap missed"))
            # From 0.5.12-beta.9: the helper rebuilds the tap while it reads exact zeros and
            # another process plays. Did sound follow each rebuild within 6 s?
            def sec(d):
                m = re.match(r"(\d+)s\b", d)
                return int(m.group(1)) if m else None
            lines = [d for d in diag if isinstance(d, str) and sec(d) is not None]
            rebuilt = [d for d in lines if " rebuilt" in d]
            most = max((num(d, "rebuilds") or 0 for d in lines), default=0)
            if rebuilt or most:
                said = []
                for d in rebuilt:
                    t = sec(d)
                    after = next((sec(x) for x in lines if x.split()[1:2] == ["sound"] and t <= sec(x) <= t + 6), None)
                    said.append(f"{d} → " + (f"sound at {after}s" if after is not None else "no sound within 6 s"))
                out("INFO", P + "call-audio tap rebuilds", f"rebuilds={most}; " + ("; ".join(said) if said else "no rebuilt notes"))
    out("INFO", P + "parts sent to the transcriber", f"segments {json.dumps(st.get('segments'))}, skipped as no speech {st.get('noSpeech')}, mic parts gated as echo {st.get('micGated')}"
        + (f", came back empty {json.dumps(st.get('emptyParts'))}" if 'emptyParts' in st else ""))
    if "mainLag" in st:   # from 0.5.12-beta.5: the longest the app's main process went unanswered
        lag = st.get("mainLag") or {}
        out("INFO", P + "main process blocked", f"longest {lag.get('maxMs')} ms, {lag.get('over1s')} time(s) over 1 s"
            + (f"; tail re-runs {stt.get('tailReruns')}" if "tailReruns" in stt else ""))

    # Recording.
    audio = m.get("audio") or {}
    rec = a.audio if a.audio and os.path.exists(a.audio) else ""
    dur_ms = m.get("durationMs") or 0
    if not rec:
        out("FAIL", P + "recording saved", f"meeting.audio {json.dumps(audio)}; no file found")
    else:
        secs = audio_seconds(rec)
        ref = (a.wall_ms or dur_ms) / 1000
        if secs is None:
            out("WARN", P + "recording saved", f"{os.path.basename(rec)}, {os.path.getsize(rec)} bytes; couldn't read its length")
        else:
            ok = abs(secs - ref) <= 3
            out("PASS" if ok else "FAIL", P + "recording saved, as long as the meeting",
                f"{os.path.basename(rec)}: {secs:.1f} s, meeting {ref:.1f} s (start to stop key), within 3 s: {ok}; {os.path.getsize(rec)} bytes")

    # Notes.
    notes = m.get("notesMarkdown") or ""
    if notes.strip():
        miss = [f["name"] for f in script["facts"] if not re.search(f["pattern"], notes, re.I)]
        out("PASS" if not miss else "FAIL", P + "AI notes written, with the planted facts", f"{len(notes)} chars; missing: {', '.join(miss) or 'none'}; model {m.get('notesModel')}")
    else:
        why = m.get("notesError") or m.get("notesLastError") or "no notesError"
        out("FAIL" if a.notes_expected == "yes" else "WARN", P + "AI notes written, with the planted facts", f"no notes: {why}")

    # Timings for the job summary.
    ended, tr, ns, nms, nat = (m.get(k) for k in ("endedAt", "transcribedAt", "notesStartedAt", "notesMs", "notesAt"))
    ne = nat or (ns + nms if ns and nms is not None else None)
    t = {
        "meeting_s": round(dur_ms / 1000, 1),
        "to_transcribed_s": round((tr - ended) / 1000, 1) if tr and ended else "",
        "to_notes_s": round(((ne or 0) - ended) / 1000, 1) if ne and ended else "",
        "notes_call_s": round((ne - ns) / 1000, 1) if ne and ns else "",
        "passes": stt.get("passes", ""), "avg_pass_ms": stt.get("avgPassMs", ""),
        "packed_parts": stt.get("packedParts", ""), "max_backlog": stt.get("maxBacklog", ""),
        "drain_ms": stt.get("drainMs", ""), "profile": stt.get("profile", ""), "respawns": stt.get("respawns", ""),
    }
    out("INFO", P + "timings", ", ".join(f"{k} {v}" for k, v in t.items()))
    if a.timings:
        with open(a.timings, "w") as fh:
            for k, v in t.items():
                fh.write(f"{k}={v}\n")

if __name__ == "__main__":
    main()
