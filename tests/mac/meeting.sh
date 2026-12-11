# Meeting notes (beta): a scripted two-person meeting, recorded and transcribed on this Mac.
# Sourced by run-app.sh after the dictation checks, while the test account is signed in;
# it uses run-app.sh's helpers (launch, ui_dump, press, app_has).
#
#   1. Turns meeting notes on, as a person does in the Meetings tab (Turn On, with its
#      consent), and downloads the two speech models the app's own Download fetches, from
#      the same URLs, into the app's models folder.
#   2. Starts a meeting with the meeting shortcut (Option+M).
#   3. Plays tests/meeting-script.json: "Them" on the default output, which the app records
#      as the call's audio (system-audio tap), and "You" into the virtual mic, with
#      alternating turns, one overlap, a pause, and a reply that repeats the other side's
#      words. A date, a number and an owner are planted in it.
#   4. Stops with the same shortcut and follows the meeting to "done": the HUD's
#      "Meeting saved" prompt, and the Meetings tab's "Transcribing… about N min left"
#      while there's a backlog, then "Writing notes…".
#   5. Checks the saved meeting JSON and recording (tests/meeting-check.py) and writes the
#      timings to the job summary.

# The app log's meeting lines, the transcriber's stderr and what the app saved for its next
# meeting, in the job log (redacted as report.sh does), so a failure can be read without
# downloading the artifact. Runs after the stage however it ended, including when a
# meeting never started.
show_meeting_log() {
  # What the app remembered for its next meeting: the transcriber profile that worked, and
  # its speed verdict ('too-slow' from 'meeting' when even the CPU build couldn't keep up).
  local P="Meeting:" key
  for key in meetingNotesSpeed meetingNotesGpuProfile; do
    record INFO "$P saved $key" "$(python3 -c 'import json, sys; v = json.load(open(sys.argv[1])).get(sys.argv[2]); print("none" if v is None else json.dumps(v, separators=(",", ":")))' "$(app_config)" "$key" 2>/dev/null)"
  done
  grep -a -E '\[Meeting[A-Za-z]*\]|meeting|speed check|[Ss]ystem audio|audio tap|came back empty|device_invalidated' "$(app_log)" 2>/dev/null | tail -n 200 > "$OUT/meeting-log.txt"
  echo "::group::App log: meeting lines (last 80)"
  tail -n 80 "$OUT/meeting-log.txt" | sed -E \
    -e 's/eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/<jwt>/g' \
    -e 's/((access_|refresh_)?token)=[^&" ]+/\1=<redacted>/g' \
    -e 's/(Bearer )[A-Za-z0-9._~+\/-]+/\1<redacted>/g' \
    -e 's/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/<email>/g'
  echo "::endgroup::"
  # The meeting the stage checked; else the newest. Any meeting started after it is named,
  # since a second Option+M can start one.
  local dir; dir="$(dirname "$(app_config)")/meeting-notes"
  local last="${MEETING_CHECKED:-$(ls "$dir"/m-*.json 2>/dev/null | sort | tail -n 1)}"
  local later; later=$(ls "$dir"/m-*.json 2>/dev/null | sort | awk -v m="$last" '$0 > m' | xargs -n1 basename 2>/dev/null | tr '\n' ' ')
  [ -n "$later" ] && record WARN "$P only one meeting in the test" "also started: $later"
  if [ -n "$last" ]; then
    echo "::group::Transcript of $(basename "$last") (the test's scripted voices)"
    python3 "$here/../meeting-transcript.py" "$last" 2>&1 | tail -n 60
    echo "::endgroup::"
    # The meeting's own counters (numbers only; the transcript is above), for reading a
    # failure without the artifact.
    echo "::group::Meeting JSON: stats, audio, capture, warnings"
    python3 -c '
import json, sys
m = json.load(open(sys.argv[1]))
sc = ((m.get("stats") or {}).get("audio") or {}).get("systemCapture") or {}
diag = sc.pop("diag", None)   # from 0.5.12-beta.7: printed in full below, kept out of the 4000 here
for k in ("stats", "audio", "capture", "warnings", "stopReason", "status"):
    print(k + ": " + json.dumps(m.get(k), separators=(",", ":"))[:4000])
if diag is not None:
    print("::endgroup::")
    lines = diag if isinstance(diag, list) else str(diag).splitlines()
    print(f"::group::Call-audio helper diag (stats.audio.systemCapture.diag, {len(lines)} lines)")
    for line in lines:
        print(line if isinstance(line, str) else json.dumps(line, separators=(",", ":")))
' "$last" 2>&1
    echo "::endgroup::"
  fi
  # The call-audio helper's diag lines as "[AudioTapManager] <line>", if the app prints them
  # (stdout or its log file); the meeting keeps only the last 40. From the helper's last
  # start ("0s …"), up to 400 lines.
  local tap_src tap_n
  for tap_src in "$OUT/app-stdout.log" "$(app_log)"; do
    tap_n=$(grep -a -c '\[AudioTapManager\] ' "$tap_src" 2>/dev/null)
    [ "${tap_n:-0}" -gt 0 ] || continue
    echo "::group::Call-audio helper lines in $(basename "$tap_src") ([AudioTapManager], $tap_n in all; from its last start, up to 400)"
    grep -a -o '\[AudioTapManager\] .*' "$tap_src" | sed 's/^\[AudioTapManager\] //' \
      | awk '/^0s / { n = 0 } { buf[n++] = $0 } END { for (i = 0; i < n && i < 400; i++) print buf[i] }'
    echo "::endgroup::"
  done
  # The transcriber host inherits the app's stdio, so whisper.cpp and ggml write their own
  # errors (a GGML_ASSERT, a Metal command-buffer failure) to app-stderr.log: the reason
  # behind an "exited with code 6" in the app log.
  grep -a -n -i -B5 -E 'GGML_ASSERT|ggml_metal|command buffer|timeout|error|abort|fatal|signal|no GPU|whisper_init' \
    "$OUT/app-stderr.log" 2>/dev/null | tail -n 150 > "$OUT/meeting-stderr.txt"
  echo "::group::App stderr: transcriber errors ($(wc -l < "$OUT/app-stderr.log" 2>/dev/null | tr -d ' ') lines in all)"
  sed -E \
    -e 's/eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/<jwt>/g' \
    -e 's/((access_|refresh_)?token)=[^&" ]+/\1=<redacted>/g' \
    -e 's/(Bearer )[A-Za-z0-9._~+\/-]+/\1<redacted>/g' \
    -e 's/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/<email>/g' "$OUT/meeting-stderr.txt"
  echo "::endgroup::"
}

meeting_stage() {
  local P="Meeting:"
  local script_json="$here/../meeting-script.json"
  # Look in the asar's header, which lists every packaged folder: release builds obfuscate
  # main.js, so the require('./meeting-notes/session') text isn't there to find.
  if ! app_has '"meeting-notes":{"files":'; then
    record SKIP "$P meeting notes" "this version has no meeting notes"
    return 0
  fi
  MEETING_STAGE_RAN=1
  local config userdata models_dir
  config=$(app_config)
  userdata=$(dirname "$config")
  models_dir="$userdata/models"
  mkdir -p "$models_dir"

  # Beta access: the account's beta flag, or a test build's baked-in build-flags.json.
  local log_path; log_path=$(app_log)
  local beta_line; beta_line=$(grep -a 'beta access:' "$log_path" 2>/dev/null | tail -n 1 | sed 's/.*\] //' | cut -c1-120)
  local baked; baked=$(grep -a 'TEST BUILD: beta features baked in' "$log_path" 2>/dev/null | tail -n 1 | sed 's/.*TEST BUILD/TEST BUILD/' | cut -c1-120)
  record INFO "$P beta access" "${beta_line:-not logged}${baked:+; $baked}"

  # 1. Models, from the URLs in the app's models.js (what its Download button fetches).
  local f url size
  while read -r f url size; do
    if [ "$(stat -f %z "$models_dir/$f" 2>/dev/null)" != "$size" ]; then
      retry curl -fsSL --max-time 900 -o "$models_dir/$f" "$url" || true
    fi
    if [ "$(stat -f %z "$models_dir/$f" 2>/dev/null)" = "$size" ]; then
      record PASS "$P speech model in place: $f" "$size bytes"
    else
      record FAIL "$P speech model in place: $f" "download failed ($(stat -f %z "$models_dir/$f" 2>/dev/null || echo 0) of $size bytes)"
      return 0
    fi
  done << 'MODELS'
ggml-large-v3-turbo-q5_0.bin https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin 574041195
ggml-silero-v5.1.2.bin https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v5.1.2.bin 885098
MODELS

  # Turn it on (Meetings tab → Turn On → the consent dialog's Turn On saves consentAt).
  # The app reads its settings at launch to register the shortcut, so quit and relaunch.
  quit_app || pkill -9 -x "$APP_PROCESS"
  python3 - "$config" << 'PY'
import json, sys, time
path = sys.argv[1]
cfg = json.load(open(path))
mn = cfg.get("meetingNotes") or {}
mn.update(enabled=True, consentAt=int(time.time() * 1000))
cfg["meetingNotes"] = mn
json.dump(cfg, open(path, "w"))
PY
  record INFO "$P turned on" "meetingNotes.enabled and consentAt set in the app's settings, as its Turn On does"
  launch
  sleep 12
  if ! app_running; then record FAIL "$P app runs with meeting notes on" "the app exited"; collect_crash_reports; return 0; fi
  local beta_env=""
  local ready; ready=$(grep -a 'ready (beta access' "$(app_log)" 2>/dev/null | tail -n 1 | sed 's/.*ready/ready/' | cut -c1-80)
  if ! grep -q 'beta access: true' <<< "$ready" && ! grep -q 'meeting_notes' <<< "$baked"; then
    # Neither the test account nor this build is in the beta. Beta users run this same
    # code, so turn the beta on with the app's own override (BLIP_BETA_FEATURES) and say so.
    # A build with meeting_notes baked in must not need this: it fails below instead.
    quit_app || pkill -9 -x "$APP_PROCESS"
    beta_env=BLIP_BETA_FEATURES=meeting_notes
    LAUNCH_ENV=$beta_env launch
    sleep 12
    if ! app_running; then record FAIL "$P app runs with meeting notes on" "the app exited"; collect_crash_reports; return 0; fi
    record INFO "$P beta access" "from BLIP_BETA_FEATURES=meeting_notes: the test account isn't in the beta and this build has none baked in"
    ready=$(grep -a 'ready (beta access' "$(app_log)" 2>/dev/null | tail -n 1 | sed 's/.*ready/ready/' | cut -c1-80)
  fi
  if grep -q 'beta access: true, enabled: true' <<< "$ready"; then record PASS "$P turned on, with beta access" "$ready"
  else record FAIL "$P turned on, with beta access" "app logged: ${ready:-nothing}; without the beta (account flag or a test build's beta_features) the shortcut does nothing"; return 0; fi

  # 3a. The voices: two speakers, so the transcript reads as a conversation.
  local them_voice=Samantha you_voice=Daniel
  say -v "$them_voice" -o "$RUNNER_TEMP/voice-check.aiff" "test" 2> /dev/null || them_voice=""
  say -v "$you_voice" -o "$RUNNER_TEMP/voice-check.aiff" "test" 2> /dev/null || you_voice=""
  local n=0 who text file
  local -a files whos overlaps pauses
  while IFS=$'\t' read -r who text overlap pause; do
    n=$((n + 1))
    file="$RUNNER_TEMP/meeting-turn-$n.aiff"
    local voice; [ "$who" = them ] && voice=$them_voice || voice=$you_voice
    local try
    for try in 1 2 3; do
      with_timeout 60 say ${voice:+-v "$voice"} -o "$file" "$text"
      [ "$(speech_tenths "$file")" -ge 5 ] && break
    done
    files+=("$file"); whos+=("$who"); overlaps+=("$overlap"); pauses+=("$pause")
  done < <(python3 -c '
import json, sys
for t in json.load(open(sys.argv[1]))["turns"]:
    print("\t".join([t["who"], t["text"], str(t.get("overlap_with_next", 0)), str(t.get("pause_after", 0))]))
' "$script_json")
  local out_dev; out_dev=$(SwitchAudioSource -c -t output)
  local out_before="$out_dev"
  # per-turn-64ch: the other side plays to BlackHole 64ch while the default output stays
  # where it is, as a call app routed to headphones would. The app's tap has to hear it there.
  # per-turn-swap: the default output becomes BlackHole 64ch and the other side plays to
  # BlackHole 16ch, so it's again off the default output but on a 16-channel device. Set
  # next to per-turn-64ch, it tells whether a tap loses an app for being off the default
  # output or for playing to a 64-channel device. The default goes back after the meeting.
  local them_dev="$out_dev" them_where="the default output"
  case "${MEETING_PLAYBACK:-}" in
    per-turn-64ch|per-turn-swap)
      if ! SwitchAudioSource -a -t output | grep -qx "BlackHole 64ch"; then
        record FAIL "$P BlackHole 64ch for the other side" "not among the outputs: $(SwitchAudioSource -a -t output | tr '\n' ',' )"
      elif [ "$MEETING_PLAYBACK" = per-turn-64ch ]; then
        them_dev="BlackHole 64ch"; them_where="not the default output, which stays $out_dev"
      elif SwitchAudioSource -t output -s "BlackHole 64ch" > /dev/null; then
        them_dev="$out_dev"; out_dev=$(SwitchAudioSource -c -t output)
        them_where="not the default output, which the test set to $out_dev"
      else
        record FAIL "$P default output set to BlackHole 64ch" "SwitchAudioSource failed; it stays $out_dev"
      fi ;;
  esac
  record INFO "$P voices" "Them: ${them_voice:-default} on $them_dev ($them_where, recorded as call audio); You: ${you_voice:-default} into BlackHole 2ch (the mic)"

  # per-turn-probe: does the app's tap hang other apps' audio players? sox now and then hangs
  # opening a virtual device, and on macOS 26 those hangs fell inside runs of the app's tap
  # rebuilds (once a second while it reads zeros and another process "plays"). A hung player
  # outputs nothing, which by itself keeps the app rebuilding, so the turns can't tell cause
  # from effect. hang_probe opens a player on the other side's device COUNT times, each with
  # a second of digital silence and a 6 s limit: once before the meeting (no tap), and once
  # with the meeting on before turn 1, when the test's recorders count as playing and the tap
  # reads zeros, so a macOS 26 build rebuilds once a second all through it. Both phases run
  # with the same two recorders open. Every open goes to meeting-probe.tsv (phase, try, start
  # and end in epoch ms, exit code); a try is hung if it was killed or took over 4 s.
  hang_probe() {  # hang_probe PHASE LABEL COUNT
    local silence="$RUNNER_TEMP/probe-silence.wav" k t0 t1 rc hung=0 times=""
    [ -s "$silence" ] || sox -q -n -r 48000 -c 2 -b 16 "$silence" trim 0 1
    for k in $(seq 1 "$3"); do
      t0=$(now_ms)
      with_timeout 6 sox -q "$silence" -t coreaudio "$them_dev" > /dev/null 2>&1; rc=$?
      t1=$(now_ms)
      printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$k" "$t0" "$t1" "$rc" >> "$OUT/meeting-probe.tsv"
      { [ "$rc" != 0 ] || [ $((t1 - t0)) -gt 4000 ]; } && hung=$((hung + 1))
      times="$times $((t1 - t0))"
      sleep 0.5
    done
    record INFO "$P player hang probe: $2" "$hung of $3 hung (killed, or over 4 s for 1 s of silence) on $them_dev; ms each:$times"
  }
  if [ "${MEETING_PLAYBACK:-}" = per-turn-probe ]; then
    : > "$OUT/meeting-probe.tsv"
    local probe_recs=() probe_dev
    for probe_dev in "$them_dev" "BlackHole 2ch"; do
      perl -e 'alarm shift; exec @ARGV' 120 sox -q -t coreaudio -c 2 "$probe_dev" -n 2> /dev/null &
      probe_recs+=($!)
    done
    sleep 2
    hang_probe before "before the meeting (no tap), with two recorders open" 20
    kill -TERM "${probe_recs[@]}" 2> /dev/null; sleep 1; kill -KILL "${probe_recs[@]}" 2> /dev/null
    wait "${probe_recs[@]}" 2> /dev/null
  fi

  # 2. Start with the shortcut. From 0.5.12 the app times one transcription pass after it's
  # turned on (its speed check, logged as "speed check: …") and a Mac that fails it shows
  # "too slow" instead of recording. A runner may fail it: record that, then mark the
  # check passed and start again, so the meeting still runs on the transcriber's fallbacks.
  local before t_start meeting="" hud="" speed_line="" attempt deadline log_lines limit
  for attempt in 1 2; do
    before=$(ls "$userdata/meeting-notes"/m-*.json 2>/dev/null | sort | tail -n 1)
    log_lines=$(wc -l < "$(app_log)" 2>/dev/null | tr -d ' '); log_lines=${log_lines:-0}
    t_start=$(now_ms)
    "$KEYS" chord alt+m
    sleep 1.5
    ui_dump "meeting-start-$attempt-hud"   # the HUD ("Starting meeting…", "Mac too slow") goes in seconds
    deadline=$(( t_start / 1000 + 25 ))
    while :; do   # at least once, however long the dump above took
      meeting=$(ls "$userdata/meeting-notes"/m-*.json 2>/dev/null | sort | tail -n 1)
      [ -n "$meeting" ] && [ "$meeting" != "$before" ] && python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get("status")=="recording" else 1)' "$meeting" 2>/dev/null && break
      meeting=""
      [ "$(date +%s)" -ge "$deadline" ] && break
      sleep 0.5
    done
    ui_dump "meeting-start-$attempt"
    # The backend's plan limit answers within 3 s of the start; at the limit the app shows
    # "Meeting limit reached" and discards the meeting. Every test run's meeting counts
    # toward the test account's limit, so say that plainly instead of waiting 20 minutes.
    limit=$(tail -n +"$((log_lines + 1))" "$(app_log)" 2>/dev/null | grep -a -m1 'plan limit reached')
    [ -z "$limit" ] && { sleep 4; limit=$(tail -n +"$((log_lines + 1))" "$(app_log)" 2>/dev/null | grep -a -m1 'plan limit reached'); }
    if [ -n "$limit" ]; then
      record FAIL "$P the test account has meetings left" "$(sed 's/^.*\] //' <<< "$limit" | cut -c1-120): the app discards every meeting until the plan's limit resets. Give the release-test account a plan with no meeting limit, then re-run"
      return 0
    fi
    hud=$(cat "$OUT/ui-meeting-start-$attempt-hud.txt" "$OUT/ui-meeting-start-$attempt.txt" 2>/dev/null | grep -v '^== window' | grep -iE 'meeting|record|limit|slow|download|start' | awk '!seen[$0]++' | head -n 4 | tr '\n' '|' | cut -c1-240)
    [ -n "$meeting" ] && break
    speed_line=$(grep -a 'speed check' "$(app_log)" 2>/dev/null | tail -n 1 | sed 's/.*speed check/speed check/' | cut -c1-120)
    [ "$attempt" = 2 ] && break
    if python3 -c 'import json,sys; sys.exit(0 if (json.load(open(sys.argv[1])).get("meetingNotesSpeed") or {}).get("status")=="too-slow" else 1)' "$config" 2>/dev/null; then
      if grep -qi 'too slow' <<< "$hud"; then record PASS "$P a Mac that failed the speed check says so instead of recording" "$speed_line; app showed: $hud"
      else record FAIL "$P a Mac that failed the speed check says so instead of recording" "$speed_line; no 'too slow' shown: ${hud:-nothing}"; fi
      quit_app || pkill -9 -x "$APP_PROCESS"
      python3 -c 'import json,sys; p=sys.argv[1]; c=json.load(open(p)); c["meetingNotesSpeed"]["status"]="ok"; json.dump(c, open(p, "w"))' "$config"
      LAUNCH_ENV=$beta_env launch
      sleep 12
      record INFO "$P speed check overridden" "meetingNotesSpeed set to ok and the app relaunched, so the meeting runs on the transcriber's own fallbacks"
    else
      # No refusal: the shortcut itself may have been missed. Say so and press it once more.
      record WARN "$P the shortcut's first press starts a meeting" "no recording meeting within 25 s (${speed_line:-no speed check logged}); app showed: ${hud:-nothing}. Pressing it again"
    fi
  done
  if [ -z "$meeting" ]; then
    record FAIL "$P starts with the shortcut (Option+M)" "no recording meeting within 25 s${speed_line:+ ($speed_line)}; app showed: ${hud:-nothing}"
    return 0
  fi
  # Timed by the meeting's own startedAt (when capture began), since the UI dumps above take
  # seconds of their own and the app rewrites the file on every save.
  MEETING_CHECKED=$meeting
  record PASS "$P starts with the shortcut (Option+M)" "$(basename "$meeting") recording after $(( $(python3 -c 'import json, sys; print(int(json.load(open(sys.argv[1])).get("startedAt") or 0))' "$meeting") - t_start )) ms${hud:+; prompt: $hud}"

  # 3. The conversation. Now and then sox hangs opening a virtual device and plays nothing
  # (as speak_to in lib.sh knows; in the meeting it hit about one turn a run, and with a 30 s
  # limit that turn was lost; on beta.4's macos-26 run it hung twice running on one turn).
  # play_turn gives each try the turn's length + 6 s and plays a hung turn up to twice more.
  # A "them" turn goes to the default output, so its replays use afplay (Audio Queue, not
  # sox's CoreAudio device open); a "you" turn has to name BlackHole 2ch, so sox again after
  # a second's pause. Every try (turn, start and end in epoch ms, speech ms, try, exit code)
  # goes to meeting-turns.tsv, so the check can say whether a turn missing from the
  # transcript is in the recording at all, and whose fault that is.
  play_turn() {  # play_turn TURN FILE DEVICE TENTHS
    local try t0 rc player
    for try in 1 2 3; do
      player=sox
      [ "$try" -gt 1 ] && [ "$3" = "$out_dev" ] && player=afplay
      t0=$(now_ms)
      if [ "$player" = afplay ]; then with_timeout $(( $4 / 10 + 6 )) afplay "$2"; rc=$?
      else with_timeout $(( $4 / 10 + 6 )) sox -q "$2" -t coreaudio "$3"; rc=$?; fi
      printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$t0" "$(now_ms)" $(( $4 * 100 )) "$try" "$rc" >> "$OUT/meeting-turns.tsv"
      [ "$rc" = 0 ] && return 0
      echo "$(date -u +%T) $player into $3 failed or hung (exit $rc, try $try): meeting turn $1" >> "$OUT/sox-retries.txt"
      [ "$player" = sox ] && sleep 1
    done
    return 1
  }
  sleep 2
  local i pids=()
  : > "$OUT/meeting-turns.tsv"
  # The test's own recording of each virtual device while it plays (BlackHole's input is a
  # loopback of its output), so the check can tell a turn the device never carried from one
  # the app's capture lost. Started before the first turn, stopped after the last with
  # SIGTERM (sox writes the header; SIGINT doesn't reach it, since a script's background job
  # starts with SIGINT ignored). The stop time goes in too: a recording shorter than the
  # time it ran lost samples, and the check won't use it. A recorder that hangs or fails just
  # leaves no reference.
  local refs=() ref_name ref_dev devwatch=""
  : > "$OUT/meeting-ref.tsv"; : > "$OUT/meeting-tracks.tsv"; : > "$OUT/meeting-devices.tsv"
  # Every audio device's sample rate and running state, polled every 100 ms (devwatch.swift),
  # so a lost turn can be lined up with a device renegotiating its rate.
  if [ -x "$RUNNER_TEMP/devwatch" ]; then
    perl -e 'alarm shift; exec @ARGV' 320 "$RUNNER_TEMP/devwatch" 300 > "$OUT/meeting-devices.tsv" 2> /dev/null &
    devwatch=$!
  fi
  for ref_name in system mic; do
    ref_dev="$them_dev"; [ "$ref_name" = mic ] && ref_dev="BlackHole 2ch"
    printf '%s\t%s\t%s\n' "$ref_name" "$OUT/meeting-ref-$ref_name.wav" "$(now_ms)" >> "$OUT/meeting-ref.tsv"
    # perl directly, not with_timeout: that is a shell function, so in the background $! would be
    # a subshell, and killing it left sox recording until the 300 s alarm. perl execs sox, so
    # $! is sox itself.
    perl -e 'alarm shift; exec @ARGV' 300 sox -q -t coreaudio -c 2 "$ref_dev" -r 16000 -c 1 -b 16 "$OUT/meeting-ref-$ref_name.wav" 2> /dev/null &
    refs+=($!)
  done
  sleep 1
  if [ "${MEETING_PLAYBACK:-}" = per-turn-probe ]; then
    sleep 2   # the tap has read zeros for a while, so a rebuilding build is rebuilding now
    hang_probe during "meeting on, before turn 1 (the tap reads zeros while the recorders play)" 20
  fi
  if [ "${MEETING_PLAYBACK:-per-turn}" = tracks ] || [ "${MEETING_PLAYBACK:-}" = tracks-noise ]; then
    # tracks-noise: the same, plus a constant noise floor (peak 12 of 32767, about -69 dBFS) so
    # neither player ever outputs exact digital zeros between turns, as a call app may not.
    # One player per side for the whole conversation, started together before turn 1: the
    # turns are laid into two WAVs (them, you) with the same timing as the per-turn loop.
    # Run against per-turn to see whether the app's system-audio tap misses audio from
    # processes that start after it (each per-turn player is a new process).
    local plan_in="$OUT/meeting-plan-in.tsv"; : > "$plan_in"
    for i in "${!files[@]}"; do
      printf '%s\t%s\t%s\t%s\t%s\n' "${whos[$i]}" "${files[$i]}" "$(speech_tenths "${files[$i]}")" \
        "$(python3 -c "print(int(float('${overlaps[$i]}') * 10))")" "${pauses[$i]}" >> "$plan_in"
    done
    local noise=0; [ "$MEETING_PLAYBACK" = tracks-noise ] && noise=12
    python3 - "$plan_in" "$RUNNER_TEMP" "$noise" > "$OUT/meeting-plan.tsv" <<'PY'
import array, os, subprocess, sys, tempfile, wave
R = 48000
def load(path):
    fd, tmp = tempfile.mkstemp(suffix=".wav"); os.close(fd)
    subprocess.run(["afconvert", "-f", "WAVE", "-d", f"LEI16@{R}", "-c", "1", path, tmp], check=True)
    with wave.open(tmp) as w:
        a = array.array("h", w.readframes(w.getnframes()))
    os.remove(tmp)
    return a
t, plan = 1.0, []
for i, line in enumerate(open(sys.argv[1]), 1):
    who, path, ln, ov, pa = line.rstrip("\n").split("\t")
    ln, ov, pa = int(ln) / 10, int(ov) / 10, float(pa)
    plan.append((i, who, path, t, ln))
    t += max(0.5, ln - ov) if ov > 0 else ln + 0.9   # as the loop: sox's own ~0.3 s, then 0.6 s
    t += pa
tracks = {"them": array.array("h"), "you": array.array("h")}
for i, who, path, start, ln in plan:
    a, off, tr = load(path), int(start * R), tracks[who]
    if len(tr) < off + len(a):
        tr.extend(array.array("h", bytes(2 * (off + len(a) - len(tr)))))
    tr[off:off + len(a)] = a
end = max(len(x) for x in tracks.values()) + R
noise = int(sys.argv[3]) if len(sys.argv) > 3 else 0
for who, tr in tracks.items():
    tr.extend(array.array("h", bytes(2 * (end - len(tr)))))
    if noise:   # a noise floor under everything, clamped, so no sample run is exact silence
        rnd = os.urandom(len(tr))
        for k in range(len(tr)):
            tr[k] = max(-32768, min(32767, tr[k] + rnd[k] % (2 * noise + 1) - noise))
    with wave.open(os.path.join(sys.argv[2], f"meeting-track-{who}.wav"), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(R); w.writeframes(tr.tobytes())
for i, who, path, start, ln in plan:
    print(f"{i}\t{who}\t{int(start * 1000)}\t{int(ln * 1000)}")
PY
    local track_len t_tracks t_end p_them p_you rc_them rc_you n who st ln rc
    track_len=$(speech_tenths "$RUNNER_TEMP/meeting-track-them.wav")
    t_tracks=$(now_ms)
    printf 'them\t%s\t%s\nyou\t%s\t%s\n' "$RUNNER_TEMP/meeting-track-them.wav" "$t_tracks" "$RUNNER_TEMP/meeting-track-you.wav" "$t_tracks" > "$OUT/meeting-tracks.tsv"
    with_timeout $(( track_len / 10 + 10 )) sox -q "$RUNNER_TEMP/meeting-track-them.wav" -t coreaudio "$out_dev" & p_them=$!
    with_timeout $(( track_len / 10 + 10 )) sox -q "$RUNNER_TEMP/meeting-track-you.wav" -t coreaudio "BlackHole 2ch" & p_you=$!
    wait "$p_them"; rc_them=$?
    wait "$p_you"; rc_you=$?
    t_end=$(now_ms)
    while IFS=$'\t' read -r n who st ln; do
      rc=$rc_them; [ "$who" = you ] && rc=$rc_you
      printf '%s\t%s\t%s\t%s\t1\t%s\n' "$n" $((t_tracks + st)) $((t_tracks + st + ln)) "$ln" "$rc" >> "$OUT/meeting-turns.tsv"
    done < "$OUT/meeting-plan.tsv"
    record INFO "$P playback" "tracks: one player per side for the whole conversation, started together (them exit $rc_them, you exit $rc_you; $(( (t_end - t_tracks) / 1000 )) s for a $(( track_len / 10 )) s track)"
  else
    record INFO "$P playback" "per-turn: a new player for each turn$([ "$them_dev" != "$out_dev" ] && echo "; the other side's to $them_dev")"
    for i in "${!files[@]}"; do
      local dev="BlackHole 2ch"; [ "${whos[$i]}" = them ] && dev="$them_dev"
      local len; len=$(speech_tenths "${files[$i]}")
      local ov; ov=$(python3 -c "print(int(float('${overlaps[$i]}') * 10))")
      if [ "$ov" -gt 0 ]; then
        # Overlap: the next turn starts before this one ends.
        play_turn $((i + 1)) "${files[$i]}" "$dev" "$len" &
        pids+=($!)
        sleep "$(python3 -c "print(max(0.5, ($len - $ov) / 10))")"
      else
        play_turn $((i + 1)) "${files[$i]}" "$dev" "$len"
        sleep 0.6
      fi
      local pa; pa=$(python3 -c "print(float('${pauses[$i]}'))")
      [ "$pa" != "0.0" ] && sleep "$pa"
    done
  fi
  [ "${#pids[@]}" -gt 0 ] && wait "${pids[@]}" 2> /dev/null
  sleep 2
  local t_ref_stop; t_ref_stop=$(now_ms)
  kill -TERM "${refs[@]}" $devwatch 2> /dev/null
  sleep 1
  kill -KILL "${refs[@]}" $devwatch 2> /dev/null
  wait "${refs[@]}" $devwatch 2> /dev/null
  awk -v t="$t_ref_stop" 'BEGIN { OFS = "\t" } { print $1, $2, $3, t }' "$OUT/meeting-ref.tsv" > "$OUT/meeting-ref.tsv.tmp" \
    && mv "$OUT/meeting-ref.tsv.tmp" "$OUT/meeting-ref.tsv"

  # The Meetings tab shows the progress after Stop.
  open -a "$APP"; sleep 2
  local tab; tab=$(press "Meetings" "Blip AI")
  record INFO "$P Meetings tab opened" "$(cut -c1-100 <<< "$tab")"

  # 4. Stop. If the meeting already ended on its own (the app stops one after minutes of
  # silence, 'auto-silence'), pressing the shortcut would start a second meeting instead,
  # so say so and don't press it.
  local t_stop; t_stop=$(now_ms)
  local still; still=$(python3 -c 'import json, sys; m = json.load(open(sys.argv[1])); print(m.get("status"), m.get("stopReason"))' "$meeting" 2>/dev/null)
  if [ "${still%% *}" = recording ]; then
    "$KEYS" chord alt+m
  else
    record FAIL "$P still recording when the test pressed Stop" "status ${still:-unreadable}: it ended before the test's Stop"
  fi
  sleep 0.7
  ui_dump meeting-stop
  [ "$out_dev" != "$out_before" ] && SwitchAudioSource -t output -s "$out_before" > /dev/null
  local stop_hud; stop_hud=$(grep -v '^== window' "$OUT/ui-meeting-stop.txt" 2>/dev/null | grep -iE 'meeting|transcrib|notes' | head -n 2 | tr '\n' '|')
  local wall_ms=$((t_stop - t_start))

  # Follow it to done. On a CPU-only runner every pass of the turbo model takes seconds
  # to tens of seconds, so allow 20 minutes.
  local seen_status="" seen_labels="" st="" t_transcribed="" t_notes="" t_done=""
  deadline=$(( $(date +%s) + 1200 ))
  local next_dump=0
  while [ "$(date +%s)" -lt "$deadline" ]; do
    st=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("status",""))' "$meeting" 2>/dev/null)
    case " $seen_status " in *" $st "*) ;; *) seen_status="$seen_status $st"; record INFO "$P status $st" "$(( ($(now_ms) - t_stop) / 1000 )) s after Stop" ;; esac
    [ "$st" = writing-notes ] && [ -z "$t_transcribed" ] && t_transcribed=$(now_ms)
    [ "$st" = done ] && { t_done=$(now_ms); break; }
    if [ "$(date +%s)" -ge "$next_dump" ] && [ "$st" != recording ]; then
      ui_dump meeting-progress "Blip AI" 2> /dev/null
      local lbl; lbl=$(grep -oE 'Transcribing…( about [0-9]+ min left)?|Writing notes…' "$OUT/ui-meeting-progress.txt" 2>/dev/null | sort -u | tr '\n' '|')
      [ -n "$lbl" ] && seen_labels="$seen_labels|$lbl"
      next_dump=$(( $(date +%s) + 4 ))
    fi
    sleep 1
  done
  cp "$OUT/ui-meeting-progress.txt" "$OUT/ui-meeting-progress-last.txt" 2> /dev/null
  if [ "$st" = done ]; then record PASS "$P reaches done" "$(( (t_done - t_stop) / 1000 )) s after Stop (statuses:$seen_status)"
  else record FAIL "$P reaches done" "still '$st' 20 min after Stop (statuses:$seen_status)"; fi

  # The progress text a person sees.
  if [ -n "$stop_hud" ]; then record PASS "$P 'Meeting saved' prompt on Stop" "$stop_hud"
  else record WARN "$P 'Meeting saved' prompt on Stop" "not read from the prompt window within 0.7 s"; fi
  local labels; labels=$(tr '|' '\n' <<< "$seen_labels" | grep . | sort -u | tr '\n' '|')
  local backlog; backlog=$(python3 -c 'import json,sys; print((json.load(open(sys.argv[1])).get("stats",{}).get("stt") or {}).get("maxBacklog",0))' "$meeting" 2>/dev/null)
  if grep -q 'min left' <<< "$labels"; then record PASS "$P 'Transcribing… about N min left' while there's a backlog" "$labels"
  elif grep -q 'transcribing' <<< "$seen_status"; then record FAIL "$P 'Transcribing… about N min left' while there's a backlog" "status was transcribing, the tab showed: ${labels:-nothing read} (max backlog $backlog)"
  else record INFO "$P 'Transcribing… about N min left' while there's a backlog" "no backlog left at Stop on this runner (max backlog $backlog), so there was nothing to show"; fi
  if grep -q 'Writing notes' <<< "$labels$stop_hud"; then record PASS "$P 'Writing notes…' after transcribing" "$labels"
  elif grep -q 'writing-notes' <<< "$seen_status"; then record WARN "$P 'Writing notes…' after transcribing" "status was writing-notes but the text wasn't read in time (checked every ~5 s)"
  else record INFO "$P 'Writing notes…' after transcribing" "no writing-notes status seen"; fi

  # 5. The saved meeting.
  cp "$meeting" "$OUT/meeting-$(basename "$meeting")" 2> /dev/null   # transcript of a scripted voice: nothing private
  python3 "$here/../meeting-check.py" "$meeting" "$script_json" --platform mac --wall-ms "$wall_ms" \
    --audio "${meeting%.json}.mp3" --turns "$OUT/meeting-turns.tsv" --ref "$OUT/meeting-ref.tsv" \
    --tracks "$OUT/meeting-tracks.tsv" --devices "$OUT/meeting-devices.tsv" \
    --probe "$OUT/meeting-probe.tsv" --tap-log "$OUT/app-stdout.log" --tap-log "$(app_log)" --timings "$OUT/meeting-timings.txt" > "$OUT/meeting-check.tsv" 2> "$OUT/meeting-check.err"
  local status check detail
  while IFS=$'\t' read -r status check detail; do [ -n "$status" ] && record "$status" "$check" "$detail"; done < "$OUT/meeting-check.tsv"
  [ -s "$OUT/meeting-check.err" ] && record FAIL "$P meeting check ran" "$(tail -n 2 "$OUT/meeting-check.err" | tr '\n' ' ' | cut -c1-200)"
  {
    echo "### Meeting notes timings (macOS $(sw_vers -productVersion), $(uname -m))"
    echo
    echo "| | |"; echo "|---|---|"
    echo "| Start key to stop key | $((wall_ms / 1000)) s |"
    echo "| Stop to transcribed | $( [ -n "$t_transcribed" ] && echo "$(( (t_transcribed - t_stop) / 1000 )) s" || echo '-') |"
    echo "| Stop to done (notes) | $( [ -n "$t_done" ] && echo "$(( (t_done - t_stop) / 1000 )) s" || echo '-') |"
    sed 's/^\(.*\)=\(.*\)$/| \1 | \2 |/' "$OUT/meeting-timings.txt" 2>/dev/null
  } > "$OUT/meeting-summary.md"
  [ -n "${GITHUB_STEP_SUMMARY:-}" ] && cat "$OUT/meeting-summary.md" >> "$GITHUB_STEP_SUMMARY"
  return 0
}
MEETING_STAGE_RAN=
MEETING_CHECKED=
meeting_stage
[ -n "$MEETING_STAGE_RAN" ] && show_meeting_log
