#!/bin/bash
# Latency sweep on a Mac runner: when should a dictation start streaming its audio?
#
# Runs after tests/mac/setup-runner.sh, select-release.sh, install-app.sh and
# grant-permissions.sh (see .github/workflows/latency-sweep.yml). Signs in the test account,
# then for each network profile and each setting relaunches the app with that setting and
# does push-to-talk dictations into TextEdit (speech from `say` into the virtual mic, Fn from
# tests/mac/keys.swift). Each release time goes to releases.tsv; parse.py then matches it to
# the app's own [stt-timing] and [paste-timing] lines. Only timings are uploaded.
#
# Settings (env read by the app's fused-stream-upload.js, the same as a user can set):
#   batch        BLIP_STREAM_UPLOAD=0                                  (today's upload after release)
#   stream-N     BLIP_STREAM_UPLOAD=1 BLIP_STREAM_UPLOAD_AFTER_MS=N    (stream once N ms are recorded)
# Profiles:
#   fast   the runner's own network
#   slow   only traffic to the Worker shaped with pf + dummynet: 1 Mbit/s up, 20 Mbit/s down,
#          +60 ms each way (+120 ms round trip)
#
# Inputs (env): SETTINGS (default "batch 100 200 300 500 1000"), PROFILES ("fast slow"),
#               REPS (3: each of short / medium / long that many times per setting)
set -uo pipefail
mac="$(cd "$(dirname "$0")/../mac" && pwd)"
here="$(cd "$(dirname "$0")" && pwd)"
source "$mac/lib.sh"
LAT="$OUT/latency"
mkdir -p "$LAT"
RELEASES="$LAT/releases.tsv"
: > "$RELEASES"
SETTINGS="${SETTINGS:-batch 100 200 300 500 1000}"
PROFILES="${PROFILES:-fast slow}"
REPS="${REPS:-3}"
PROXY_HOST=proxy.tryblipai.com

SUPABASE_URL="${SUPABASE_URL:-https://hqwmccawtepvundsgnil.supabase.co}"
SUPABASE_KEY="${SUPABASE_KEY:-sb_publishable_TCu8hwzGitgxmzCu2rYHiA_6r3MImeD}"

now_ms() { perl -MTime::HiRes=time -e 'printf "%d\n", time * 1000'; }
key_server_running() { pgrep -f 'MacKeyServer' > /dev/null; }
signed_in() {
  local config; config=$(app_config)
  [ -n "$config" ] && python3 -c 'import json, sys; sys.exit(0 if json.load(open(sys.argv[1])).get("authToken") else 1)' "$config"
}
focus_textedit() {
  osa > /dev/null << 'OSA'
tell application "TextEdit"
  if (count of documents) is 0 then make new document
  set text of document 1 to ""
  activate
end tell
OSA
  sleep 1.5
}
textedit_has_text() { [ -n "$(textedit_text | tr -d '[:space:]')" ]; }
wait_text() {
  local deadline=$(( $(date +%s) + ${1:-30} ))
  while [ "$(date +%s)" -lt "$deadline" ]; do
    textedit_has_text && return 0
    sleep 0.25
  done
  return 1
}

phrase() {  # phrase short|medium|long → the text spoken for it (bash 3.2 on macOS: no associative arrays)
  case "$1" in
    short) echo "Sounds good, see you tomorrow." ;;
    medium) echo "Please send the quarterly report to the whole team before Friday afternoon." ;;
    long) echo "I looked at the numbers again this morning, and I think we should move the launch to next Thursday so the team has time to fix the last few bugs." ;;
  esac
}
render_speech "$(phrase short)" "$(phrase medium)" "$(phrase long)"
for p in short medium long; do
  record INFO "Phrase: $p" "$(speech_tenths "$(speech_file "$(phrase $p)")")/10 s of speech, held about 1.4 s longer"
done

# --- Sign in (as tests/mac/run-app.sh does) -------------------------------------------
if [ -z "${BLIP_TEST_EMAIL:-}" ] || [ -z "${BLIP_TEST_PASSWORD:-}" ]; then
  record FAIL "Sign in" "the sweep needs the BLIP_TEST_EMAIL and BLIP_TEST_PASSWORD secrets"
  exit 0
fi
session=$(curl -sS --max-time 30 -X POST "$SUPABASE_URL/auth/v1/token?grant_type=password" \
  -H "apikey: $SUPABASE_KEY" -H 'Content-Type: application/json' \
  -d "$(jq -n --arg e "$BLIP_TEST_EMAIL" --arg p "$BLIP_TEST_PASSWORD" '{email: $e, password: $p}')")
access=$(jq -r '.access_token // empty' <<< "$session")
refresh=$(jq -r '.refresh_token // empty' <<< "$session")
if [ -z "$access" ]; then
  record FAIL "Test account signs in (Supabase)" "$(jq -r '.error_description // .msg // .error // "no token"' <<< "$session")"
  exit 0
fi
echo "::add-mask::$access"
echo "::add-mask::$refresh"
touch "$OUT/.signed-in"
open -a "$APP"
wait_until 30 app_running
sleep 8
open "blipai://auth?token=$access&refresh_token=$refresh"
if wait_until 45 signed_in; then record PASS "Signs in" "token saved by the app"
else record FAIL "Signs in" "no token saved within 45 s"; exit 0; fi
sleep 3
quit_app || pkill -9 -x "$APP_PROCESS"
sleep 2

# Apple-silicon runners have a virtual mic that hears nothing; pick BlackHole 2ch there,
# as run-app.sh does. Intel runners have no other mic and use Auto-detect.
other_inputs=$(SwitchAudioSource -a -t input | grep -vE '^(BlackHole|Null Audio Device)' | paste -sd, -)
if [ -n "$other_inputs" ]; then
  python3 - "$(app_config)" << 'PY'
import json, sys
path = sys.argv[1]
cfg = json.load(open(path))
cfg.update(selectedMicrophoneId="chosen-in-settings", selectedMicrophoneLabel="BlackHole 2ch (Virtual)")
json.dump(cfg, open(path, "w"))
PY
fi

# --- Network shaping (pf + dummynet, the engine behind Network Link Conditioner) -------
# The runner's pf has no main ruleset loaded, so rules in Apple's anchors are never consulted.
# Load a main ruleset of our own (the runner is thrown away afterwards; shape_off restores
# /etc/pf.conf anyway). UDP too: Chromium can reach Cloudflare over HTTP/3.
PF_TOKEN=""
connect_ms() {  # median TCP connect time to the Worker over 5 tries
  for i in 1 2 3 4 5; do curl -o /dev/null -s --max-time 10 -w '%{time_connect}\n' "https://$PROXY_HOST/cdn-cgi/trace"; done \
    | sort -n | sed -n 3p | awk '{printf "%d", $1 * 1000}'
}
shape_on() {
  local ips
  ips=$( { dig +short A "$PROXY_HOST"; dig +short AAAA "$PROXY_HOST"; } | grep -E '^[0-9a-f.:]+$' | paste -sd' ' -)
  [ -n "$ips" ] || { echo "no addresses for $PROXY_HOST"; return 1; }
  sudo dnctl pipe 1 config bw 1Mbit/s delay 60
  sudo dnctl pipe 2 config bw 20Mbit/s delay 60
  PF_TOKEN=$(sudo pfctl -E 2>&1 | sed -n 's/.*Token : \([0-9]*\).*/\1/p')
  printf 'table <blipworker> { %s }\ndummynet out proto { tcp udp } from any to <blipworker> port 443 pipe 1\ndummynet in proto { tcp udp } from <blipworker> port 443 to any pipe 2\npass all\n' "$ips" \
    | sudo pfctl -f - 2>&1 | grep -v 'flushing of rules\|ALTQ\|^No ALTQ' || true
  echo "shaped $ips (pf token ${PF_TOKEN:-none}); rules: $(sudo pfctl -s dummynet 2>/dev/null | tr '\n' ' ')"
}
shape_off() {
  sudo pfctl -f /etc/pf.conf > /dev/null 2>&1 || true
  sudo dnctl -q flush > /dev/null 2>&1 || true
  [ -n "$PF_TOKEN" ] && sudo pfctl -X "$PF_TOKEN" > /dev/null 2>&1 || true
  PF_TOKEN=""
}
trap shape_off EXIT

# --- The sweep ----------------------------------------------------------------------------
launch_with() {  # launch_with NAME=VALUE... → the app, relaunched with those variables
  quit_app || pkill -9 -x "$APP_PROCESS"
  sleep 2
  local args=() kv
  for kv in "$@"; do args+=(--env "$kv"); done
  open "${args[@]}" -a "$APP"
  wait_until 30 app_running || return 1
  wait_until 30 key_server_running || return 1
  sleep 10   # windows, mic prewarm and the connection warm-up settle
}
dictate() {  # dictate PROFILE SETTING PHRASE WARMUP
  focus_textedit
  "$KEYS" down fn
  sleep 0.6
  speak "$(phrase "$3")"
  sleep 0.8
  "$KEYS" up fn
  printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$(now_ms)" >> "$RELEASES"
  wait_text 25 || echo "no text for $2/$3"
  sleep 2.5   # the paste's own tail, and a realistic pause before the next dictation
}

for profile in $PROFILES; do
  if [ "$profile" = slow ]; then
    before=$(connect_ms)
    out=$(shape_on 2>&1)
    after=$(connect_ms)
    if [ -z "$before" ] || [ -z "$after" ] || [ $((after - before)) -lt 80 ]; then
      record WARN "Network profile: slow" "shaping didn't take effect (connect ${before:-?} → ${after:-?} ms): skipped. $(tr '\n' ' ' <<< "$out" | cut -c1-200)"
      shape_off
      continue
    fi
    record INFO "Network profile: slow" "1 Mbit/s up, 20 Mbit/s down, +120 ms round trip to the Worker (connect $before → $after ms)"
  else
    record INFO "Network profile: fast" "the runner's own network (connect $(connect_ms) ms to the Worker)"
  fi
  for s in $SETTINGS; do
    if [ "$s" = batch ]; then setting=batch; envs=(BLIP_STREAM_UPLOAD=0)
    else setting="stream-$s"; envs=(BLIP_STREAM_UPLOAD=1 "BLIP_STREAM_UPLOAD_AFTER_MS=$s"); fi
    if ! launch_with "${envs[@]}"; then record FAIL "Launch: $profile / $setting" "the app or its key listener didn't start"; continue; fi
    dictate "$profile" "$setting" medium 1   # warm-up, not counted
    for rep in $(seq 1 "$REPS"); do
      for p in short medium long; do dictate "$profile" "$setting" "$p" 0; done
    done
    echo "done: $profile / $setting"
  done
  [ "$profile" = slow ] && shape_off
done
quit_app || pkill -9 -x "$APP_PROCESS"

# Sign the test session out on the server (as run-app.sh does at the end).
curl -sS --max-time 30 -X POST "$SUPABASE_URL/auth/v1/logout?scope=local" \
  -H "apikey: $SUPABASE_KEY" -H "Authorization: Bearer $access" > /dev/null 2>&1 || true

# --- Results: timings only ------------------------------------------------------------------
log=$(app_log)
platform="mac $(sw_vers -productVersion) $(uname -m)"
python3 "$here/parse.py" "$RELEASES" "$log" "$platform" "$LAT/records-mac.jsonl" | tee "$LAT/parse.txt"
grep -aE '\[(stt|paste)-timing\]|\[stream-upload\]' "$log" > "$LAT/timing-lines.txt" || true
python3 "$here/summarize.py" "$LAT/records-mac.jsonl" > "$LAT/summary-mac.md"
{ echo "## Latency sweep: Blip ${TAG:-?} on $platform"; echo; cat "$LAT/summary-mac.md"; } >> "$GITHUB_STEP_SUMMARY"
record INFO "Sweep" "$(cat "$LAT/parse.txt")"
