#!/usr/bin/env python3
"""Matches each key release of the latency sweep to the app's own timing lines.

usage: parse.py RELEASES_TSV MAIN_LOG PLATFORM OUT_JSONL

RELEASES_TSV, written by the sweep scripts, one line per dictation:
    profile<TAB>setting<TAB>phrase<TAB>warmup(0/1)<TAB>release_epoch_ms
MAIN_LOG is the app's electron-log file. Its lines start with a local timestamp,
"[2026-12-19 22:19:03.748] [info]", on the same clock as the release times.

For each release, the first "[stt-timing] client=" line and the first "[paste-timing]" line
logged after it (and before the next release) belong to that dictation:
  - [stt-timing] gives client (upload + wait for the answer), net (client minus the Worker's
    own time), stt, llm, worker, up (KB), upload=stream|batch, sent/atRelease (KB).
  - [paste-timing] marks the paste. On Windows its text= field says when the V went down
    (the text appears) and total= when the line was logged, so the text appeared at
    log time - total + text. On the Mac the line is logged right after the keystroke.
release_to_text_ms = that moment minus the release. Only timings are written out, never text.
"""
import datetime
import json
import re
import sys

releases_tsv, log_path, platform, out_path = sys.argv[1:5]

TS = re.compile(r'^\[(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3})\]')


def ts_ms(line):
    m = TS.match(line)
    if not m:
        return None
    dt = datetime.datetime.strptime(m.group(1), '%Y-%m-%d %H:%M:%S.%f')
    return int(dt.timestamp() * 1000)  # local time, like the release stamps


def field(line, name, unit='ms'):
    m = re.search(r'\b' + re.escape(name) + r'=(-?\d+)' + (unit or ''), line)
    return int(m.group(1)) if m else None


stt_lines, paste_lines, stream_lines = [], [], []
with open(log_path, encoding='utf-8', errors='replace') as f:
    for line in f:
        t = ts_ms(line)
        if t is None:
            continue
        if '[stt-timing] client=' in line:
            stt_lines.append((t, line))
        elif '[paste-timing]' in line:
            paste_lines.append((t, line))
        elif '[stream-upload]' in line and 'streaming the recording' in line:
            stream_lines.append((t, line))

rows = []
with open(releases_tsv, encoding='utf-8') as f:
    for raw in f:
        parts = raw.rstrip('\n').split('\t')
        if len(parts) < 5:
            continue
        profile, setting, phrase, warm, rel = parts[:5]
        rows.append(dict(profile=profile, setting=setting, phrase=phrase, warmup=warm == '1', release_ms=int(rel)))
rows.sort(key=lambda r: r['release_ms'])


def first_between(lines, lo, hi):
    for t, line in lines:
        if lo < t < hi:
            return t, line
    return None, None


out = []
for i, r in enumerate(rows):
    lo = r['release_ms']
    hi = rows[i + 1]['release_ms'] if i + 1 < len(rows) else lo + 60000
    hi = min(hi, lo + 60000)
    rec = dict(platform=platform, **r)
    t, line = first_between(stt_lines, lo, hi)
    if line:
        rec.update(
            client=field(line, 'client'), net=field(line, 'net'), stt=field(line, 'stt', None),
            llm=field(line, 'llm', None), worker=field(line, 'worker', None),
            up_kb=field(line, 'up', 'KB'), sent_kb=field(line, 'sent', 'KB'),
            at_release_kb=field(line, 'atRelease', 'KB'),
            upload=(re.search(r'\bupload=(\S+)', line).group(1) if re.search(r'\bupload=(\S+)', line) else 'batch'),
            answer_ms=t - lo)
    t, line = first_between(paste_lines, lo, hi)
    if line:
        total, text = field(line, 'total'), field(line, 'text')
        visible = t - total + text if (total is not None and text is not None) else t
        rec.update(release_to_text_ms=visible - lo, paste_total_ms=total)
    out.append(rec)

with open(out_path, 'w', encoding='utf-8') as f:
    for rec in out:
        f.write(json.dumps(rec) + '\n')

matched = sum(1 for r in out if 'release_to_text_ms' in r)
print(f'{len(out)} releases, {matched} with a paste, {sum(1 for r in out if "client" in r)} with an answer')
