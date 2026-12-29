#!/usr/bin/env python3
"""Turns latency-sweep records (parse.py's JSONL, any number of files) into a Markdown table.

usage: summarize.py RECORDS.jsonl... > summary.md

One row per platform, network profile and setting. Warm-up dictations are left out.
  key release -> text : median and p90 (what the user waits for), and the median per phrase length
  answer              : median client= (upload + the Worker's answer), net=, stt=, llm=
  uploads             : how the audio went up (stream / batch / stream-fallback:<why>)
"""
import sys as _sys
_sys.stdout.reconfigure(encoding='utf-8')
import collections
import json
import statistics
import sys

SETTING_ORDER = ['batch', 'stream-100', 'stream-200', 'stream-300', 'stream-500', 'stream-1000']
PHRASE_ORDER = ['short', 'medium', 'long']


def q(values, p):
    v = sorted(x for x in values if x is not None)
    if not v:
        return None
    k = (len(v) - 1) * p
    lo, hi = int(k), min(int(k) + 1, len(v) - 1)
    return round(v[lo] + (v[hi] - v[lo]) * (k - lo))


def fmt(v):
    return '–' if v is None else f'{v}'


recs = []
for path in sys.argv[1:]:
    with open(path, encoding='utf-8') as f:
        recs += [json.loads(line) for line in f if line.strip()]

groups = collections.OrderedDict()
for r in sorted(recs, key=lambda r: (r['platform'], r['profile'],
                                     SETTING_ORDER.index(r['setting']) if r['setting'] in SETTING_ORDER else 99)):
    if r.get('warmup'):
        continue
    groups.setdefault((r['platform'], r['profile'], r['setting']), []).append(r)

print('| Platform | Network | Setting | Dictations | Release → text p50 | p90 | short / medium / long p50 | Answer p50 (client) | net | stt | llm | Uploads |')
print('|---|---|---|---|---|---|---|---|---|---|---|---|')
for (platform, profile, setting), rs in groups.items():
    ok = [r for r in rs if r.get('release_to_text_ms') is not None]
    by_phrase = ' / '.join(fmt(q([r['release_to_text_ms'] for r in ok if r['phrase'] == p], 0.5)) for p in PHRASE_ORDER)
    uploads = collections.Counter(r.get('upload', 'no answer') for r in rs)
    missing = len(rs) - len(ok)
    print('| ' + ' | '.join([
        platform, profile, setting,
        f'{len(ok)}' + (f' ({missing} missing)' if missing else ''),
        fmt(q([r['release_to_text_ms'] for r in ok], 0.5)),
        fmt(q([r['release_to_text_ms'] for r in ok], 0.9)),
        by_phrase,
        fmt(q([r.get('client') for r in rs], 0.5)),
        fmt(q([r.get('net') for r in rs], 0.5)),
        fmt(q([r.get('stt') for r in rs], 0.5)),
        fmt(q([r.get('llm') for r in rs], 0.5)),
        ', '.join(f'{k} {v}' for k, v in uploads.most_common()),
    ]) + ' |')

print()
print('Times in ms. "Release → text": key release to the text appearing (Windows: the paste\'s V-down; Mac: the paste keystroke), from the app\'s own log. '
      '"Answer": the app\'s [stt-timing] client= (upload + wait for the Worker\'s answer); net = client − the Worker\'s own time.')
