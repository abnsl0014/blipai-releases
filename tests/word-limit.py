#!/usr/bin/env python3
"""The word-limit stage's stand-in server (0.5.14+), used by tests/word-limit.sh (Mac, Linux) and
tests/windows/word-limit.ps1.

The app is started with BACKEND_URL and GROQ_PROXY_URL pointing here. Everything is passed on to the
real servers unchanged, except what the test turns on:
  plan=real            the plan check is the real one
  plan=over            it says the account has used up its words
  plan=pro             it says the account is on Pro (what an upgrade looks like to the app)
  plan=down            it fails, as when the backend is down
  refuse=fused         the speech server refuses a dictation for the word limit on the usual route
  refuse=all           and on the older route the app falls back to
  beta=language_detect the account's profile also lists this beta feature, as if it had been added to the
                       account in the database; beta= takes it away again
So the test account's plan and counters are never changed, and nobody pays for anything.

  word-limit.py serve PORT LOG    both servers: the backend on PORT, the speech server on PORT+1
  word-limit.py set PORT plan=over refuse=none
  word-limit.py count PORT NAME   how many: checks, over, refused, fused, older, beta, forwarded, errors
  word-limit.py ready PORT        exit 0 if the real servers answer through it
LOG gets one line per request: time, server, method, path, status. No headers, tokens or bodies.
"""
import http.client
import json
import ssl
import sys
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

BACKEND = "mantra-backend-app.azurewebsites.net"
SPEECH = "proxy.tryblipai.com"
FUSED = "/v1/transcribe-and-polish"
OLDER = "/audio/transcriptions"
PROFILE = "/api/blipai/auth/me"
HOP = {"connection", "keep-alive", "transfer-encoding", "te", "trailer", "upgrade", "proxy-connection", "host",
       "content-length", "expect"}
# What the backend's can_use_words() answers (remaining goes below zero past the limit).
PLANS = {
    "over": {"can_use": False, "subscription_tier": "free", "words_used_this_week": 2104, "word_limit": 2000,
             "remaining": -104, "week_start_date": None, "is_lifetime": False},
    "pro": {"can_use": True, "subscription_tier": "pro", "words_used_this_week": 2104, "word_limit": 2000,
            "remaining": 999999, "week_start_date": None, "is_lifetime": False},
}
# What the speech proxy answers (cloudflare-proxy/src/index.js).
REFUSAL = {"error": "Weekly word limit reached", "words_used_this_week": 2104, "weekly_word_limit": 2000, "remaining": 0}

state = {"plan": "real", "refuse": "none", "beta": ""}
counts = {}
lock = threading.Lock()
log_file = None


def count(name):
    with lock:
        counts[name] = counts.get(name, 0) + 1


def note(server, method, path, status):
    with lock:
        log_file.write("%s %s %s %s -> %s\n" % (time.strftime("%H:%M:%S"), server, method, path.split("?")[0], status))
        log_file.flush()


def tls():
    context = ssl.create_default_context()
    if not context.cert_store_stats().get("x509_ca"):   # a Python without the system's certificates
        try:
            import certifi
            context = ssl.create_default_context(cafile=certifi.where())
        except ImportError:
            pass
    return context


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def body(self):
        if "chunked" in (self.headers.get("Transfer-Encoding") or "").lower():   # a dictation streamed while recorded
            out = b""
            while True:
                size = int(self.rfile.readline().split(b";")[0].strip() or b"0", 16)
                if size == 0:
                    while self.rfile.readline().strip():
                        pass
                    return out
                out += self.rfile.read(size)
                self.rfile.readline()
        return self.rfile.read(int(self.headers.get("Content-Length") or 0))

    def reply(self, status, payload, headers=()):
        data = payload if isinstance(payload, bytes) else json.dumps(payload).encode()
        self.send_response(status)
        for k, v in headers or [("Content-Type", "application/json")]:
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)

    def handle_any(self):
        try:
            body = self.body()
        except Exception:   # the app gave up on an upload half-way (a cancelled dictation)
            self.close_connection = True
            return
        server, path = self.server.name, self.path
        if path.startswith("/__set"):
            with lock:
                state.update(json.loads(body))
            return self.reply(200, state)
        if path == "/__state":
            return self.reply(200, dict(state, counts=counts))
        plan, refuse = state["plan"], state["refuse"]
        if server == "backend" and path.startswith("/api/blipai/usage/check"):
            count("checks")
            if plan == "down":
                note(server, self.command, path, "503 (test)")
                return self.reply(503, {"detail": "test: the backend is down"})
            if plan in PLANS:
                if plan == "over":
                    count("over")
                note(server, self.command, path, "%s (test)" % plan)
                return self.reply(200, PLANS[plan])
        if server == "speech" and self.command == "POST":
            fused, older = path.startswith(FUSED), OLDER in path
            if fused:
                count("fused")
            if older:
                count("older")
            if (fused and refuse in ("fused", "all")) or (older and refuse == "all"):
                count("refused")
                note(server, self.command, path, "429 word limit (test)")
                return self.reply(429, REFUSAL)
        self.forward(BACKEND if server == "backend" else SPEECH, body)

    def forward(self, host, body):
        conn = http.client.HTTPSConnection(host, timeout=60, context=self.server.tls)
        try:
            headers = {k: v for k, v in self.headers.items() if k.lower() not in HOP}
            headers["Host"] = host
            headers["Content-Length"] = str(len(body))
            beta = state["beta"] if host == BACKEND and self.command == "GET" and self.path.split("?")[0] == PROFILE else ""
            if beta:   # the answer is changed below, so it has to come uncompressed
                headers = {k: v for k, v in headers.items() if k.lower() not in ("accept-encoding", "if-none-match")}
            conn.request(self.command, self.path, body=body if body or self.command in ("POST", "PUT", "PATCH") else None, headers=headers)
            r = conn.getresponse()
            data = r.read()
            count("forwarded")
            note(self.server.name, self.command, self.path, "%s%s" % (r.status, " + %s (test)" % beta if beta else ""))
            if beta and r.status == 200:
                profile = json.loads(data)
                profile["beta_features"] = [f for f in profile.get("beta_features") or [] if f != beta] + [beta]
                data = json.dumps(profile).encode()
                count("beta")
            self.reply(r.status, data, [(k, v) for k, v in r.getheaders() if k.lower() not in HOP])
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True
        except Exception as e:
            count("errors")
            note(self.server.name, self.command, self.path, "failed: %s" % type(e).__name__)
            try:
                self.reply(502, {"error": "test server: %s" % type(e).__name__})
            except Exception:
                self.close_connection = True
        finally:
            conn.close()

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = do_HEAD = do_OPTIONS = handle_any


def serve(port, log):
    global log_file
    log_file = open(log, "a")
    context = tls()
    servers = []
    for i, name in enumerate(("backend", "speech")):
        s = ThreadingHTTPServer(("127.0.0.1", port + i), Handler)
        s.name, s.tls, s.daemon_threads = name, context, True
        servers.append(s)
        threading.Thread(target=s.serve_forever, daemon=True).start()
    while True:
        time.sleep(3600)


def ask(port, path, payload=None):
    # No proxy from the environment: this is the machine itself.
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    data = None if payload is None else json.dumps(payload).encode()
    with opener.open(urllib.request.Request("http://127.0.0.1:%d%s" % (port, path), data=data), timeout=20) as r:
        return json.loads(r.read() or b"null")


def main():
    cmd, port = sys.argv[1], int(sys.argv[2])
    if cmd == "serve":
        serve(port, sys.argv[3])
    elif cmd == "set":
        new = dict(a.split("=", 1) for a in sys.argv[3:])
        if new.get("plan", "real") not in ("real", "over", "pro", "down") or new.get("refuse", "none") not in ("none", "fused", "all"):
            sys.exit("bad state: %s" % new)
        print(json.dumps(ask(port, "/__set", new)))
    elif cmd == "count":
        print(ask(port, "/__state")["counts"].get(sys.argv[3], 0))
    elif cmd == "ready":
        import urllib.error
        for p, path in ((port, "/health"), (port + 1, "/ping")):
            try:
                urllib.request.build_opener(urllib.request.ProxyHandler({})).open("http://127.0.0.1:%d%s" % (p, path), timeout=30)
            except urllib.error.HTTPError as e:   # any answer from the real server will do (/ping wants a token)
                if e.code == 502:
                    sys.exit("no answer from the real server behind port %d: %s" % (p, e.read()[:200]))
        print("both servers answer")
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
