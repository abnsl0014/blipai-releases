# Sourced by run-app.sh after the history check (signed in, the text box open).
#
# Mirrors tests/mac/long-dictation.sh: dictations over 15 s (about 20 s and 35 s) on the
# runner's own network and on a 1 Mbit/s uplink. They upload about 32 KB of audio per second
# of speech; builds with the beta stream_upload baked in (0.5.12-stream.3 and later: from
# 15 s of recording) send it while it is recorded and log upload=stream on their
# [stt-timing] line in main.log. Every other build uploads at release (no upload= on that
# line, or no line at all before 0.5.12-stream.3), and the upload checks are INFO for them,
# so the same stage measures the baseline and the change.
#
# Slow uplink: tc paces traffic to proxy.tryblipai.com at 1 Mbit/s for two dictations, then
# the rules are removed. Needs tc (iproute2): the Ubuntu runners have it; in a distro
# container the stage installs it, and says SKIP if it can't.
#
# The texts are also lines of phrases.txt, so the workflow's voice job renders them with
# macOS's `say`, as for the Mac test.

long_text="Good morning everyone. I wanted to share a quick update on the garden project before our meeting on Thursday. The new raised beds are finished, and the soil was delivered on Monday afternoon. We planted tomatoes, peppers, and three kinds of lettuce along the south fence, where the light is best. The watering schedule is now twice a day, early in the morning and again after sunset. Next week we still need to fix the gate, label every row, and order more mulch for the paths. If you can help on Saturday, please bring gloves, a hat, and plenty of water. Thank you all for the hard work so far, it already looks wonderful."
long_text2="Here is the plan for the community library fair next month. We will set up twelve tables in the main hall, with children's books near the windows and cookbooks by the door. Volunteers arrive at eight, the doors open at ten, and we close at four in the afternoon. Every visitor can take two free books, and there will be a reading corner with music for younger kids. Please sign up for one shift on the shared sheet before Friday, and tell Maria if you can bring a folding table. After the fair we will donate the remaining books to the hospital and the two schools nearby. Thanks again for helping make this a great day for the neighborhood."
# About 20 s each: past the 15 s mark where streaming starts, under 30 s.
mid_text="Quick note about the team lunch on Friday. We booked a table for ten at the Italian place across the street, at half past twelve. Please let me know by Wednesday if you have any allergies, and whether you prefer pasta or pizza. If it rains, we will order in and eat in the big meeting room on the third floor instead."
mid_text2="Reminder for everyone working on the website this week. The new photos are in the shared folder, sorted by page. Please replace the old banner on the home page first, then update the prices on the plans page. Send me a link to the preview before Thursday evening, and I will check it on my phone and my laptop."

stream_build=0
app_has '"stream_upload"' && stream_build=1   # build-flags.json of a test build with the beta baked in

wav_seconds() {  # wav_seconds FILE → whole seconds of a PCM WAV (header sizes, not trusted: file size)
  python3 - "$1" << 'PY' 2>/dev/null || echo 0
import sys, wave
w = wave.open(sys.argv[1])
print(int(w.getnframes() / w.getframerate()))
PY
}

ptt_long() {  # ptt_long "text": hold Ctrl+Super, play a long phrase, release (time limit from its length)
  render_speech "$1"
  local f secs; f=$(speech_file "$1"); secs=$(( $(wav_seconds "$f") + 15 ))
  key down ctrl; key down super; sleep 0.6
  with_timeout "$secs" paplay --device=voice "$f" || echo "$(date -u +%T) paplay of a long phrase failed or hung" >> "$OUT/paplay-retries.txt"
  sleep 0.8; key up super; key up ctrl
  RELEASED_AT=$(date +%s%3N)
}

# On Linux the app types the text key by key, so 600 characters take several seconds to
# arrive. wait_text (2 s after the first character) would read a part of it, and the next
# take's clear would race the rest. This waits for the box to stop changing.
wait_typed() {  # wait_typed SECONDS → prints the box's text once it has been unchanged for 2 s; sets FIRST_TEXT_AT
  local deadline=$(( $(date +%s) + ${1:-30} )) last="" cur same=0
  FIRST_TEXT_AT=""
  while [ "$(date +%s)" -lt "$deadline" ]; do
    if target_has_text; then
      [ -n "$FIRST_TEXT_AT" ] || FIRST_TEXT_AT=$(now_ms)
      cur=$(target_text | md5sum)
      if [ "$cur" = "$last" ]; then
        same=$((same + 1))
        if [ "$same" -ge 8 ]; then target_text; return 0; fi
      else same=0; last=$cur; fi
    fi
    sleep 0.25
  done
  target_has_text && { target_text; return 0; }
  return 1
}

long_dictation() {  # long_dictation NAME TEXT → judges it; sets LD_WAIT (release→first text, ms) and LD_LINE ([stt-timing])
  local name="$1" text="$2" typed log lines_before
  log=$(app_log); lines_before=$( [ -n "$log" ] && wc -l < "$log" || echo 0)
  focus_target
  ptt_long "$text"
  wait_typed 120 > "$RUNNER_TEMP/long-typed.txt"   # not in $(...): FIRST_TEXT_AT must reach this shell
  typed=$(cat "$RUNNER_TEMP/long-typed.txt")
  judge "$name" "$text" "$typed" 80
  log=$(app_log)
  LD_LINE=$( [ -n "$log" ] && tail -n +"$((lines_before + 1))" "$log" | grep -a '\[stt-timing\] client=' | tail -n 1 | sed 's/.*\[stt-timing\] //')
  if [ -n "$FIRST_TEXT_AT" ]; then LD_WAIT=$((FIRST_TEXT_AT - RELEASED_AT)); else LD_WAIT=-; fi
}

upload_of() { grep -o 'upload=[^ ]*' <<< "$1" | head -n 1 | sed 's/upload=//'; }
judge_upload() {  # judge_upload CHECK LINE
  local up; up=$(upload_of "$2")
  if [ "$stream_build" = 1 ]; then
    if [ "$up" = stream ]; then record PASS "$1" "upload=stream: $(grep -o 'sent=[^ ]* atRelease=[^ ]*' <<< "$2")"
    elif [ -n "$2" ]; then record FAIL "$1" "upload=${up:-batch} (expected stream); line: $(cut -c1-200 <<< "$2")"
    else record FAIL "$1" "no [stt-timing] line for this dictation in main.log"; fi
  else
    record INFO "$1" "this build has no stream_upload baked in: upload=${up:-batch (at release)}"
  fi
}

render_speech "$long_text" "$long_text2" "$mid_text" "$mid_text2"
record INFO "Long dictation speech" "$(wav_seconds "$(speech_file "$long_text")") s and $(wav_seconds "$(speech_file "$long_text2")") s of speech; 20 s takes: $(wav_seconds "$(speech_file "$mid_text")") s and $(wav_seconds "$(speech_file "$mid_text2")") s"

video_start long-dictation
# L1. Long dictation on the runner's network.
long_dictation "Long dictation (over 30 s) types everything" "$long_text"
record INFO "Long dictation: key released → text" "${LD_WAIT} ms; $(cut -c1-220 <<< "$LD_LINE")"
judge_upload "Long dictation streams while recording" "$LD_LINE"

# M1. A 20 s dictation on the runner's network (streams from 15 s).
long_dictation "20 s dictation types everything" "$mid_text"
record INFO "20 s dictation: key released → text" "${LD_WAIT} ms; $(cut -c1-220 <<< "$LD_LINE")"
judge_upload "20 s dictation streams while recording" "$LD_LINE"
video_stop

# L2 + M2. The same on a 1 Mbit/s uplink to the transcription server.
slow_ips=$(getent ahostsv4 proxy.tryblipai.com 2>/dev/null | awk '{print $1}' | sort -u | xargs)
slow_ips6=$(getent ahostsv6 proxy.tryblipai.com 2>/dev/null | awk '{print $1}' | grep ':' | grep -v '^::ffff:' | sort -u | xargs)
if ! command -v tc > /dev/null; then
  # A distro container: its package for tc (Fedora splits it out as iproute-tc).
  if command -v apt-get > /dev/null; then with_timeout 120 sudo -n env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq iproute2 > /dev/null 2>&1
  elif command -v dnf > /dev/null; then with_timeout 120 sudo -n dnf install -y -q iproute iproute-tc > /dev/null 2>&1
  elif command -v pacman > /dev/null; then with_timeout 120 sudo -n pacman -S --noconfirm --needed iproute2 > /dev/null 2>&1; fi
fi
dev=$(ip route show default 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); exit }}')
if [ -z "$slow_ips$slow_ips6" ]; then
  record SKIP "Long dictation on a slow uplink (1 Mbit/s)" "could not resolve proxy.tryblipai.com"
elif ! command -v tc > /dev/null || [ -z "$dev" ]; then
  record SKIP "Long dictation on a slow uplink (1 Mbit/s)" "no tc (iproute2) or no default route here"
else
  # prio with a priomap that never picks band 3: every other packet keeps flowing through
  # bands 1-2 as before; only the filters below send the server's addresses to band 3, which
  # tbf paces. (No `exit` anywhere here: run-app.sh sources this file.)
  sudo -n tc qdisc del dev "$dev" root > /dev/null 2>&1
  tc_ok=1
  : > "$OUT/tc-slow.txt"
  sudo -n tc qdisc add dev "$dev" root handle 1: prio bands 3 priomap 1 1 1 1 1 1 0 0 1 1 1 1 1 1 1 1 >> "$OUT/tc-slow.txt" 2>&1 || tc_ok=0
  [ "$tc_ok" = 1 ] && { sudo -n tc qdisc add dev "$dev" parent 1:3 handle 30: tbf rate 1mbit burst 15k latency 500ms >> "$OUT/tc-slow.txt" 2>&1 || tc_ok=0; }
  for ip in $slow_ips; do
    [ "$tc_ok" = 1 ] && { sudo -n tc filter add dev "$dev" parent 1:0 protocol ip prio 1 u32 match ip dst "$ip/32" flowid 1:3 >> "$OUT/tc-slow.txt" 2>&1 || tc_ok=0; }
  done
  for ip in $slow_ips6; do
    [ "$tc_ok" = 1 ] && { sudo -n tc filter add dev "$dev" parent 1:0 protocol ipv6 prio 2 u32 match ip6 dst "$ip/128" flowid 1:3 >> "$OUT/tc-slow.txt" 2>&1 || tc_ok=0; }
  done
  shaped=$(sudo -n tc -s qdisc show dev "$dev" 2>/dev/null | grep -m1 tbf)
  # Is the paced path alive? (On a Mac runner the pacer once dropped every packet to the proxy,
  # which read as an app failure.) Any HTTP answer from a fresh curl POST, 401 included, will do.
  pr=""
  if [ "$tc_ok" = 1 ] && [ -n "$shaped" ]; then
    head -c 131072 /dev/zero > "$OUT/probe.bin"
    pr=$(curl -s -o /dev/null -w '%{http_code} in %{time_total}s' --max-time 15 -X POST \
           --data-binary @"$OUT/probe.bin" https://proxy.tryblipai.com/ping 2> /dev/null || true)
    rm -f "$OUT/probe.bin"
    record INFO "Slow uplink: path check (curl POST /ping, 128 KB)" "${pr:-curl not available}"
  fi
  if [ "$tc_ok" != 1 ] || [ -z "$shaped" ]; then
    record SKIP "Long dictation on a slow uplink (1 Mbit/s)" "tc couldn't pace $dev here: $(head -c 200 "$OUT/tc-slow.txt" | tr '\n' ' ')"
    sudo -n tc qdisc del dev "$dev" root > /dev/null 2>&1
  elif [ "${pr%% *}" = 000 ]; then
    record SKIP "Long dictation on a slow uplink (1 Mbit/s)" "the paced path to proxy.tryblipai.com answered nothing (curl: $pr), so the slow-uplink takes would test the runner, not the app"
    sudo -n tc qdisc del dev "$dev" root > /dev/null 2>&1
  else
    record INFO "Uplink to proxy.tryblipai.com paced at 1 Mbit/s" "$dev: $shaped; to $slow_ips $slow_ips6"
    long_dictation "Long dictation on a slow uplink types everything" "$long_text2"
    slow_long_wait=$LD_WAIT; slow_long_line=$LD_LINE
    long_dictation "20 s dictation on a slow uplink types everything" "$mid_text2"
    slow_mid_wait=$LD_WAIT; slow_mid_line=$LD_LINE
    sent=$(sudo -n tc -s class show dev "$dev" 2>/dev/null | grep -A1 'class prio 1:3' | grep -o 'Sent [0-9]* bytes' | head -n 1)
    sudo -n tc qdisc del dev "$dev" root > /dev/null 2>&1
    record INFO "Slow uplink: key released → text" "${slow_long_wait} ms; $(cut -c1-220 <<< "$slow_long_line")"
    # How slow the upload really was (today's upload): up KB over (client − worker) ms.
    rate=$(python3 - "$slow_long_line" << 'PY'
import re, sys
l = sys.argv[1]
g = lambda k: (re.search(k + r'=(\d+)', l) or [None, None])[1]
up, client, worker = g('up'), g('client'), g('worker')
if 'upload=' not in l and up and client and worker and int(client) > int(worker):
    print(f"{int(up) * 8 / 1000 / ((int(client) - int(worker)) / 1000):.2f} Mbit/s measured on the upload")
PY
)
    [ -n "$rate" ] && record INFO "Slow uplink: measured" "$rate${sent:+ ($sent through the paced band)}"
    judge_upload "Slow uplink: long dictation streams while recording" "$slow_long_line"
    record INFO "Slow uplink, 20 s: key released → text" "${slow_mid_wait} ms; $(cut -c1-220 <<< "$slow_mid_line")"
    judge_upload "Slow uplink: 20 s dictation streams while recording" "$slow_mid_line"
  fi
fi
