#!/bin/bash
# Prepares the runner to stand in for a person at a Mac:
#   • a microphone: BlackHole 2ch is the default input, and the test "speaks" into it
#     (speech from `say`, played into BlackHole 2ch with sox; see speak() in lib.sh).
#     The default output is BlackHole 16ch, so Blip's
#     mute-system-audio-while-dictating mutes that device and not the test's voice.
#   • a keyboard: tests/mac/keys.swift, which posts real Fn/Space/Esc key events.
#   • the Fn (globe) key set to "Do Nothing", as Blip's onboarding asks people to,
#     so macOS doesn't open the emoji picker or change input source on Fn.
#   • TextEdit opening a blank plain-text document, the target of the dictations.
set -uo pipefail
source "$(dirname "$0")/lib.sh"

record INFO "Runner" "$(sw_vers -productName) $(sw_vers -productVersion) ($(sw_vers -buildVersion)), $(uname -m)"

# --- keyboard tool (also reports this runner's own privacy state) -------------
if ! swiftc -O "$(dirname "$0")/keys.swift" -o "$KEYS" > "$OUT/swiftc.txt" 2>&1; then
  record FAIL "Build the key tool" "$(tail -n 3 "$OUT/swiftc.txt")"
  exit 0
fi
record INFO "Key tool permissions" "$("$KEYS" access)"
# The meeting test's audio device watcher (sample rate and running state of every device).
# Optional: without it the meeting test just doesn't print device changes.
swiftc -O "$(dirname "$0")/devwatch.swift" -o "$RUNNER_TEMP/devwatch" > "$OUT/swiftc-devwatch.txt" 2>&1 \
  || record INFO "Build the audio device watcher" "failed, so no device changes in the meeting check: $(tail -n 2 "$OUT/swiftc-devwatch.txt" | tr '\n' ' ' | cut -c1-200)"

# --- virtual microphone -------------------------------------------------------
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
# per-turn-64ch: the meeting's other side plays to BlackHole 64ch, an output that isn't the
# default, as a call app set to headphones would while the Mac's default stays elsewhere.
# per-turn-swap makes BlackHole 64ch the default for the meeting instead (see meeting.sh).
# (a string, not an array: under set -u an empty array is an error in macOS's bash 3.2)
extra_cask=""
case "${MEETING_PLAYBACK:-}" in per-turn-64ch|per-turn-swap) extra_cask=blackhole-64ch ;; esac
retry brew install --cask blackhole-2ch blackhole-16ch $extra_cask > "$OUT/brew-blackhole.txt" 2>&1 \
  || { tail -n 20 "$OUT/brew-blackhole.txt"; record FAIL "Install BlackHole (virtual audio)" "brew failed"; }
# Homebrew has no ready-made sox for Intel Macs any more: it built sox and its parts from
# source, cmake included, which took 34 of the job's minutes (2 Jan 2027). conda-forge has one.
conda_sox() {
  local mm="$RUNNER_TEMP/micromamba" tool
  curl -fsSL --max-time 120 -o "$mm" \
    https://github.com/mamba-org/micromamba-releases/releases/download/2.10.0-1/micromamba-osx-64 || return 1
  echo "0d6a447ffb45a422089b10da0ee284a975e3c511e8445d561ce527626c542324  $mm" | shasum -a 256 -c - || return 1
  chmod +x "$mm"
  MAMBA_ROOT_PREFIX="$RUNNER_TEMP/mamba" "$mm" create -y -q -p "$RUNNER_TEMP/sox" -c conda-forge \
    --override-channels sox=14.4.2 || return 1
  for tool in sox rec play soxi; do sudo ln -sf "$RUNNER_TEMP/sox/bin/$tool" "/usr/local/bin/$tool"; done
  sox --version
}
tools="switchaudio-osx sox"
if [ "$(uname -m)" = x86_64 ] && conda_sox > "$OUT/conda-sox.txt" 2>&1; then tools=switchaudio-osx; fi
retry brew install $tools > "$OUT/brew-tools.txt" 2>&1 \
  || { tail -n 20 "$OUT/brew-tools.txt"; record FAIL "Install SwitchAudioSource and sox" "brew failed"; }
# coreaudiod only loads new drivers when it starts.
sudo killall coreaudiod 2>/dev/null || true
wait_until 30 bash -c 'SwitchAudioSource -a -t input | grep -q "BlackHole 2ch"'
{ echo "inputs:"; SwitchAudioSource -a -t input; echo "outputs:"; SwitchAudioSource -a -t output; } > "$OUT/audio-devices.txt" 2>&1
cat "$OUT/audio-devices.txt"
SwitchAudioSource -t input -s "BlackHole 2ch" && SwitchAudioSource -t output -s "BlackHole 16ch"
record INFO "Audio devices" "input: $(SwitchAudioSource -c -t input), output: $(SwitchAudioSource -c -t output)"

# The loopback check below records with sox, which macOS charges to the runner's
# "responsible" process. GitHub's images grant that process the microphone, but not
# every image does (macOS 26 recorded pure silence); grant it the way we grant Blip.
responsible=$("$KEYS" responsible 2>&1)
mic_before=$("$KEYS" mic 2>&1)
if [ "$mic_before" != "authorized" ] && [ -x "$responsible" ]; then
  now=$(date +%s)
  sql="INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason,
      auth_version, csreq, policy_id, indirect_object_identifier_type, indirect_object_identifier,
      indirect_object_code_identity, flags, last_modified)
    VALUES ('kTCCServiceMicrophone', '$responsible', 1, 2, 4, 1, NULL, NULL, 0, 'UNUSED', NULL, 0, $now);"
  sudo sqlite3 "/Library/Application Support/com.apple.TCC/TCC.db" "$sql"
  sqlite3 "$HOME/Library/Application Support/com.apple.TCC/TCC.db" "$sql"
  sudo killall tccd 2>/dev/null || true
  killall tccd 2>/dev/null || true
  sleep 2
fi
record INFO "Runner's microphone access" "responsible process: $responsible; before: $mic_before, now: $("$KEYS" mic 2>&1)"

# The test drives TextEdit, System Events and Safari with AppleScript. The first such
# script raises an "allow automation" prompt that nobody can click, and the script
# waits on it forever, so grant the runner's process that permission up front (Blip
# gets its own grant in grant-permissions.sh).
if [ -x "$responsible" ]; then
  now=$(date +%s)
  for client in "$responsible" /usr/bin/osascript; do
    for target in com.apple.TextEdit com.apple.systemevents com.apple.Safari; do
      sqlite3 "$HOME/Library/Application Support/com.apple.TCC/TCC.db" "INSERT OR REPLACE INTO access
        (service, client, client_type, auth_value, auth_reason, auth_version, csreq, policy_id,
         indirect_object_identifier_type, indirect_object_identifier, indirect_object_code_identity,
         flags, last_modified)
        VALUES ('kTCCServiceAppleEvents', '$client', 1, 2, 4, 1, NULL, NULL, 0, '$target', NULL, 0, $now);"
    done
  done
  killall tccd 2>/dev/null || true
fi
if out=$(osa -e 'tell application "TextEdit" to count documents' 2>&1); then
  record PASS "Runner can script TextEdit" "AppleScript answered ($out documents)"
else
  record FAIL "Runner can script TextEdit" "AppleScript to TextEdit failed or hung: $(head -c 160 <<< "$out")"
fi
osa -e 'tell application "TextEdit" to quit saving no' > /dev/null 2>&1 || true

# Loopback check: what `say` plays into BlackHole 2ch must come back out of the default
# input. If this fails, a dictation failure later says nothing about the app.
phrase="Testing the virtual microphone."
render_speech "$phrase" 2> "$OUT/say.txt" || echo "say exited $?" >> "$OUT/say.txt"
with_timeout 20 rec -q -c 1 -r 16000 "$OUT/loopback.wav" trim 0 5 2> "$OUT/rec.txt" &
rec_pid=$!
sleep 1
speak "$phrase" 2>> "$OUT/say.txt" || echo "sox play exited $?" >> "$OUT/say.txt"
wait "$rec_pid"
rms=$(sox "$OUT/loopback.wav" -n stat 2>&1 | awk '/RMS +amplitude/ {print $3}')
if awk -v r="${rms:-0}" 'BEGIN { exit !(r > 0.003) }'; then
  record PASS "Virtual microphone carries speech" "RMS $rms"
else
  record FAIL "Virtual microphone carries speech" "RMS ${rms:-none}: the default input heard nothing. say: $(head -c 120 "$OUT/say.txt") rec: $(head -c 120 "$OUT/rec.txt")"
fi

# --- synthetic keys reach an event tap ---------------------------------------
"$KEYS" watch 4 > "$OUT/key-watch.txt" 2>&1 &
watch_pid=$!
wait_until 5 grep -q TAP_READY "$OUT/key-watch.txt"
"$KEYS" chord fn+space
wait "$watch_pid"
if grep -q 'code=63' "$OUT/key-watch.txt" && grep -q 'code=49' "$OUT/key-watch.txt"; then
  record PASS "Synthetic Fn+Space reaches an event tap" "$(grep -c '^event' "$OUT/key-watch.txt") events seen"
else
  record FAIL "Synthetic Fn+Space reaches an event tap" "$(head -c 200 "$OUT/key-watch.txt")"
fi

defaults write com.apple.HIToolbox AppleFnUsageType -int 0

# --- TextEdit -----------------------------------------------------------------
defaults write com.apple.TextEdit RichText -int 0
defaults write com.apple.TextEdit NSShowAppCentricOpenPanelInsteadOfUntitledFile -bool false
exit 0
