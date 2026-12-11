# Meeting notes (beta, 0.5.12 and later on Linux): a scripted two-person meeting, recorded and
# transcribed on this runner's processor. Sourced by run-app.sh after the dictation checks, while
# the test account is signed in; it uses lib.sh's and run-app.sh's helpers (launch_app, quit_app,
# ui_dump, chord, app_has). Mirrors tests/mac/meeting.sh and tests/windows/meeting.ps1:
#
#   1. Turns meeting notes on: meetingNotes.enabled and consentAt in the app's settings, what the
#      Meetings tab's Turn On saves (its consent dialog is a GTK message box AT-SPI can't press),
#      with the app's beta override when the test account isn't in the beta.
#   2. Presses the meeting shortcut (Super+Alt+M) before the speech model is there, as someone who
#      just turned it on does: the app says "Getting meeting notes ready", downloads the model its
#      Automatic setting picks for this processor (Base q5, or Small q5 with AVX2 and 6+ CPUs; a
#      runner has no GPU, so it runs on the AppImage's own CPU engines), then times one pass (its
#      speed check). Unlike the Mac and Windows tests, the app downloads it, not the test.
#   3. Starts a meeting with the shortcut and plays tests/meeting-script.json, voiced by the
#      workflow's macOS `voice` job: "Them" on the default output, whose monitor the app records
#      as the call (parec or pw-record), and "You" into the virtual mic (session.sh's "voice" sink,
#      whose monitor is the default input). A call app holds a playback stream open on the default
#      output for the whole call, so the test does too (see mt_hold_call).
#   4. Stops with the shortcut and follows the meeting to "done": transcript, then AI notes.
#   5. Checks the saved meeting (tests/meeting-check.py, with Linux settings) and which engine and
#      model transcribed it, and writes the timings to the job summary (report.sh).
# Runs only on the jobs whose matrix entry sets meeting: true (MEETING=1), and only on builds that
# have meeting notes: 0.5.12 and later, its prereleases included (version_at_least, lib.sh).
# shellcheck shell=bash disable=SC2154   # sourced: $here and the helpers come from run-app.sh

# --- helpers ---------------------------------------------------------------------------
mt_get() {  # mt_get FILE KEY[.SUB…] → that value of a JSON file: strings as they are, others as JSON, empty if none
  python3 -c '
import json, sys
v = json.load(open(sys.argv[1], encoding="utf-8"))
for k in sys.argv[2].split("."):
    v = v.get(k) if isinstance(v, dict) else None
print("" if v is None else v if isinstance(v, str) else json.dumps(v, separators=(",", ":")))
' "$1" "$2" 2> /dev/null
}
mt_log_lines() { local l; l=$(app_log); if [ -n "$l" ]; then wc -l < "$l" | tr -d ' '; else echo 0; fi; }
mt_log_since() { local l; l=$(app_log); [ -n "$l" ] && tail -n +"$(( $1 + 1 ))" "$l"; }
# The meeting speech models in DIR at their full size (blip-ai-linux models.js; the app downloads
# to NAME.part and renames it only once its sha256 matched).
mt_models_in() {
  local f size name
  while read -r f size name; do
    [ "$(stat -c %s "$1/$f" 2> /dev/null)" = "$size" ] && echo "${name//_/ }"
  done << 'MODELS'
ggml-base-q5_1.bin 59707625 Base_q5
ggml-small-q5_1.bin 190085487 Small_q5
ggml-large-v3-turbo-q5_0.bin 574041195 Large_Turbo_q5
MODELS
}
mt_vad_in() { [ "$(stat -c %s "$1/ggml-silero-v5.1.2.bin" 2> /dev/null)" = 885098 ]; }
mt_downloading() { find "$1" -maxdepth 1 -name '*.part' 2> /dev/null | grep -q .; }
mt_settled() { ! mt_downloading "$1"; }   # no download under way in DIR
mt_base_in() { mt_models_in "$1" | grep -qx 'Base q5' && mt_settled "$1"; }
mt_logged_since() { mt_log_since "$1" | grep -aq -- "$2"; }   # mt_logged_since MARK TEXT
mt_not_recording() { [ "$(mt_get "$1" status)" != recording ]; }
mt_cpu_variant() {  # the CPU engine the app should load here (stt-engine.js cpuVariantFor: fastest first)
  local flags want f ok
  flags=" $(grep -m1 '^flags' /proc/cpuinfo | cut -d: -f2) "
  for want in "avx2:avx2 fma f16c bmi2 avx" "avx:avx" "sse42:sse4_2"; do
    ok=1
    for f in ${want#*:}; do [[ "$flags" == *" $f "* ]] || ok=""; done
    [ -n "$ok" ] && { echo "${want%%:*}"; return; }
  done
  echo default
}
mt_turn_file() { echo "$SPEECH_DIR/meeting-$(printf '%s' "$1" | sha1sum | cut -c1-12).wav"; }   # as the voice job names them
mt_wav_ms() { python3 -c 'import sys, wave; w = wave.open(sys.argv[1]); print(int(w.getnframes() * 1000 / w.getframerate()))' "$1" 2> /dev/null || echo 0; }

# Does the default mic hear what plays on the default output? Windows' runner has one virtual
# cable that is both, so there the mic lines are copies of the call and must be marked as echoes
# (meeting-check.py's Windows-like checks). The Mac's mic is BlackHole 2ch, apart from the output,
# so each side is checked on its own channel (Mac-like). Here session.sh makes the default output
# a null sink, "speakers", and the default input a remap of another sink's monitor ("voice"), so
# the mic hears only what the test plays into "voice": Mac-like. Read from PulseAudio rather than
# assumed, so a change to session.sh's wiring changes the expectations with it.
mt_mic_wiring() {
  local info sink src master
  info=$(LC_ALL=C pactl info 2> /dev/null)
  sink=$(sed -n 's/^Default Sink: //p' <<< "$info")
  src=$(sed -n 's/^Default Source: //p' <<< "$info")
  master=$(LC_ALL=C pactl list sources 2> /dev/null | awk -v s="$src" \
    '$1 == "Name:" { n = $2 } n == s && $1 == "device.master_device" { gsub(/"/, "", $3); print $3; exit }')
  MIC_HEARS_CALL=no
  [ -n "$sink" ] && { [ "$src" = "$sink.monitor" ] || [ "$master" = "$sink.monitor" ]; } && MIC_HEARS_CALL=yes
  MIC_WIRING="default output ${sink:-?}, default mic ${src:-?}${master:+ (a remap of $master)}"
}

# The call's own playback stream. A call app (Meet, Zoom, Teams) keeps one open on its output for
# the whole call, and the app's call-audio capture relies on that: every 3 s it records the
# default output if anything plays there, else the one other output that has a stream
# (linux-audio-tap.js chooseSink, for a headset picked only in the call app). With nothing held on
# the default output, each "You" turn the test plays into the mic's sink looked like that, so the
# capture moved to the mic's sink and back every turn (restarting parec each time). A real mic is
# not a sink, so that is the harness's doing: hold a silent stream on the default output, as the
# call app would, from before the start key until after the stop key.
mt_hold_call() {
  pacat --playback --client-name="Test call" --stream-name="Call audio" --format=s16le --rate=48000 --channels=2 \
    /dev/zero > "$OUT/meeting-call-stream.log" 2>&1 < /dev/null &
  MT_CALL_PID=$!
}

# The app log's meeting lines, the transcript and the meeting's counters in the job log (redacted),
# so a failure can be read without the artifact. Runs after the stage however it ended.
mt_show_log() {
  local P="Meeting:" key last later dir
  for key in meetingNotesSpeed meetingNotesAutoModel; do
    record INFO "$P saved $key" "$(v=$(mt_get "$(app_config)" "$key"); echo "${v:-none}" | cut -c1-200)"
  done
  grep -a -E '\[Meeting[A-Za-z]*\]|speed check|model download' "$(app_log)" 2> /dev/null | tail -n 200 > "$OUT/meeting-log.txt"
  echo "::group::App log: meeting lines (last 80)"
  tail -n 80 "$OUT/meeting-log.txt" | redact
  echo "::endgroup::"
  dir="$(dirname "$(app_config)")/meeting-notes"
  last="${MEETING_CHECKED:-$(ls "$dir"/m-*.json 2> /dev/null | sort | tail -n 1)}"
  later=$(ls "$dir"/m-*.json 2> /dev/null | sort | awk -v m="$last" '$0 > m' | xargs -n1 basename 2> /dev/null | tr '\n' ' ')
  [ -n "$later" ] && record WARN "$P only one meeting in the test" "also started: $later"
  if [ -n "$last" ] && [ -f "$last" ]; then
    echo "::group::Transcript of $(basename "$last") (the test's scripted voices)"
    python3 "$here/../meeting-transcript.py" "$last" 2>&1 | tail -n 60
    echo "::endgroup::"
    echo "::group::Meeting JSON: stats, audio, capture, warnings"
    python3 -c '
import json, sys
m = json.load(open(sys.argv[1], encoding="utf-8"))
for k in ("stats", "audio", "capture", "warnings", "stopReason", "status", "sttModel", "notesModel", "notesError"):
    print(k + ": " + json.dumps(m.get(k), separators=(",", ":"))[:2000])
' "$last" 2>&1 | redact
    echo "::endgroup::"
  fi
  # The transcriber host and the capture tools inherit the app's stdio: whisper.cpp's and ggml's
  # own errors, and parec's, land in app-stderr.log.
  grep -a -n -i -B3 -E 'GGML_ASSERT|whisper_init|ggml_|parec|pw-record|pulse|abort|fatal|segfault|signal' \
    "$OUT/app-stderr.log" 2> /dev/null | tail -n 120 > "$OUT/meeting-stderr.txt"
  echo "::group::App stderr: transcriber and capture errors ($(wc -l < "$OUT/app-stderr.log" 2> /dev/null | tr -d ' ') lines in all)"
  redact < "$OUT/meeting-stderr.txt"
  echo "::endgroup::"
}

# --- the stage ------------------------------------------------------------------------------
meeting_stage() {
  local P="Meeting:"
  local script_json="$here/../meeting-script.json"
  if [ "${MEETING:-}" != 1 ]; then
    record INFO "$P meeting notes" "not tested on this job (the workflow runs the meeting stage on the jobs whose matrix entry has meeting: true)"
    return 0
  fi
  if ! version_at_least "${VERSION:-}" 0.5.12; then
    record SKIP "$P meeting notes" "${TAG:-this build} has no meeting notes on Linux (they come in 0.5.12)"
    return 0
  fi
  # The asar's header lists every packaged folder (release builds obfuscate main.js, so the
  # require('./meeting-notes') text isn't there to find).
  if ! app_has '"meeting-notes":{"files":'; then
    record FAIL "$P meeting notes are in the build" "$( [ -n "${APP_ASAR:-}" ] && echo "app.asar of ${TAG:-this build} has no meeting-notes folder, though 0.5.12 and later should" || echo "app.asar couldn't be extracted from the AppImage to look")"
    return 0
  fi
  MEETING_STAGE_RAN=1
  local config userdata notes_dir models_dir
  config=$(app_config)
  userdata=$(dirname "$config")
  notes_dir="$userdata/meeting-notes"
  models_dir="$userdata/models"

  # Beta access: the account's beta flag, or a test build's baked-in build-flags.json.
  local beta_line baked
  beta_line=$(grep -a 'beta access' "$(app_log)" 2> /dev/null | tail -n 1 | sed 's/.*\] //' | cut -c1-120)
  baked=$(grep -a 'TEST BUILD: beta features baked in' "$(app_log)" 2> /dev/null | tail -n 1 | sed 's/.*TEST BUILD/TEST BUILD/' | cut -c1-120)
  record INFO "$P beta access" "${beta_line:-not logged}${baked:+; $baked}"

  # 1. Turn it on. The app reads its settings at launch to arm the shortcut: quit and relaunch.
  quit_app || pkill -9 -x "$APP_PROCESS"
  sleep 1
  python3 - "$config" << 'PY'
import json, sys, time
path = sys.argv[1]
cfg = json.load(open(path, encoding="utf-8"))
mn = cfg.get("meetingNotes") or {}
mn.update(enabled=True, consentAt=int(time.time() * 1000))
cfg["meetingNotes"] = mn
json.dump(cfg, open(path, "w", encoding="utf-8"))
PY
  record INFO "$P turned on" "meetingNotes.enabled and consentAt set in the app's settings, as its Turn On does"
  local beta_env="" ready
  launch_app; sleep 12
  if ! app_running; then record FAIL "$P app runs with meeting notes on" "the app exited: $(tail -n 2 "$OUT/app-stderr.log" | tr '\n' ' ' | cut -c1-200)"; return 0; fi
  ready=$(grep -a 'ready (beta access' "$(app_log)" 2> /dev/null | tail -n 1 | sed 's/.*ready/ready/' | cut -c1-80)
  if ! grep -q 'beta access: true' <<< "$ready" && ! grep -q 'meeting_notes' <<< "$baked"; then
    # Neither the test account nor this build is in the beta. Beta users run this same code, so
    # turn the beta on with the app's own override (BLIP_BETA_FEATURES) and say so. A build with
    # meeting_notes baked in must not need it: that fails below instead.
    quit_app || pkill -9 -x "$APP_PROCESS"
    beta_env=BLIP_BETA_FEATURES=meeting_notes
    LAUNCH_ENV=$beta_env launch_app; sleep 12
    if ! app_running; then record FAIL "$P app runs with meeting notes on" "the app exited: $(tail -n 2 "$OUT/app-stderr.log" | tr '\n' ' ' | cut -c1-200)"; return 0; fi
    record INFO "$P beta access" "from BLIP_BETA_FEATURES=meeting_notes: the test account isn't in the beta and this build has none baked in"
    ready=$(grep -a 'ready (beta access' "$(app_log)" 2> /dev/null | tail -n 1 | sed 's/.*ready/ready/' | cut -c1-80)
  fi
  if grep -q 'beta access: true, enabled: true' <<< "$ready"; then record PASS "$P turned on, with beta access" "$ready"
  else record FAIL "$P turned on, with beta access" "app logged: ${ready:-nothing}; without the beta (account flag, a test build's beta_features or BLIP_BETA_FEATURES) the shortcut does nothing"; return 0; fi

  # 2. The speech model. Automatic (the default) picks it for this processor: Small q5 on AVX2
  # with 6+ logical CPUs, else Base q5 (meeting-notes/index.js autoModelId; os.cpus() counts what
  # /proc/cpuinfo lists). A standard runner has 4 vCPUs, so Base.
  local cpus variant_want model_want
  cpus=$(grep -c '^processor' /proc/cpuinfo)
  variant_want=$(mt_cpu_variant)
  model_want="Base q5"; [ "$variant_want" = avx2 ] && [ "$cpus" -ge 6 ] && model_want="Small q5"
  local mark t_press prep_hud="" t_ready="" failed="" got="" deadline pressed=""
  mark=$(mt_log_lines)
  t_press=$(now_ms)
  got=$(mt_models_in "$models_dir" | paste -sd, -)
  if [ -n "$got" ] && mt_vad_in "$models_dir"; then
    record INFO "$P speech model" "already in place ($got), so the shortcut isn't pressed to fetch it"   # it would start a meeting
  else
    chord super+alt+m; pressed=1
    sleep 1.5
    ui_dump meeting-prepare-hud
  fi
  [ -n "$pressed" ] && prep_hud=$(grep -v '^== window' "$OUT/ui-meeting-prepare-hud.txt" 2> /dev/null | grep -iE 'meeting|download|ready' | awk '!seen[$0]++' | head -n 3 | tr '\n' '|' | cut -c1-200)
  deadline=$(( $(date +%s) + 600 ))
  while [ "$(date +%s)" -lt "$deadline" ]; do
    got=$(mt_models_in "$models_dir" | paste -sd, -)
    if [ -n "$got" ] && mt_vad_in "$models_dir" && ! mt_downloading "$models_dir"; then t_ready=$(now_ms); break; fi
    failed=$(mt_log_since "$mark" | grep -a -m1 'model download failed' | sed 's/.*model download failed/model download failed/' | cut -c1-200)
    [ -n "$failed" ] && break
    sleep 1
  done
  if [ -z "$pressed" ]; then :
  elif grep -qi 'getting meeting notes ready' <<< "$prep_hud"; then
    record PASS "$P the shortcut before the model is there says it's getting ready" "$prep_hud"
  else
    record INFO "$P the shortcut before the model is there says it's getting ready" "not read from the prompt within 1.5 s (it shows for 2.4 s): ${prep_hud:-nothing}"
  fi
  if [ -z "$t_ready" ]; then
    record FAIL "$P speech model downloaded" "${failed:-not in place 10 min after the shortcut}; models folder: $(ls -l "$models_dir" 2> /dev/null | awk 'NR > 1 { print $NF, $5 }' | paste -sd, - | cut -c1-200)"
    return 0
  fi
  record PASS "$P speech model downloaded" "$got and Silero VAD, $(( (t_ready - t_press) / 1000 )) s after the shortcut"
  if [ "$got" = "$model_want" ]; then
    record PASS "$P Automatic picks the model for this processor" "$got for $cpus logical CPUs, best CPU engine $variant_want"
  else
    record FAIL "$P Automatic picks the model for this processor" "downloaded $got; for $cpus logical CPUs and the $variant_want engine it should be $model_want"
  fi
  # The app times one pass once the model is there (its speed check). Linux records whatever it
  # says (a slow computer still records; its transcript finishes after the call), but a meeting
  # started now would compete with it, so wait for it.
  local speed=""
  wait_until 180 mt_logged_since "$mark" 'speed check'
  speed=$(mt_log_since "$mark" | grep -a 'speed check' | tail -n 1 | sed 's/.*speed check/speed check/' | cut -c1-160)
  record INFO "$P speed check" "${speed:-none logged within 3 min of the download}"
  if grep -q 'switching meeting notes to base' <<< "$speed"; then
    # Small was too slow here: Automatic drops to Base and fetches it.
    wait_until 600 mt_base_in "$models_dir"
    record INFO "$P Automatic dropped to Base after the speed check" "models now: $(mt_models_in "$models_dir" | paste -sd, -)"
    sleep 20
  fi

  # 3a. The voices: the workflow's voice job spoke each turn with macOS's `say`, Them as Samantha
  # and You as Daniel (tests/mac/meeting.sh's voices); without them (a local run), espeak-ng.
  local n=0 who text overlap pause file fallback=""
  local -a files=() whos=() overlaps=() pauses=() lens=()
  while IFS=$'\t' read -r who text overlap pause; do
    n=$((n + 1))
    file=$(mt_turn_file "$text")
    if [ ! -s "$file" ] && command -v espeak-ng > /dev/null; then
      mkdir -p "$SPEECH_DIR"
      espeak-ng -s 150 -v "$( [ "$who" = them ] && echo en-us+f3 || echo en-us+m3)" -w "$file" "$text" < /dev/null 2> /dev/null
      fallback="$fallback $n"
    fi
    files+=("$file"); whos+=("$who"); overlaps+=("$overlap"); pauses+=("$pause"); lens+=("$(mt_wav_ms "$file")")
  done < <(python3 -c '
import json, sys
for t in json.load(open(sys.argv[1], encoding="utf-8"))["turns"]:
    print("\t".join([t["who"], t["text"], str(t.get("overlap_with_next", 0)), str(t.get("pause_after", 0))]))
' "$script_json")
  [ -n "$fallback" ] && record INFO "$P voices" "espeak-ng for turn(s)$fallback (the voice job's recordings were missing)"
  mt_mic_wiring
  record INFO "$P sound wiring" "$MIC_WIRING. Them plays on the default output (recorded as call audio), You into the voice sink (the mic). The mic $( [ "$MIC_HEARS_CALL" = yes ] && echo "hears the default output, so the check expects Windows-like echoes" || echo "doesn't hear the default output, so the check expects each side on its own channel, as on the Mac")"

  # 3b. Start with the shortcut: a new meeting file with status "recording" within 25 s.
  mt_hold_call
  sleep 1
  local attempt before t_start meeting="" hud="" limit
  for attempt in 1 2; do
    before=$(ls "$notes_dir"/m-*.json 2> /dev/null | sort | tail -n 1)
    mark=$(mt_log_lines)
    t_start=$(now_ms)
    chord super+alt+m
    sleep 1.5
    ui_dump "meeting-start-$attempt-hud"   # "Starting meeting…", "Meeting started" go in seconds
    deadline=$(( t_start / 1000 + 25 ))
    while :; do   # at least once, however long the dump above took
      meeting=$(ls "$notes_dir"/m-*.json 2> /dev/null | sort | tail -n 1)
      [ -n "$meeting" ] && [ "$meeting" != "$before" ] && [ "$(mt_get "$meeting" status)" = recording ] && break
      meeting=""
      [ "$(date +%s)" -ge "$deadline" ] && break
      sleep 0.5
    done
    ui_dump "meeting-start-$attempt"
    # The backend's plan limit answers within 3 s of the start; at the limit the app shows "Meeting
    # limit reached" and discards the meeting. Every run's meeting counts toward the test
    # account's limit, so say that plainly instead of waiting for a transcript.
    limit=$(mt_log_since "$mark" | grep -a -m1 'plan limit reached')
    [ -z "$limit" ] && { sleep 4; limit=$(mt_log_since "$mark" | grep -a -m1 'plan limit reached'); }
    if [ -n "$limit" ]; then
      kill "$MT_CALL_PID" 2> /dev/null
      record FAIL "$P the test account has meetings left" "$(sed 's/^.*\] //' <<< "$limit" | cut -c1-120): the app discards every meeting until the plan's limit resets. Give the release-test account a plan with no meeting limit, then re-run"
      return 0
    fi
    hud=$(cat "$OUT/ui-meeting-start-$attempt-hud.txt" "$OUT/ui-meeting-start-$attempt.txt" 2> /dev/null | grep -v '^== window' | grep -iE 'meeting|record|limit|download|start' | awk '!seen[$0]++' | head -n 4 | tr '\n' '|' | cut -c1-240)
    [ -n "$meeting" ] && break
    [ "$attempt" = 2 ] && break
    if grep -qi 'getting meeting notes ready' <<< "$hud" || mt_downloading "$models_dir"; then
      # The model it wants isn't there (yet): let the download finish, then press again.
      wait_until 600 mt_settled "$models_dir"
      sleep 20
      record WARN "$P the shortcut's first press starts a meeting" "the app was still getting the model ready ($hud); pressed again once its download finished"
    else
      record WARN "$P the shortcut's first press starts a meeting" "no recording meeting within 25 s; app showed: ${hud:-nothing}. Pressing it again"
    fi
  done
  if [ -z "$meeting" ]; then
    kill "$MT_CALL_PID" 2> /dev/null
    record FAIL "$P starts with the shortcut (Super+Alt+M)" "no recording meeting within 25 s; app showed: ${hud:-nothing}; app logged: $(mt_log_since "$mark" | grep -a -E '\[Meeting' | tail -n 2 | sed 's/^.*\] \[/[/' | paste -sd' ' | cut -c1-200)"
    return 0
  fi
  # Timed by the meeting's own startedAt: the UI dumps above take seconds of their own.
  MEETING_CHECKED=$meeting
  local started_at; started_at=$(mt_get "$meeting" startedAt)
  record PASS "$P starts with the shortcut (Super+Alt+M)" "$(basename "$meeting") recording$( [ -n "$started_at" ] && echo " after $(( started_at - t_start )) ms")${hud:+; prompt: $hud}"

  # 3c. The conversation. Each try of each turn (turn, start and end in epoch ms, speech ms, try,
  # exit code) goes to meeting-turns.tsv, for the check's per-turn report.
  mt_play_turn() {  # mt_play_turn TURN FILE SINK SPEECH_MS (SINK empty: the default output)
    local try t0 rc
    for try in 1 2; do
      t0=$(now_ms)
      with_timeout $(( $4 / 1000 + 6 )) paplay ${3:+--device="$3"} "$2"; rc=$?
      printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$t0" "$(now_ms)" "$4" "$try" "$rc" >> "$OUT/meeting-turns.tsv"
      [ "$rc" = 0 ] && return 0
      echo "$(date -u +%T) paplay to ${3:-the default output} failed or hung (exit $rc, try $try): meeting turn $1" >> "$OUT/meeting-play-retries.txt"
    done
    return 1
  }
  sleep 2
  : > "$OUT/meeting-turns.tsv"
  local i sink ov_ms pa pids=()
  for i in "${!files[@]}"; do
    sink=""; [ "${whos[$i]}" = you ] && sink=voice
    ov_ms=$(python3 -c "print(int(float('${overlaps[$i]}') * 1000))")
    if [ "$ov_ms" -gt 0 ]; then
      # Overlap: the next turn starts this long before this one ends.
      mt_play_turn $((i + 1)) "${files[$i]}" "$sink" "${lens[$i]}" &
      pids+=($!)
      sleep "$(python3 -c "print(max(0.5, (${lens[$i]} - $ov_ms) / 1000))")"
    else
      mt_play_turn $((i + 1)) "${files[$i]}" "$sink" "${lens[$i]}"
      sleep 0.6
    fi
    pa=$(python3 -c "print(float('${pauses[$i]}'))")
    [ "$pa" != "0.0" ] && sleep "$pa"
  done
  [ "${#pids[@]}" -gt 0 ] && wait "${pids[@]}" 2> /dev/null
  sleep 2

  # 4. Stop. If the meeting already ended on its own (auto-stop after a silence), the shortcut
  # would start a second one instead, so say so and don't press it.
  local t_stop still stop_hud wall_ms
  t_stop=$(now_ms)
  still=$(mt_get "$meeting" status)
  if [ "$still" = recording ]; then
    chord super+alt+m
  else
    record FAIL "$P still recording when the test pressed Stop" "status ${still:-unreadable}, stopReason $(mt_get "$meeting" stopReason): it ended before the test's Stop"
  fi
  sleep 0.7
  ui_dump meeting-stop
  stop_hud=$(grep -v '^== window' "$OUT/ui-meeting-stop.txt" 2> /dev/null | grep -iE 'meeting saved|writing notes|transcrib' | awk '!seen[$0]++' | head -n 2 | tr '\n' '|')
  wall_ms=$((t_stop - t_start))
  if [ "$still" = recording ]; then
    if wait_until 10 mt_not_recording "$meeting"; then
      record PASS "$P stops with the shortcut" "status $(mt_get "$meeting" status) within 10 s"
    else
      record FAIL "$P stops with the shortcut" "still recording 10 s after Super+Alt+M; pressing it again"
      chord super+alt+m; sleep 2
    fi
  fi
  kill "$MT_CALL_PID" 2> /dev/null; wait "$MT_CALL_PID" 2> /dev/null

  # Follow it to done. On the AVX2 engine Base keeps up with the call, so little is left at Stop;
  # on a slower engine every part waits its turn (about 1.5 min a part with npm's generic build).
  # 25 minutes, as on Windows: well past what any working engine needs for this 1-minute meeting.
  local seen_status="" seen_labels="" st="" t_transcribed="" t_done="" next_dump=0 lbl
  deadline=$(( $(date +%s) + 1500 ))
  while [ "$(date +%s)" -lt "$deadline" ]; do
    st=$(mt_get "$meeting" status)
    case " $seen_status " in *" $st "*) ;; *) seen_status="$seen_status $st"; record INFO "$P status $st" "$(( ($(now_ms) - t_stop) / 1000 )) s after Stop" ;; esac
    [ "$st" = writing-notes ] && [ -z "$t_transcribed" ] && t_transcribed=$(now_ms)
    [ "$st" = "done" ] && { t_done=$(now_ms); [ -z "$t_transcribed" ] && t_transcribed=$t_done; break; }
    case "$st" in error|interrupted) break ;; esac
    if [ "$(date +%s)" -ge "$next_dump" ] && [ "$st" != recording ]; then
      # What the Meetings tab says meanwhile (the app opened it when the model was missing).
      ui_dump meeting-progress
      lbl=$(grep -oE 'Finishing the transcript( \([0-9]+ parts? left\))?…|Transcribing…|Writing notes…' "$OUT/ui-meeting-progress.txt" 2> /dev/null | sort -u | tr '\n' '|')
      [ -n "$lbl" ] && seen_labels="$seen_labels|$lbl"
      next_dump=$(( $(date +%s) + 4 ))
    fi
    sleep 1
  done
  if [ "$st" = "done" ]; then record PASS "$P reaches done" "$(( (t_done - t_stop) / 1000 )) s after Stop (statuses:$seen_status)"
  else record FAIL "$P reaches done" "'$st' $(( ($(now_ms) - t_stop) / 1000 )) s after Stop (statuses:$seen_status; cap 25 min)"; fi

  # The progress a person sees. Linux's tab says "Finishing the transcript (N parts left)…" on
  # the note and "Transcribing…" in the list, then "Writing notes…"; the stop prompt says
  # "Meeting saved" with "Writing notes…" under it.
  local labels
  labels=$(tr '|' '\n' <<< "$seen_labels" | grep . | sort -u | tr '\n' '|')
  if grep -qi 'meeting saved' <<< "$stop_hud"; then record PASS "$P 'Meeting saved' prompt on Stop" "$stop_hud"
  else record WARN "$P 'Meeting saved' prompt on Stop" "not read from the prompt within 0.7 s (it shows for 2.4 s): ${stop_hud:-nothing}"; fi
  if grep -qE 'Finishing the transcript|Transcribing' <<< "$labels"; then record PASS "$P the Meetings tab shows the transcript catching up" "$labels"
  elif grep -q transcribing <<< "$seen_status"; then record INFO "$P the Meetings tab shows the transcript catching up" "status was transcribing; the tab showed: ${labels:-nothing read} (read every ~5 s; on a fast engine that part takes seconds)"
  else record INFO "$P the Meetings tab shows the transcript catching up" "no transcribing status seen"; fi
  if grep -q 'Writing notes' <<< "$labels$stop_hud"; then record PASS "$P 'Writing notes…' after transcribing" "${labels:-$stop_hud}"
  elif grep -q writing-notes <<< "$seen_status"; then record WARN "$P 'Writing notes…' after transcribing" "status was writing-notes but the text wasn't read in time (checked every ~5 s)"
  else record INFO "$P 'Writing notes…' after transcribing" "no writing-notes status seen"; fi

  # Which engine transcribed it: the AppImage's own CPU build for this processor
  # (whisper-engines/linux-x64-<variant>), not npm's generic one, which has no SIMD at all and
  # takes ~20x as long (blip-ai-linux docs/meeting-notes/linux.md).
  local engine_line engine
  engine_line=$(grep -a 'engine ready in' "$(app_log)" 2> /dev/null | tail -n 1 | sed 's/^.*engine ready/engine ready/' | cut -c1-120)
  engine=$(grep -oE 'variant [a-z0-9-]+' <<< "$engine_line" | cut -d' ' -f2)
  if [ "$variant_want" = default ]; then
    record INFO "$P transcribes on the CPU engine for this processor" "this processor has no SSE4.2, so npm's build: ${engine_line:-nothing logged}"
  elif [ "$engine" = "$variant_want" ]; then
    record PASS "$P transcribes on the CPU engine for this processor" "$engine_line (AppImage's whisper-engines/linux-x64-$variant_want)"
  else
    record FAIL "$P transcribes on the CPU engine for this processor" "${engine_line:-no 'engine ready' logged}; this processor runs the $variant_want build, so the AppImage's whisper-engines/linux-x64-$variant_want wasn't used"
  fi
  # Where the call audio came from, and whether it stayed there (see mt_hold_call).
  local via moves
  via=$(grep -a 'call audio via' "$(app_log)" 2> /dev/null | tail -n 1 | sed 's/^.*call audio via/call audio via/' | cut -c1-120)
  moves=$(mt_log_since "$mark" | grep -a -c 'call audio moving to')
  record INFO "$P call audio" "${via:-no 'call audio via' line logged}"
  if [ "${moves:-0}" -gt 0 ]; then
    record WARN "$P call audio stays on the call's output" "it moved $moves time(s) though the call's stream stayed on the default output: $(mt_log_since "$mark" | grep -a 'call audio moving to' | head -n 2 | sed 's/^.*call audio moving/moving/' | paste -sd' ' | cut -c1-200)"
  fi

  # 5. The saved meeting (the test's scripted voices: nothing private in it or its recording).
  local mp3="${meeting%.json}.mp3"
  cp "$meeting" "$OUT/meeting-$(basename "$meeting")" 2> /dev/null
  cp "$mp3" "$OUT/meeting-$(basename "$mp3")" 2> /dev/null
  python3 "$here/../meeting-check.py" "$meeting" "$script_json" --platform linux --mic-hears-call "$MIC_HEARS_CALL" \
    --wall-ms "$wall_ms" --audio "$mp3" --turns "$OUT/meeting-turns.tsv" --timings "$OUT/meeting-timings.txt" \
    > "$OUT/meeting-check.tsv" 2> "$OUT/meeting-check.err"
  local status check detail
  while IFS=$'\t' read -r status check detail; do [ -n "$status" ] && record "$status" "$check" "$detail"; done < "$OUT/meeting-check.tsv"
  [ -s "$OUT/meeting-check.err" ] && record FAIL "$P meeting check ran" "$(tail -n 2 "$OUT/meeting-check.err" | tr '\n' ' ' | cut -c1-200)"
  local to_tr="-" to_done="-"
  [ -n "$t_transcribed" ] && to_tr="$(( (t_transcribed - t_stop) / 1000 )) s"
  [ -n "$t_done" ] && to_done="$(( (t_done - t_stop) / 1000 )) s"
  record INFO "$P Stop to transcript" "$to_tr (the writing-notes status; $(( wall_ms / 1000 )) s from the start key to the stop key)"
  record INFO "$P Stop to notes" "$to_done"
  {
    echo "### Meeting notes timings ($(distro), ${SESSION}${DESKTOP:+ $DESKTOP}, $cpus CPUs)"
    echo
    echo "| | |"; echo "|---|---|"
    echo "| Speech model | $got on the ${engine:-unknown} engine (${speed:-no speed check}) |"
    echo "| Start key to stop key | $(( wall_ms / 1000 )) s |"
    echo "| Stop to transcribed | $to_tr |"
    echo "| Stop to done (notes) | $to_done |"
    # meeting-check.py's timings; Linux records fewer than the Mac, so leave out the empty ones.
    grep -E '^[a-z_]+=.+$' "$OUT/meeting-timings.txt" 2> /dev/null | sed 's/^\([^=]*\)=\(.*\)$/| \1 | \2 |/'
  } > "$OUT/meeting-summary.md"
  return 0
}

MEETING_STAGE_RAN=
MEETING_CHECKED=
MT_CALL_PID=
meeting_stage
[ -n "$MT_CALL_PID" ] && kill "$MT_CALL_PID" 2> /dev/null
if [ -n "$MEETING_STAGE_RAN" ]; then
  mt_show_log
  # run-app.sh goes on to end this session with the running app: have the app running, and give
  # that step the app's current access token, which the app refreshed if the meeting took long
  # (the sign-in's own expires an hour after it, and a refresh keeps the same session).
  app_running || { launch_app; sleep 12; }
  mt_token=$(mt_get "$(app_config)" authToken)
  # shellcheck disable=SC2034   # run-app.sh's sign-in token, used by its section 5
  [ -n "$mt_token" ] && access=$mt_token
  unset mt_token
fi
