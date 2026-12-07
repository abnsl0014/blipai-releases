#!/usr/bin/env python3
"""Checks a finished Blip meeting (the JSON the app saves in <userData>/meeting-notes/)
against the scripted conversation the release test played (tests/meeting-script.json).

Shared by tests/mac/meeting.sh and tests/windows/meeting.ps1. Prints one line per check,
STATUS<TAB>check<TAB>detail (the same format as results.tsv), and writes the timings to
the file named by --timings as key=value lines.

  meeting-check.py MEETING_JSON SCRIPT_JSON --platform mac|windows --wall-ms N
                   [--audio FILE] [--timings OUT] [--notes-expected yes|no]

Word-error bound: the voices are synthetic and reach the app over a clean digital path,
where Whisper large-v3-turbo misses about 2-5 % of words. Each turn must keep at least 60 %
of its words (a turn that was dropped, cut in half or hidden as an echo fails), and the
whole script at least 85 % (all channels together; on Windows the virtual cable puts both
voices on both channels, and the overlap mixes them there, so a little more is lost).
Numbers are checked as facts, not as words, because Whisper writes "42" for "forty two".
"""
import argparse, json, os, re, subprocess, sys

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

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("meeting")
    ap.add_argument("script")
    ap.add_argument("--platform", required=True)
    ap.add_argument("--wall-ms", type=int, default=0, help="time between the start and stop keys")
    ap.add_argument("--audio", default="")
    ap.add_argument("--timings", default="")
    ap.add_argument("--notes-expected", default="yes")
    a = ap.parse_args()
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
    if a.platform == "windows":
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

    # Every turn, and the whole script.
    worst = None
    for i, t in enumerate(script["turns"], 1):
        r = recall(t["text"], all_words)
        if worst is None or r < worst[0]:
            worst = (r, i, t["text"])
    total = recall(" ".join(t["text"] for t in script["turns"]), all_words)
    ok = total >= 85 and worst[0] >= 60
    out("PASS" if ok else "FAIL", P + "scripted words are in the transcript",
        f"{total}% of the script (need 85%); weakest turn {worst[1]}: {worst[0]}% (need 60%) \"{worst[2][:70]}\"")

    # Planted facts.
    flat = " ".join(e.get("text", "") for e in shown).lower()
    for f in script["facts"]:
        hit = re.search(f["pattern"], flat, re.I)
        out("PASS" if hit else "FAIL", P + f"planted fact in the transcript: {f['name']}", hit.group(0) if hit else f"/{f['pattern']}/ not in the shown lines")

    # The reply that reuses the other side's words.
    rep = script["reuse_reply"]
    rep_you = recall(rep, set(words(mic_text)))
    rep_any = recall(rep, shown_words)
    if a.platform == "mac":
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
    dropped = st.get("audioDroppedMs")
    out("PASS" if dropped == 0 else "FAIL", P + "no audio dropped from the recording", f"audioDroppedMs {dropped}")
    pads = au.get("pads") or {}
    npads = sum(v or 0 for v in pads.values())
    out("PASS" if npads == 0 else "FAIL", P + "no silence padded in after the start", f"pads {json.dumps(pads)}, paddedMs {json.dumps(au.get('paddedMs'))}, start pad {json.dumps(au.get('startPadMs'))}, bursts absorbed {json.dumps(au.get('burstsAbsorbed'))}")
    mix = au.get("mix") or {}
    out("PASS" if mix and mix.get("clipped", 0) == 0 else ("FAIL" if mix else "WARN"), P + "no clipped samples in the recording",
        f"clipped {mix.get('clipped')}, limited {mix.get('limited')}, inputClipped {json.dumps(mix.get('inputClipped'))}" if mix else "no stats.audio.mix in the meeting")
    stt = st.get("stt") or {}
    have = all(k in stt for k in ("passes", "avgPassMs", "drainMs"))
    out("PASS" if have and stt.get("passes", 0) > 0 else "FAIL", P + "transcriber timings recorded (stats.stt)", json.dumps(stt)[:300])
    out("INFO", P + "audio rate", json.dumps(au.get("rate"))[:200])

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
