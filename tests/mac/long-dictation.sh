# Dot-sourced by run-app.sh after the cursor stage (signed in, TextEdit open).
#
# Dictations over 15 s (about 20 s and 35 s), on the runner's own network and on a slow
# uplink. Most dictations are short; a longer one uploads about 32 KB of audio per second
# of speech, and on a slow uplink that upload used to happen after the key release
# (customer, 2026-12: 198 s take, 2.2 s in the Worker, 21.6 s waiting).
# Builds with the beta stream_upload baked in (0.5.12-stream.3 and later: from 15 s of
# recording) send the audio while it is recorded; their [stt-timing] line then ends in
# upload=stream. Every other build uploads at release (upload= missing), and the checks
# below are INFO for them, so the same stage measures the baseline and the change.
#
# Slow uplink: pf + dummynet pace traffic to proxy.tryblipai.com at 1 Mbit/s for one
# dictation, then the rules are removed (as 4g does for its block).

long_text="Good morning everyone. I wanted to share a quick update on the garden project before our meeting on Thursday. \
The new raised beds are finished, and the soil was delivered on Monday afternoon. \
We planted tomatoes, peppers, and three kinds of lettuce along the south fence, where the light is best. \
The watering schedule is now twice a day, early in the morning and again after sunset. \
Next week we still need to fix the gate, label every row, and order more mulch for the paths. \
If you can help on Saturday, please bring gloves, a hat, and plenty of water. \
Thank you all for the hard work so far, it already looks wonderful."
long_text2="Here is the plan for the community library fair next month. \
We will set up twelve tables in the main hall, with children's books near the windows and cookbooks by the door. \
Volunteers arrive at eight, the doors open at ten, and we close at four in the afternoon. \
Every visitor can take two free books, and there will be a reading corner with music for younger kids. \
Please sign up for one shift on the shared sheet before Friday, and tell Maria if you can bring a folding table. \
After the fair we will donate the remaining books to the hospital and the two schools nearby. \
Thanks again for helping make this a great day for the neighborhood."
# About 20 s each: past the 15 s mark where streaming starts, under 30 s.
mid_text="Quick note about the team lunch on Friday. We booked a table for ten at the Italian place across the street, at half past twelve. \
Please let me know by Wednesday if you have any allergies, and whether you prefer pasta or pizza. \
If it rains, we will order in and eat in the big meeting room on the third floor instead."
mid_text2="Reminder for everyone working on the website this week. The new photos are in the shared folder, sorted by page. \
Please replace the old banner on the home page first, then update the prices on the plans page. \
Send me a link to the preview before Thursday evening, and I will check it on my phone and my laptop."

stream_build=0
# build-flags.json of a test build with the beta baked in. (Not app_has: run-app.sh defines
# that after this stage.)
grep -qaF '"stream_upload"' "$APP/Contents/Resources/app.asar" 2>/dev/null && stream_build=1

speak_long() {  # speak_long "text" → plays it into BlackHole 2ch (a long phrase: time limit from its length); fails if sox failed or hung
  [ -s "$(speech_file "$1")" ] || render_speech "$1"
  local f secs; f=$(speech_file "$1"); secs=$(( $(speech_tenths "$f") / 10 + 15 ))
  with_timeout "$secs" sox -q "$f" -t coreaudio "BlackHole 2ch" && return 0
  echo "$(date -u +%T) sox long phrase failed or hung: ${1:0:60}" >> "$OUT/sox-retries.txt"
  return 1
}

long_dictation() {  # long_dictation NAME TEXT → judges it; sets LD_WAIT (release→text ms) and LD_LINE ([stt-timing], or "SKIPPED")
  local name="$1" text="$2" t0 t1 typed try lines_before
  # sox now and then hangs opening BlackHole and plays nothing for its whole time limit
  # (speak_to in lib.sh). In a long take the app then hears 50 s of silence, says so
  # ([mic-problem] kind=no-signal) and types nothing: correct, but it read as a FAIL of the
  # app (macos-15-intel, run 50381590705). Such a take tests the runner: play it once more,
  # and if sox hangs again, SKIP the take instead of judging it.
  for try in 1 2; do
    lines_before=$(wc -l < "$(app_log)" 2>/dev/null || echo 0)
    focus_textedit
    "$KEYS" down fn
    sleep 0.6
    if speak_long "$text"; then
      sleep 0.8
      "$KEYS" up fn
      t0=$(now_ms)
      typed=$(wait_text 90)
      t1=$(now_ms)
      judge "$name" "$text" "$typed" 80
      LD_LINE=$(tail -n +"$((lines_before + 1))" "$(app_log)" 2>/dev/null | grep -a '\[stt-timing\] client=' | tail -n 1 | sed 's/.*\[stt-timing\] //')
      if [ -n "$typed" ]; then LD_WAIT=$((t1 - t0 - 2000)); else LD_WAIT=-; fi
      return 0
    fi
    "$KEYS" up fn
    # Let the app finish with the silent take (it shows its no-signal notice), then clear
    # whatever it may have typed.
    sleep 8
    osa -e 'tell application "TextEdit" to set text of document 1 to ""' > /dev/null 2>&1 || true
  done
  record SKIP "$name" "the runner's sox hung twice and played nothing into BlackHole, so the app heard silence (see sox-retries.txt)"
  LD_LINE=SKIPPED; LD_WAIT=-
}

upload_of() { grep -o 'upload=[^ ]*' <<< "$1" | head -n 1 | sed 's/upload=//'; }
judge_upload() {  # judge_upload CHECK LINE
  local up; up=$(upload_of "$2")
  if [ "$2" = SKIPPED ]; then
    record SKIP "$1" "the take was skipped (the runner's sox hung)"
  elif [ "$stream_build" = 1 ]; then
    if [ "$up" = stream ]; then record PASS "$1" "upload=stream: $(grep -o 'sent=[^ ]* atRelease=[^ ]*' <<< "$2")"
    elif [ -n "$2" ]; then record FAIL "$1" "upload=${up:-batch} (expected stream); line: $(cut -c1-200 <<< "$2")"
    else record FAIL "$1" "no [stt-timing] line for this dictation"; fi
  else
    record INFO "$1" "this build has no stream_upload baked in: upload=${up:-batch (at release)}"
  fi
}

if [ ! -f "$(speech_file "$long_text")" ]; then render_speech "$long_text" "$long_text2"; fi
if [ ! -f "$(speech_file "$mid_text")" ]; then render_speech "$mid_text" "$mid_text2"; fi
record INFO "Long dictation speech" "$(( $(speech_tenths "$(speech_file "$long_text")") / 10 )) s and $(( $(speech_tenths "$(speech_file "$long_text2")") / 10 )) s of speech; 20 s takes: $(( $(speech_tenths "$(speech_file "$mid_text")") / 10 )) s and $(( $(speech_tenths "$(speech_file "$mid_text2")") / 10 )) s"

# L1. Long dictation on the runner's network.
long_dictation "Long dictation (over 30 s) types everything" "$long_text"
record INFO "Long dictation: key released → text" "${LD_WAIT} ms; $(cut -c1-220 <<< "$LD_LINE")"
judge_upload "Long dictation streams while recording" "$LD_LINE"
osa -e 'tell application "TextEdit" to set text of document 1 to ""' > /dev/null 2>&1 || true

# M1. A 20 s dictation on the runner's network (streams from 15 s).
long_dictation "20 s dictation types everything" "$mid_text"
record INFO "20 s dictation: key released → text" "${LD_WAIT} ms; $(cut -c1-220 <<< "$LD_LINE")"
judge_upload "20 s dictation streams while recording" "$LD_LINE"
osa -e 'tell application "TextEdit" to set text of document 1 to ""' > /dev/null 2>&1 || true

# L2. The same on a 1 Mbit/s uplink to the transcription server.
slow_ips=$( (dig +short A proxy.tryblipai.com; dig +short AAAA proxy.tryblipai.com) | grep -E '^[0-9a-f.:]+$' | grep -E '[.:]' | sort -u | xargs)
if [ -z "$slow_ips" ]; then
  record SKIP "Long dictation on a slow uplink (1 Mbit/s)" "could not resolve proxy.tryblipai.com"
else
  {
    cat /etc/pf.conf
    echo 'dummynet-anchor "blip-slow"'
    echo 'anchor "blip-slow"'
  } > "$RUNNER_TEMP/pf-slow.conf"
  printf 'dummynet out quick proto tcp from any to { %s } pipe 1\n' "$(sed 's/ /, /g' <<< "$slow_ips")" > "$RUNNER_TEMP/pf-slow-anchor.conf"
  sudo dnctl pipe 1 config bw 1Mbit/s > /dev/null 2>&1
  sudo pfctl -E > /dev/null 2>&1
  sudo pfctl -f "$RUNNER_TEMP/pf-slow.conf" > /dev/null 2>&1
  sudo pfctl -a blip-slow -f "$RUNNER_TEMP/pf-slow-anchor.conf" > "$OUT/pf-slow.txt" 2>&1
  shaped=$(sudo pfctl -a blip-slow -s dummynet 2>/dev/null | head -n 2 | tr '\n' ' ')
  record INFO "Uplink to proxy.tryblipai.com paced at 1 Mbit/s" "${shaped:-no dummynet rule shown: $(head -c 200 "$OUT/pf-slow.txt")}"
  # Is the paced path alive? On one Intel run (2026-12-18) the pipe dropped every packet to the
  # proxy for the whole take: the app's own keep-alive pings stopped as well, and a fresh
  # connection timed out. That read as an app failure. A fresh curl POST tells the two apart
  # before the app is asked; any HTTP answer (401 without a token) means the path works.
  head -c 131072 /dev/zero > "$RUNNER_TEMP/probe.bin"
  probe() { curl -s -o /dev/null -w '%{http_code} in %{time_total}s' --max-time 15 -X POST \
              --data-binary @"$RUNNER_TEMP/probe.bin" https://proxy.tryblipai.com/ping 2> /dev/null || true; }
  pr=$(probe); code=${pr%% *}
  if [ "$code" = 000 ]; then
    # Once more with the pipe and the rule loaded afresh.
    sudo dnctl -q flush > /dev/null 2>&1; sudo dnctl pipe 1 config bw 1Mbit/s > /dev/null 2>&1
    sudo pfctl -a blip-slow -f "$RUNNER_TEMP/pf-slow-anchor.conf" >> "$OUT/pf-slow.txt" 2>&1
    pr2=$(probe); code=${pr2%% *}; pr="$pr; again: $pr2"
  fi
  if [ "$code" = 000 ]; then slow_ok=0; else slow_ok=1; fi
  record INFO "Slow uplink: path check (curl POST /ping, 128 KB)" "$pr"
  if [ "$slow_ok" = 1 ]; then
    long_dictation "Long dictation on a slow uplink types everything" "$long_text2"
    slow_long_wait=$LD_WAIT; slow_long_line=$LD_LINE
    osa -e 'tell application "TextEdit" to set text of document 1 to ""' > /dev/null 2>&1 || true
    # M2. A 20 s dictation on the same slow uplink.
    long_dictation "20 s dictation on a slow uplink types everything" "$mid_text2"
    slow_mid_wait=$LD_WAIT; slow_mid_line=$LD_LINE
  fi
  sudo pfctl -a blip-slow -F all > /dev/null 2>&1
  sudo dnctl -q flush > /dev/null 2>&1
  sudo pfctl -f /etc/pf.conf > /dev/null 2>&1
fi
if [ -n "$slow_ips" ] && [ "$slow_ok" = 0 ]; then
  record SKIP "Long dictation on a slow uplink (1 Mbit/s)" "the runner's paced path to proxy.tryblipai.com answered nothing (curl: $pr), so the slow-uplink takes would test the runner, not the app"
elif [ -n "$slow_ips" ]; then
  record INFO "Slow uplink, 20 s: key released → text" "${slow_mid_wait} ms; $(cut -c1-220 <<< "$slow_mid_line")"
  judge_upload "Slow uplink: 20 s dictation streams while recording" "$slow_mid_line"
  LD_WAIT=$slow_long_wait; LD_LINE=$slow_long_line
  record INFO "Slow uplink: key released → text" "${LD_WAIT} ms; $(cut -c1-220 <<< "$LD_LINE")"
  # How slow the upload really was: batch = up KB over (client − worker) ms.
  rate=$(python3 - "$LD_LINE" << 'PY'
import re, sys
l = sys.argv[1]
g = lambda k: (re.search(k + r'=(\d+)', l) or [None, None])[1]
up, client, worker = g('up'), g('client'), g('worker')
if 'upload=' not in l and up and client and worker and int(client) > int(worker):
    print(f"{int(up) * 8 / 1000 / ((int(client) - int(worker)) / 1000):.2f} Mbit/s measured on the upload")
PY
)
  [ -n "$rate" ] && record INFO "Slow uplink: measured" "$rate"
  judge_upload "Slow uplink: long dictation streams while recording" "$LD_LINE"
  osa -e 'tell application "TextEdit" to set text of document 1 to ""' > /dev/null 2>&1 || true
fi
