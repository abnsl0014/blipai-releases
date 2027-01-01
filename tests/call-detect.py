#!/usr/bin/env python3
"""Shared helper of the call-detection stage (0.5.14+) on Mac, Windows and Linux.

  call-detect.py serve PORT LOG     serves the test's pages on 127.0.0.1, in the foreground:
      /call       a page titled like a Google Meet call that takes the microphone and plays a
                  quiet tone, as a call does
      /call2 /call3 /call4   the same with other Meet codes; /zoom titled like a Zoom call
      /home       a page titled "Google Meet" that is no call, as Meet's own home page
      /send?to=/call2&off=5   the page that is open hangs up (lets go of the microphone), waits
                  that many seconds and becomes the next call, in the same tab
      /page       the same page titled "Voice typing": a browser on the mic that isn't a call
      /quiet      "Voice typing" without the tone, for desktops that hide window titles: there,
                  sound both ways is the only sign of a call in a browser
      /cal.ics    a calendar with one meeting (with a Meet link and a guest), once
      /event?in=N has set it to start N seconds from now
                  LOG gets a line when a page has the microphone, or why not
  call-detect.py config FILE MODE [CALENDAR_URL]
                  sets "When a call starts" (ask, auto or off) and the connected calendar in the
                  app's settings file, as the Meetings tab's Settings do. Clears a "too slow"
                  speed verdict (a runner has no GPU; the app offers no notes on such a PC) and
                  says so.
  call-detect.py meeting DIR ID     one line: status, trigger, stopReason, calendarTitle, tab separated
  call-detect.py ids DIR            the ids of the saved meetings, oldest first
"""
import datetime
import http.server
import json
import os
import sys
import time
import urllib.parse

PAGE = """<!doctype html><meta charset="utf-8"><title>%s</title><body>starting<script>
const say = (t) => { document.body.textContent = t; fetch('/log?' + encodeURIComponent(document.title + ': ' + t)); };
navigator.mediaDevices.getUserMedia({ audio: true }).then((s) => {
  window.stream = s;
  // Not even a silent AudioContext on /quiet: Chrome keeps its playback stream open once there is one.
  if (location.pathname !== '/quiet') {
    const c = window.sound = new AudioContext(), o = c.createOscillator(), g = c.createGain();
    g.gain.value = 0.003; o.frequency.value = 220; o.connect(g).connect(c.destination); o.start();
  }
  say('on the microphone (' + s.getAudioTracks()[0].label + ')');
}).catch((e) => say('no microphone: ' + e.name + ' ' + e.message));
const next = async () => {
  const go = await fetch('/go').then((r) => r.json()).catch(() => ({}));
  if (!go.to) return setTimeout(next, 500);
  if (window.stream) stream.getTracks().forEach((t) => t.stop());
  if (window.sound) sound.close();
  say('left the call');
  setTimeout(() => { location.href = go.to; }, go.off * 1000);
};
setTimeout(next, 500);
</script>"""
CALLS = {"/call": "Meet - abc-defg-hij", "/call2": "Meet – xyz-uvwx-rst", "/call3": "Meet – klm-nopq-tuv", "/call4": "Meet – def-ghij-klm", "/zoom": "Zoom Meeting"}
EVENT_TITLE = "Release test call"


def serve(port, log):
    state = {"start": None, "go": None}

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            url = urllib.parse.urlparse(self.path)
            body, kind = "", "text/html; charset=utf-8"
            if url.path in CALLS:
                body = PAGE % CALLS[url.path]
            elif url.path in ("/page", "/quiet"):
                body = PAGE % "Voice typing"
            elif url.path == "/home":
                body = '<!doctype html><meta charset="utf-8"><title>Google Meet</title><body>home page, no call'
            elif url.path == "/log":
                with open(log, "a", encoding="utf-8") as f:
                    f.write(urllib.parse.unquote(url.query) + "\n")
            elif url.path == "/send":
                q = urllib.parse.parse_qs(url.query)
                state["go"] = {"to": q["to"][0], "off": int(q["off"][0])}
            elif url.path == "/go":
                kind, body, state["go"] = "application/json", json.dumps(state["go"] or {}), None
            elif url.path == "/event":
                state["start"] = int(time.time()) + int(urllib.parse.parse_qs(url.query)["in"][0])
                body = str(state["start"])
            elif url.path == "/cal.ics":
                kind = "text/calendar; charset=utf-8"
                lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Blip release test//EN", "X-WR-CALNAME:Release test"]
                if state["start"]:
                    at = lambda s: datetime.datetime.fromtimestamp(s, datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
                    lines += ["BEGIN:VEVENT", "UID:release-test@blip", "DTSTART:" + at(state["start"]), "DTEND:" + at(state["start"] + 1800),
                              "SUMMARY:" + EVENT_TITLE, "LOCATION:https://meet.google.com/abc-defg-hij", "ATTENDEE:mailto:guest@example.com", "END:VEVENT"]
                body = "\r\n".join(lines + ["END:VCALENDAR", ""])
            data = body.encode()
            self.send_response(200)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def log_message(self, *args):
            pass

    http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()


def config(path, mode, calendar=None):
    cfg = json.load(open(path, encoding="utf-8"))
    mn = cfg.get("meetingNotes") or {}
    mn.update(enabled=True, onCall=mode, calendarReminders=True)
    mn.setdefault("consentAt", int(time.time() * 1000))
    cfg["meetingNotes"] = mn
    # An address with no keychain to encrypt it is stored as it is, and read the same way.
    cfg["meetingNotesCalendars"] = [{"id": "release-test", "name": "Release test", "host": "127.0.0.1", "url": calendar, "sealed": False}] if calendar else []
    speed = cfg.get("meetingNotesSpeed") or {}
    if speed.get("status") == "too-slow":
        speed["status"] = "slow"
        cfg["meetingNotesSpeed"] = speed
        print("speed verdict was too-slow on this runner; set to slow so the app offers notes")
    json.dump(cfg, open(path, "w", encoding="utf-8"))


def meeting(folder, name):
    try:
        m = json.load(open(os.path.join(folder, name + ".json"), encoding="utf-8"))
    except (OSError, ValueError):
        print("gone")
        return
    print("\t".join(str(m.get(k) or "-") for k in ("status", "trigger", "stopReason", "calendarTitle")))


def ids(folder):
    if os.path.isdir(folder):
        print("\n".join(sorted(f[:-5] for f in os.listdir(folder) if f.startswith("m-") and f.endswith(".json"))))


if __name__ == "__main__":
    cmd, args = sys.argv[1], sys.argv[2:]
    if cmd == "serve":
        serve(int(args[0]), args[1])
    elif cmd == "config":
        config(*args)
    elif cmd == "meeting":
        meeting(*args)
    elif cmd == "ids":
        ids(*args)
    else:
        sys.exit(__doc__)
