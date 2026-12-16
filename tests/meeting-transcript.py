"""Prints a saved meeting's transcript, one line per entry, for the job log.

The meeting is the test's own scripted conversation (synthetic voices), so its text is
safe to show in a public log. Shows which channel each line came from and which lines
the app hid as echoes, so a missed or merged turn can be read without the artifact.
Usage: python3 tests/meeting-transcript.py MEETING_JSON
"""
import json
import sys

m = json.load(open(sys.argv[1], encoding="utf-8"))
for e in m.get("entries") or []:
    text = (e.get("text") or "").strip()
    if not text:
        continue
    ms = int(e.get("startMs") or 0)
    who = "You " if e.get("source") == "mic" else "Them"
    print(f"[{ms // 60000:02d}:{ms // 1000 % 60:02d}] {who}{' (echo)' if e.get('echo') else '       '} {text}")
