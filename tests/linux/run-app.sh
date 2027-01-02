#!/bin/bash
# Runs the installed AppImage the way a new user does and checks what they'd see:
#   1. first launch, signed out: the app starts, stays up and shows onboarding; it registers
#      the blipai:// link handler and the blip-ai command, and checks for updates
#   2. sign-in through the blipai://auth link, opened with xdg-open as a browser would
#   3. relaunch signed in: home window, key listener running (X11: X11KeyServer;
#      Wayland: the app reading /dev/input)
#   4. dictation into the text box: push-to-talk (hold Ctrl+Super), hands-free
#      (Ctrl+Super+Space), filler words, Esc to cancel, Paste last transcript (Shift+Alt+Z),
#      a failed transcription kept as a Missed item with Save audio and Retry, history
#   4g. meeting notes (beta, 0.5.12 and later; meeting.sh): on the jobs whose matrix entry sets
#      meeting: true, a scripted two-person meeting started and stopped with Super+Alt+M,
#      followed to its transcript and AI notes, and checked by tests/meeting-check.py
#   5. the session ends while the app runs (with the 0.5.10 notices where the build has them)
#   6. quit: the app, its key listener and its AppImage mount go away; relaunching with the
#      ended session asks to sign in
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/lib.sh"
source "$here/../languages/picker.sh"
source "$here/../languages/account-flag.sh"
[ -n "$DESKTOP" ] && source "$here/onboarding.sh"
touch "$OUT/.started"
# The report runs outside a distro container, so leave the app's log (redacted there) and
# the text box's event log in the shared folder, however this script ends.
keep_logs() {
  local l; l=$(app_log)
  [ -n "$l" ] && cp "$l" "$OUT/main.log"
  [ -f "$TARGET_FILE.events" ] && cp "$TARGET_FILE.events" "$OUT/target-box-events.txt"
}
trap keep_logs EXIT

SUPABASE_URL="${SUPABASE_URL:-https://hqwmccawtepvundsgnil.supabase.co}"   # public, from auth.js
SUPABASE_KEY="${SUPABASE_KEY:-sb_publishable_TCu8hwzGitgxmzCu2rYHiA_6r3MImeD}"
app_has() { [ -n "${APP_ASAR:-}" ] && grep -qaF -- "$1" "$APP_ASAR"; }
signed_in() {
  local c; c=$(app_config)
  [ -n "$c" ] && python3 -c 'import json, sys; sys.exit(0 if json.load(open(sys.argv[1])).get("authToken") else 1)' "$c"
}
key_server_pids() {  # pids running the app's X11KeyServer. app.asar holds it packed, so
  # Electron runs a copy from a temp file with another name: compare the binary itself
  # (size, then md5sum: Fedora's and Arch's images have no cmp).
  local p size sum
  if [ -n "${KEY_SERVER:-}" ]; then size=$(stat -c %s "$KEY_SERVER"); sum=$(md5sum < "$KEY_SERVER"); fi
  for p in $(pgrep -u "$(id -u)"); do
    if [ -n "${KEY_SERVER:-}" ]; then
      [ "$(stat -L -c %s "/proc/$p/exe" 2> /dev/null)" = "$size" ] && [ "$(md5sum < "/proc/$p/exe" 2> /dev/null)" = "$sum" ] && echo "$p"
    else tr '\0' ' ' < "/proc/$p/cmdline" 2> /dev/null | grep -q X11KeyServer && echo "$p"; fi
  done
}
key_listener() {  # prints how the app listens for the hotkey, or nothing
  local pid; pid=$(app_main_pid)
  if [ "$SESSION" = wayland ]; then
    # Started through `sg input`, the app's /proc entries can be root's to read.
    local n; n=$( (ls -l /proc/$pid/fd 2> /dev/null || sudo -n ls -l /proc/$pid/fd 2> /dev/null) | grep -c '/dev/input/event')
    [ "$n" -gt 0 ] && echo "the app has $n input devices open (evdev)"
  else
    local k; k=$(key_server_pids | head -n 1)
    [ -n "$k" ] && echo "X11KeyServer running (pid $k: $(readlink /proc/$k/exe 2> /dev/null))"
  fi
}
mount_holders() {  # "; held by PID COMM (its working directory / an open file …)": what keeps the AppImage mounted
  local m p how f
  for m in $(mount | grep -o '/tmp/.mount_Blip[^ ]*'); do
    for p in /proc/[0-9]*; do
      how=""
      case "$(readlink "$p/cwd" 2> /dev/null)" in "$m"|"$m"/*) how="its working directory is in the mount" ;; esac
      case "$(readlink "$p/exe" 2> /dev/null)" in "$m"/*) how="${how:+$how, }it runs from the mount" ;; esac
      f=$(ls -l "$p/fd" 2> /dev/null | awk '{print $NF}' | grep -m1 -F "$m")
      [ -n "$f" ] && how="${how:+$how, }it has ${f#$m} open"
      [ -n "$how" ] && printf '; held by %s %s (%s)' "${p#/proc/}" "$(cat "$p/comm" 2> /dev/null)" "$how"
    done
  done
}
appimage_mounts() { mount 2>/dev/null | grep -c '/tmp/.mount_Blip' ; }
newest_record() {  # "<status> <timestamp> <text>" of the newest history item
  python3 -c '
import json, sys
h = json.load(open(sys.argv[1])).get("transcriptionHistory") or []
r = h[0] if h else {}
print(r.get("status") or "ok", r.get("timestamp") or 0, (r.get("text") or "").replace("\n", " "))
' "$(app_config)" 2>/dev/null
}
ptt() {  # ptt "phrase": hold Ctrl+Super, speak, release
  key down ctrl; key down super; sleep 0.6
  [ -n "${1:-}" ] && speak "$1"
  sleep 0.8; key up super; key up ctrl
  RELEASED_AT=$(date +%s%3N)
}
render_speech "The quick brown fox jumps over the lazy dog near the river bank." \
  "Please send the quarterly report to the whole team before Friday afternoon." \
  "Um, so I think we should, uh, move the meeting to next week." \
  "This sentence should never be typed." "Remember to water the plants on Saturday morning."
[ -s "$OUT/speech-fallback.txt" ] && record INFO "Test voice" "espeak-ng (the voice job's recordings were missing)"

# --- 1. First launch, signed out ---------------------------------------------------
if ! launch_app && ! grep -qiE 'sandbox|setuid' "$OUT/app-stderr.log"; then   # (a sandbox exit is its own check below)
  record FAIL "Launches" "no $APP_PROCESS process after 40 s: $(tail -n 3 "$OUT/app-stderr.log" | tr '\n' ' ' | cut -c1-250)"
fi
sleep 15
if ! app_running && grep -qiE 'sandbox|setuid' "$OUT/app-stderr.log"; then
  # What a person sees when Chromium's sandbox can't start (e.g. Ubuntu 24.04's AppArmor
  # limits on user namespaces): the app exits at once. Note it, and go on with --no-sandbox.
  userns=$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null || echo n/a)
  record FAIL "Starts without extra flags" "exits at once on $(distro): Chromium's sandbox can't start (apparmor_restrict_unprivileged_userns=$userns; Ubuntu's default is 1 since 23.10): $(grep -m1 -iE 'sandbox|setuid' "$OUT/app-stderr.log" | sed 's/^\[[^]]*\] *//' | cut -c1-160). A user must run it with --no-sandbox or lift that limit"
  # Go on as on a machine where it starts. Lifting the limit (rather than --no-sandbox) keeps
  # the rest honest: the desktop entry the blipai:// link starts has no extra flags either.
  if [ "$userns" = 1 ] && sudo -n sysctl -q -w kernel.apparmor_restrict_unprivileged_userns=0 2> /dev/null; then
    record INFO "Rest of the test" "runs with kernel.apparmor_restrict_unprivileged_userns=0 (sudo sysctl), so the app and its blipai:// link handler start"
  else
    echo "export APP_EXTRA_ARGS=--no-sandbox" >> "$SESSION_ENV"; export APP_EXTRA_ARGS=--no-sandbox
    record INFO "Rest of the test" "runs the app with --no-sandbox (the AppArmor limit couldn't be lifted); the blipai:// link handler still starts it without"
  fi
  launch_app; sleep 15
fi
screenshot first-launch
if app_running; then record PASS "Starts and stays up (15 s)" "on $(distro), ${SESSION}"
else record FAIL "Starts and stays up (15 s)" "exited: $(tail -n 3 "$OUT/app-stderr.log" | tr '\n' ' ' | cut -c1-250)"; exit 0; fi
if [ "$SESSION" = x11 ] && [ -n "${KEY_SERVER:-}" ]; then
  # The app's X11 hotkey helper on its own: it runs until stopped when it can start.
  glibc=$(getconf GNU_LIBC_VERSION 2> /dev/null)
  needs=$(grep -aoE 'GLIBC_2\.[0-9]+' "$KEY_SERVER" | sort -Vu | tail -n 1)
  timeout 3 "$KEY_SERVER" > /dev/null 2> "$OUT/x11keyserver.txt"; rc=$?
  if [ "$rc" = 124 ]; then record PASS "X11 hotkey helper (keyspy X11KeyServer) runs here" "$glibc; the helper needs ${needs:-?}"
  else
    KEY_SERVER_ERROR="exits with code $rc on $(distro) ($glibc; the helper needs ${needs:-?}): $(head -c 200 "$OUT/x11keyserver.txt" | tr '\n' ' ')"
    record FAIL "X11 hotkey helper (keyspy X11KeyServer) runs here" "$KEY_SERVER_ERROR. Push-to-talk and hands-free can't work in an X11 session on this distro"
  fi
fi
# The window was up within 15 s in most runs; once (Debian 12, X11) none had shown, though
# the app was running. Wait up to 45 s and say how long it took.
shown_at=""; started=$(date +%s)
for i in $(seq 1 15); do
  windows=$(app_windows)
  grep -qi welcome <<< "$windows" && { shown_at=$(( $(date +%s) - started + 15 )); break; }
  sleep 2
done
if [ -n "$shown_at" ]; then record PASS "Shows onboarding on first launch" "windows: $windows (up within ${shown_at} s of launch)"
else screenshot first-launch-late; hang_snapshot first-launch; record FAIL "Shows onboarding on first launch" "no window ${windows:+other than $windows }45 s after launch, though the app is running"; fi
ui_dump onboarding
record INFO "Onboarding text" "$(grep -v '^== window' "$OUT/ui-onboarding.txt" | awk 'NF' | head -n 12 | paste -sd'|' | cut -c1-300)"

handler=$(xdg-mime query default x-scheme-handler/blipai 2>/dev/null)
exec_line=$(grep -m1 '^Exec=' "$HOME/.local/share/applications/${handler:-blip-ai.desktop}" 2>/dev/null)
if [ -n "$handler" ] && grep -qF "$APPIMAGE_PATH" <<< "$exec_line"; then record PASS "Registers the blipai:// link handler" "$handler: $exec_line"
else record FAIL "Registers the blipai:// link handler" "handler: ${handler:-none}; ${exec_line:-no desktop entry}"; fi
shim=$(readlink "$APP_DIR/blip-ai" 2>/dev/null)
[ "$shim" = "$APPIMAGE_PATH" ] && record PASS "Installs the blip-ai command" "$APP_DIR/blip-ai → $shim" \
  || record WARN "Installs the blip-ai command" "$APP_DIR/blip-ai → ${shim:-missing} (the website's compositor keybindings use it)"

update_seen() { grep -qaE "Found version|is not available|Error: " "$(app_log)" 2> /dev/null; }
wait_until 30 update_seen
update_line=$(grep -m1 -aE "Found version|is not available|Error: " "$(app_log)" 2>/dev/null)
if [ -z "$update_line" ]; then record FAIL "Update check on launch" "no update check in main.log 45 s after launch"
elif [ "$TAG" = "${LATEST_TAG:-}" ] && grep -q "is not available" <<< "$update_line"; then record PASS "Update check on launch" "up to date: $(sed 's/.*\] //' <<< "$update_line" | cut -c1-160)"
elif [ "$TAG" = "${LATEST_TAG:-}" ]; then record FAIL "Update check on launch" "$(cut -c1-200 <<< "$update_line")"
else record INFO "Update check on launch" "$(sed 's/.*\] //' <<< "$update_line" | cut -c1-200)"; fi

# --- 2. Sign in ---------------------------------------------------------------------
if [ -z "${BLIP_TEST_EMAIL:-}" ] || [ -z "${BLIP_TEST_PASSWORD:-}" ]; then
  record SKIP "Sign in and dictation" "add the BLIP_TEST_EMAIL and BLIP_TEST_PASSWORD secrets to test them"
  quit_app && record PASS "Quits" "" || record FAIL "Quits" "still running 20 s after SIGTERM: ${QUIT_LEFT:-?}"
  exit 0
fi
session=$(curl -sS --max-time 30 -X POST "$SUPABASE_URL/auth/v1/token?grant_type=password" \
  -H "apikey: $SUPABASE_KEY" -H 'Content-Type: application/json' \
  -d "$(jq -n --arg e "$BLIP_TEST_EMAIL" --arg p "$BLIP_TEST_PASSWORD" '{email: $e, password: $p}')")
access=$(jq -r '.access_token // empty' <<< "$session")
refresh=$(jq -r '.refresh_token // empty' <<< "$session")
if [ -z "$access" ]; then
  record FAIL "Test account signs in (Supabase)" "$(jq -r '.error_description // .msg // .error // "no token"' <<< "$session")"
  quit_app; exit 0
fi
echo "::add-mask::$access"; echo "::add-mask::$refresh"
record PASS "Test account signs in (Supabase)" "password grant returned a session"
touch "$OUT/.signed-in"   # from here on, screenshots stay private (lib.sh)
# Browsers hand the link to the desktop: Chrome runs xdg-open; Firefox and GNOME use GIO.
# Outside GNOME/KDE/Xfce (Openbox, Sway, Hyprland, i3), xdg-open runs in its "generic"
# mode, which reads the handler's Exec= line itself.
link="blipai://auth?token=$access&refresh_token=$refresh"
xdg-open "$link" > "$OUT/xdg-open.log" 2>&1 &
if wait_until 30 signed_in; then
  record PASS "Signs in through the blipai://auth link (xdg-open, as Chrome opens it)" "token saved by the app"
else
  why=$(grep -v '^$' "$OUT/xdg-open.log" | head -n 2 | paste -sd' ' | cut -c1-160)
  record FAIL "Signs in through the blipai://auth link (xdg-open, as Chrome opens it)" "the app never got the link; xdg-open ($(xdg-open --version 2>/dev/null | head -n 1), ${XDG_CURRENT_DESKTOP:-no desktop} → generic mode): ${why}. The app writes Exec=\"<path>\" %U (quoted) and this xdg-open runs a program named with the quotes; GNOME, KDE and Firefox aren't affected"
  gio open "$link" > "$OUT/gio-open.log" 2>&1 &
  if wait_until 30 signed_in; then record PASS "Signs in through the blipai://auth link (gio open, as GNOME and Firefox open it)" "token saved by the app"
  else record FAIL "Signs in through the blipai://auth link (gio open, as GNOME and Firefox open it)" "no token saved within 30 s: $(head -n 2 "$OUT/gio-open.log" | paste -sd' ' | cut -c1-150)"; fi
fi
sleep 3
ui_dump signed-in
# GNOME and KDE: the rest of the onboarding, including the desktop's paste permission dialog.
if [ -n "$DESKTOP" ] && signed_in; then
  onboarding_walk
  start_portal_watch
fi

# --- 3. Relaunch signed in ------------------------------------------------------------
# The sign-in link started a second instance that hands the link to the running app and
# exits (about 1 s since 0.5.10's fix). Quit only once it has: an app quitting while a
# launch is still handing off gives that launch the app (Chromium's single-instance lock
# does that by design), which no person clicking a link and then quitting would hit.
link_launch_gone() { ! pgrep -u "$(id -u)" -f -- "$APP_PROCESS.*blipai://" > /dev/null; }
link_start=$(date +%s)
if wait_until 20 link_launch_gone; then
  record INFO "The sign-in link's launch exits" "after $(( $(date +%s) - link_start )) s or less"
else
  hang_snapshot link-launch
  record FAIL "The sign-in link's launch exits" "still running 20 s after the link was handled: $(pgrep -u "$(id -u)" -af -- "$APP_PROCESS.*blipai://" | cut -c1-120 | sed -E 's/(token|refresh_token)=[^& ]*/\1=<redacted>/g' | head -n 2 | paste -sd' ')"
  pkill -9 -u "$(id -u)" -f -- "$APP_PROCESS.*blipai://" 2> /dev/null
fi
mounts_before=$(appimage_mounts)
quit_app && record PASS "Quits after onboarding" "" || { record FAIL "Quits after onboarding" "still running 20 s after SIGTERM: ${QUIT_LEFT:-?}"; pkill -9 -x "$APP_PROCESS"; }
sleep 2
picker_in_build && picker_settings forget   # the checks below are for someone on English
launch_app; sleep 15
has_window() { [ -n "$(app_windows)" ]; }
app_running && ! has_window && wait_until 30 has_window   # up within 15 s in most runs
screenshot relaunch-signed-in
windows=$(app_windows)
if app_running && [ -n "$windows" ]; then record PASS "Relaunches signed in" "windows: $windows"
elif app_running; then
  # Running with no window (Ubuntu 24.04, once): the later checks can't pass, so say why here.
  hang_snapshot relaunch
  record FAIL "Relaunches signed in" "running, but no window 45 s after launch; the app logged: $(tail -n 2 "$OUT/app-stderr.log" | tr '\n' ' ' | cut -c1-160)"
else record FAIL "Relaunches signed in" "the app exited: $(grep -v Fontconfig "$OUT/app-stderr.log" | tail -n 2 | tr '\n' ' ' | cut -c1-160)"; exit 0; fi
ui_dump home
source "$here/languages.sh"
if [ "${CHECKS:-}" = languages ]; then   # only this stage (the workflow's `checks` input)
  languages_stage keep
  curl -sS --max-time 30 -o /dev/null -X POST "$SUPABASE_URL/auth/v1/logout?scope=local" \
    -H "apikey: $SUPABASE_KEY" -H "Authorization: Bearer $access" || true
  quit_app && record PASS "Quits" "" || record FAIL "Quits" "still running 20 s after SIGTERM: ${QUIT_LEFT:-?}"
  exit 0
fi

# --- 4. Dictation -------------------------------------------------------------------
# 4a. Push-to-talk.
phrase="The quick brown fox jumps over the lazy dog near the river bank."
focus_target
ptt "$phrase"
text=$(wait_text 30)
if judge "Push-to-talk (hold Ctrl+Super) types into the focused app" "$phrase" "$text"; then
  # The box writes its file when text arrives; xdotool/keys.py return right after the release.
  written=$(stat -c %.3Y "$TARGET_FILE" | tr -d .)
  record INFO "Push-to-talk: keys released → text in the box" "$(( written - RELEASED_AT )) ms"
fi
screenshot push-to-talk
if [ -n "$DESKTOP" ] && [ -n "$(printf '%s' "$text" | tr -d '[:space:]')" ]; then
  # GNOME and KDE paste with Ctrl+V, which terminals read as ^V; the dictation stays on the
  # clipboard so a user can press Ctrl+Shift+V there (blip-ai-linux #27). The app used to put
  # the old clipboard back 500 ms after the paste, so wait past that, then ask the text box.
  sleep 1.5
  rm -f "$TARGET_FILE.clip"; touch "$TARGET_FILE.clipreq"
  wait_until 5 test -e "$TARGET_FILE.clip"
  clip=$(cat "$TARGET_FILE.clip" 2> /dev/null)
  if [ ! -e "$TARGET_FILE.clip" ]; then
    record HARNESS "The dictation stays on the clipboard (for Ctrl+Shift+V in a terminal)" "the test text box didn't answer with the clipboard in 5 s"
  elif [ -n "$(printf '%s' "$clip" | tr -d '[:space:]')" ] && [ "$(printf '%s' "$clip" | tr -s '[:space:]' ' ' | sed 's/ *$//')" = "$(printf '%s' "$text" | tr -s '[:space:]' ' ' | sed 's/ *$//')" ]; then
    record PASS "The dictation stays on the clipboard (for Ctrl+Shift+V in a terminal)" "2 s after the paste: \"$(cut -c1-80 <<< "$clip")\""
  else
    record FAIL "The dictation stays on the clipboard (for Ctrl+Shift+V in a terminal)" "2 s after the paste the clipboard holds \"$(cut -c1-80 <<< "$clip")\", not the dictation, so a terminal user can't paste it"
  fi
fi
# The key listener starts a while after sign-in (not within 35 s of the relaunch in run 4,
# yet push-to-talk worked), so look for it once the first dictation has run.
kl=""
for i in $(seq 1 10); do kl=$(key_listener); [ -n "$kl" ] && break; sleep 0.5; done
if [ -n "$kl" ]; then
  record PASS "Key listener running" "$kl"
else
  said=$(grep -aiE 'key listener|push-to-talk|keyspy|evdev|/dev/input' "$OUT/app-stderr.log" | tail -n 3 | paste -sd' ' | cut -c1-220)
  record FAIL "Key listener running" "$( [ "$SESSION" = wayland ] && echo "no /dev/input device open: push-to-talk can't work (is the user in the input group?)" || echo "X11KeyServer not running: push-to-talk can't work${KEY_SERVER_ERROR:+ (it $KEY_SERVER_ERROR)}"); the app said: ${said:-nothing}"
fi

# 4b. Hands-free.
phrase="Please send the quarterly report to the whole team before Friday afternoon."
focus_target
chord ctrl+super+space; sleep 0.8; speak "$phrase"; sleep 0.8; chord ctrl+super+space
judge "Hands-free (Ctrl+Super+Space to start and stop)" "$phrase" "$(wait_text 30)"

# 4c. Filler words.
focus_target
ptt "Um, so I think we should, uh, move the meeting to next week."
last_text=$(wait_text 30)
judge "Dictation with filler words" "I think we should move the meeting to next week" "$last_text"
if [ -n "$last_text" ]; then
  if grep -qiwE 'um|uh' <<< "$last_text"; then record FAIL "Filler words left out" "typed: \"$last_text\""
  else record PASS "Filler words left out" "no um/uh in \"$(cut -c1-120 <<< "$last_text")\""; fi
fi

# 4d. Esc cancels a hands-free dictation.
focus_target
chord ctrl+super+space; sleep 0.8; speak "This sentence should never be typed."
key tap escape
sleep 10
if target_has_text; then record FAIL "Esc cancels a hands-free dictation" "typed: \"$(target_text | cut -c1-120)\""
else record PASS "Esc cancels a hands-free dictation" "nothing typed in 10 s"; fi
sleep 2

# 4e. Paste last transcript.
focus_target
chord shift+alt+z
pasted=$(wait_text 15)
if [ -z "$last_text" ]; then record SKIP "Paste last transcript (Shift+Alt+Z)" "no earlier dictation to paste"
else judge "Paste last transcript (Shift+Alt+Z)" "$last_text" "$pasted" 90; fi

# 4e2. Sway: the same into an X11 app, which reaches the app's typing through XWayland. Many
# apps still run that way (Electron apps without Wayland on, Steam, Java, Wine).
if [ "$SESSION" = wayland ] && [ -z "$DESKTOP" ] && [ -n "$last_text" ]; then
  x11_box="$TARGET_FILE.x11"
  env GDK_BACKEND=x11 setsid "$PY" "$here/target.py" "$x11_box" "Blip Test Target X11" > "$OUT/target-x11.log" 2>&1 < /dev/null &
  if wait_until 20 bash -c "swaymsg -t get_tree | grep -q '\"Blip Test Target X11\"'"; then
    sleep 1; swaymsg '[title="^Blip Test Target X11$"] focus' > /dev/null 2>&1; sleep 0.8
    chord shift+alt+z
    x11_text=""
    for i in $(seq 1 30); do
      [ -n "$(tr -d '[:space:]' < "$x11_box" 2> /dev/null)" ] && { sleep 2; x11_text=$(cat "$x11_box"); break; }
      sleep 0.5
    done
    TARGET_FILE="$x11_box" judge "Paste last transcript into an X11 app (XWayland)" "$last_text" "$x11_text" 90 \
      || touch "$OUT/.xwayland-typing-broken"   # wtype's keys don't reach X11 windows as typed here
  else
    record SKIP "Paste last transcript into an X11 app (XWayland)" "the X11 text box didn't come up: $(head -c 200 "$OUT/target-x11.log")"
  fi
  pkill -f "Blip Test Target X11" 2> /dev/null
  [ -f "$x11_box.events" ] && cp "$x11_box.events" "$OUT/target-x11-box-events.txt"
fi

# 4e3. Dictating in several languages on Auto-detect (languages.sh).
languages_stage

record SKIP "Dictates after the speakers or default mic change" "tested on Mac; this runner has one virtual sound card"
record SKIP "First dictation after waking from sleep" "a runner can't sleep and wake; check by hand"
record SKIP "Real Bluetooth or USB mic plugged in or out" "no such hardware on a runner"

# 4f. Failed transcription: a "Missed" item with Save audio and Retry.
if app_has 'data-missed-action'; then
  ips=$( (getent ahosts proxy.tryblipai.com; getent ahosts api.groq.com) | awk '{print $1}' | sort -u | xargs)
  for ip in $ips; do
    case "$ip" in *:*) sudo ip6tables -I OUTPUT -d "$ip" -j REJECT 2>> "$OUT/iptables.log" ;; *) sudo iptables -I OUTPUT -d "$ip" -j REJECT 2>> "$OUT/iptables.log" ;; esac
  done
  # Check the block holds before blaming the app (on Arch the transcription went through).
  if curl -sS -m 8 -o /dev/null https://api.groq.com/ 2> /dev/null || curl -sS -m 8 -o /dev/null https://proxy.tryblipai.com/ 2> /dev/null; then
    blocked=""
    record SKIP "Failed transcription is kept as a Missed item" "the test couldn't block the transcription servers here (curl still reaches them; iptables: $(head -c 160 "$OUT/iptables.log" 2> /dev/null | tr '\n' ' ')$(sudo iptables -V 2>&1 | head -n 1))"
  else
    blocked=1
    record INFO "Transcription servers blocked" "proxy.tryblipai.com and api.groq.com ($ips); curl can't reach them"
  fi
  phrase="Remember to water the plants on Saturday morning."
  [ -n "$blocked" ] && {
  focus_target
  ptt "$phrase"
  missed_ts=""
  deadline=$(( $(date +%s) + 60 ))
  while [ "$(date +%s)" -lt "$deadline" ]; do
    read -r st ts _ <<< "$(newest_record)"
    [ "$st" = missed ] && { missed_ts="$ts"; break; }
    sleep 1
  done
  ui_dump missed-error
  }
  for ip in $ips; do
    case "$ip" in *:*) sudo ip6tables -D OUTPUT -d "$ip" -j REJECT 2>/dev/null ;; *) sudo iptables -D OUTPUT -d "$ip" -j REJECT 2>/dev/null ;; esac
  done
  if [ -z "$blocked" ]; then :
  elif [ -n "$missed_ts" ]; then
    record PASS "Failed transcription is kept as a Missed item" "overlay: $(grep -v '^== window' "$OUT/ui-missed-error.txt" | grep -iE 'fail|couldn|error|missed|saved' | head -n 1 | cut -c1-100)"
    setsid "$APPIMAGE_PATH" ${APP_EXTRA_ARGS:-} > /dev/null 2>&1 < /dev/null &   # opening the app again brings its window up
    sleep 4
    touch "$OUT/.before-save"
    pressed=$(press "Save audio")
    sleep 2
    saved_to="$HOME/Documents/BlipAI-saved-by-test.wav"; mkdir -p "$HOME/Documents"
    # GTK's save dialog, titled "Save audio": a person types where to save in its name
    # box and presses Enter. (The app is an X11 client in both sessions, directly or
    # through XWayland, so xdotool reaches it; AT-SPI doesn't see GTK's dialog here.)
    dialog=""
    # The desktop's file chooser: the portal's own window (GNOME 46, KDE), or since GNOME 47
    # the portal hands it to Nautilus (Fedora 42's GNOME 48), which takes a while to start.
    if [ -n "$DESKTOP" ] && wait_until 40 bash -c "'$PY' '$here/atspi.py' windows 'portal|nautilus' | grep -q 'Save audio'"; then
      # GNOME and KDE: Electron asks the desktop's file chooser portal; its dialog is the
      # desktop's own (GTK 4 or Qt), which AT-SPI reaches: type the path, press Save.
      # Press Save with the name it suggests, as most people do, and take where it went
      # from the portal's answer. (Typing a path over AT-SPI didn't take in KDE's Qt dialog:
      # it saved under the suggested name, run 43420941538.)
      dialog="desktop's file chooser: $(with_timeout 40 "$PY" "$here/atspi.py" press 'portal|nautilus' Save "Save audio" 2>&1)"
      sleep 3
      chosen=$("$PY" - "$OUT/portal-dbus.log" "$(stat -c %Y "$OUT/.before-save")" << 'PY'
import re, sys
text = open(sys.argv[1], errors="replace").read()
since = float(sys.argv[2])
uri = ""
for block in re.split(r"\n(?=signal |method call |method return |error )", text):
    t = re.search(r"time=([\d.]+)", block)
    if t and float(t.group(1)) >= since and "member=Response" in block:
        m = re.search(r'string "file://([^"]+)"', block)
        if m:
            uri = m.group(1)
print(uri)
PY
)
      [ -n "$chosen" ] && saved_to="$chosen" && dialog="$dialog; the portal says it saved to $chosen"
    elif [ -z "$DESKTOP" ] && [ "$SESSION" = wayland ] && wait_until 10 bash -c "swaymsg -t get_tree | grep -q '\"Save audio\"'"; then
      # Under Sway, xdotool's keys don't reach XWayland windows; focus it with Sway and
      # type with wtype (one run, so its virtual keyboard stays; the pause lets it settle).
      # Whose dialog is it: the app's own GTK one (XWayland) or a desktop portal's?
      primer=()
      owner=$(swaymsg -t get_tree | python3 -c '
import json, sys
def walk(n):
    if n.get("name") == "Save audio":
        wp = n.get("window_properties") or {}
        print(n.get("shell"), n.get("app_id") or wp.get("class"), "focused" if n.get("focused") else "")
    for c in n.get("nodes", []) + n.get("floating_nodes", []): walk(c)
walk(json.load(sys.stdin))' 2> /dev/null | head -n 1)
      swaymsg '[title="^Save audio$"] focus' > /dev/null 2>&1; sleep 0.6
      read -r dx dy dw dh <<< "$(swaymsg -t get_tree | python3 -c '
import json, sys
def walk(n):
    if n.get("name") == "Save audio":
        r = n.get("rect") or {}
        print(r.get("x", 0), r.get("y", 0), r.get("width", 0), r.get("height", 0))
    for c in n.get("nodes", []) + n.get("floating_nodes", []): walk(c)
walk(json.load(sys.stdin))' 2> /dev/null | head -n 1)"
      if [ -f "$OUT/.xwayland-typing-broken" ]; then
        # wtype's keys reach X11 windows as other keys here (Arch's Sway: the path arrived as
        # "1234516576581930-45=…" and Return as Escape), and headless Sway has no pointer to
        # click Save with. A person types with a real keyboard, so this check can't say
        # anything about the app here; "Paste last transcript into an X11 app" covers the
        # app's own typing. Close the dialog (Escape arrives as Escape) and move on.
        wtype -k Escape; sleep 1
        dialog="skip: wtype can't type into X11 windows on this Sway"
      else
        # Type the path with wtype (one run, so its virtual keyboard stays; the pause lets it
        # settle), then Return. (The test's /dev/input keyboard doesn't reach windows: headless
        # Sway reads no input devices; and with no pointer, a click on Save doesn't arrive.)
        # An XWayland dialog gets the app's own Hyper_L primer first (blip-ai-linux #25): with
        # libxkbcommon 1.12+ (Arch) Xwayland otherwise rejects wtype's keymap and the path
        # arrives as other keys.
        case "$owner" in xwayland*) primer=(-P Hyper_L -p Hyper_L) ;; esac
        wtype "${primer[@]}" -s 400 -M ctrl -k a -m ctrl -s 200 -d 20 "$saved_to"; sleep 0.8
        mkdir -p "$OUT/screens"
        # The dialog as typed, cropped to it (a test user's folders and the typed path).
        [ -n "${dw:-}" ] && with_timeout 10 grim -g "$dx,$dy ${dw}x$dh" "$OUT/screens/save-audio-dialog-typed.png" 2> /dev/null
        wtype "${primer[@]}" -k Return
        dialog="focused the Save audio dialog ($owner) with Sway, typed the path and Return with wtype${primer:+ (Hyper_L primer)}"
      fi
      # The app's answer is a 3-second toast: "Audio saved." or "Could not save the audio."
      # (nothing when cancelled). Its log can't say: release builds silence console.warn.
      ui_dump save-audio-result
      toast=$(grep -o -E 'Audio saved\.|Could not save the audio\.|This recording is no longer available\.' "$OUT/ui-save-audio-result.txt" | head -n 1)
      dialog="$dialog; the app said: ${toast:-nothing (cancelled, or the toast was gone)}"
    elif wait_until 10 xdotool search --name '^Save audio$'; then
      wid=$(xdotool search --name '^Save audio$' | head -n 1)
      xdotool windowactivate --sync "$wid" > /dev/null 2>&1; sleep 0.6
      xdotool key --clearmodifiers ctrl+a; sleep 0.2
      xdotool type --delay 15 "$saved_to"; sleep 0.4
      xdotool key Return
      dialog="typed the path into the Save audio dialog and pressed Enter"
    else
      dialog=$(with_timeout 40 "$PY" "$here/atspi.py" save-as "$APP_PROCESS" "$saved_to" 2>&1)
    fi
    sleep 3
    if [ "$SESSION" = wayland ] && [ ! -s "$saved_to" ] && swaymsg -t get_tree | grep -q '"Save audio"'; then
      # Still open with nothing saved: press Return once more.
      swaymsg '[title="^Save audio$"] focus' > /dev/null 2>&1; sleep 0.5
      wtype "${primer[@]}" -k Return
      dialog="$dialog; still open, so pressed Return again"
      sleep 3
    fi
    if [[ "$dialog" == skip:* ]]; then
      record SKIP "Missed item: Save audio writes the recording" "${dialog#skip: } (the app's own typing into X11 apps is its own check)"
    else
    if [ ! -s "$saved_to" ] && [ "$SESSION" = wayland ] && [ -z "$DESKTOP" ]; then
      # Sway: the name box may have taken other characters (above); any recording written since
      # the click counts, and the detail says where it went.
      other_wav=$(find / /tmp -xdev \( -path /proc -o -path /sys -o -path /dev -o -path "$SPEECH_DIR" \) -prune -o -type f -name '*.wav' -size +10k -newer "$OUT/.before-save" -print 2> /dev/null | head -n 1)
      [ -n "$other_wav" ] && { dialog="$dialog; saved as $other_wav, not under the typed name"; saved_to="$other_wav"; }
    fi
    if [ -s "$saved_to" ] && [ "$(stat -c %s "$saved_to")" -gt 10000 ]; then
      record PASS "Missed item: Save audio writes the recording" "$(stat -c %s "$saved_to") bytes ($dialog)"
    else
      # Saved under another name (a garbled path), or not at all?
      # Any file written since the click, whatever its name (a path typed with the wrong
      # keymap wouldn't end in .wav), outside the app's own folders.
      other=$(find "$HOME" -maxdepth 4 -type f -newer "$OUT/.before-save" -not -path '*/.config/*' -not -path '*/.cache/*' -not -path '*/.local/share/*' 2> /dev/null | head -n 4 | paste -sd' ')
      wavs=$(find / /tmp -xdev \( -path /proc -o -path /sys -o -path /dev -o -path "$SPEECH_DIR" \) -prune -o -type f -name '*.wav' -newer "$OUT/.before-save" -print 2> /dev/null | sort -u | head -n 3 | paste -sd' ')
      other="${other:-none}; new .wav files anywhere: ${wavs:-none}; the app's working folder: $( (readlink /proc/$(app_main_pid)/cwd || sudo -n readlink /proc/$(app_main_pid)/cwd) 2> /dev/null)"
      open_now=$( [ "$SESSION" = wayland ] && swaymsg -t get_tree | grep -q '"Save audio"' && echo "; the dialog is still open")
      record FAIL "Missed item: Save audio writes the recording" "press: $(cut -c1-80 <<< "$pressed"); dialog: $(cut -c1-260 <<< "$dialog"); files written since the click: ${other}$open_now"
    fi
    fi
    pressed=$(press "Retry")
    retried=""
    deadline=$(( $(date +%s) + 60 ))
    while [ "$(date +%s)" -lt "$deadline" ]; do
      retried=$(python3 -c '
import json, sys
h = json.load(open(sys.argv[1])).get("transcriptionHistory") or []
r = next((x for x in h if str(x.get("timestamp")) == sys.argv[2]), None)
print("" if r is None or r.get("status") == "missed" else (r.get("text") or "").replace("\n", " "))
' "$(app_config)" "$missed_ts" 2>/dev/null)
      [ -n "$retried" ] && break
      sleep 1
    done
    if [ -n "$retried" ]; then judge "Missed item: Retry transcribes it" "$phrase" "$retried"
    else record FAIL "Missed item: Retry transcribes it" "press: $(cut -c1-80 <<< "$pressed"); still Missed after 60 s"; fi
  else
    read -r st ts text <<< "$(newest_record)"
    record FAIL "Failed transcription is kept as a Missed item" "newest history item: $st \"$(cut -c1-80 <<< "$text")\"; overlay: $(grep -v '^== window' "$OUT/ui-missed-error.txt" | head -n 4 | paste -sd'|' | cut -c1-160)"
  fi
else
  record SKIP "Failed transcription is kept as a Missed item" "this build has no Missed items"
fi

[ -n "$DESKTOP" ] && report_portal_watch

# History.
history=$(python3 -c '
import json, sys
h = json.load(open(sys.argv[1])).get("transcriptionHistory") or []
t = json.dumps(h).lower()
print(len(h), "quick brown fox" in t, "quarterly report" in t)
' "$(app_config)" 2>/dev/null)
read -r n has_ptt has_hf <<< "${history:-0 False False}"
if [ "$has_ptt" = True ] && [ "$has_hf" = True ]; then record PASS "Dictations saved to history" "$n entries, including the push-to-talk and hands-free ones"
else record FAIL "Dictations saved to history" "$n entries; push-to-talk found: $has_ptt, hands-free found: $has_hf"; fi

# 4g. Meeting notes (meeting.sh: it records INFO and returns on jobs and builds without them).
source "$here/meeting.sh"

# 4h. Call detection and calendar (0.5.14+; call-detect.sh).
source "$here/call-detect.sh"
[ -n "${CD_STAGE_DONE:-}" ] || record FAIL "Call detection: the stage ran" "it didn't get to its end (a script error? see the log above)"

# --- 4h2. The dictionary card (0.5.14+): no "Fix close matches" switch, no word count ---
# (The marker is the word-limit notice, which came in the same version.)
if app_has 'Upgrade to transcribe this'; then
  if app_has 'Fix close matches' || app_has 'dictionary-count'; then record FAIL "Dictionary card: only the words" "the switch or the word count is still in the build"
  else record PASS "Dictionary card: only the words" "no switch and no word count in the build"; fi
else record SKIP "Dictionary card: only the words" "this version still has the switch (removed in 0.5.14)"; fi

# --- 4i. The word limit, and upgrading without a restart (0.5.14+): ../word-limit.sh ---
source "$here/../word-limit.sh"
[ -n "${WL_STAGE_DONE:-}" ] || record FAIL "Word limit: the stage ran" "it didn't get to its end (a script error? see the log above)"

# --- 5. The session ends while the app runs -----------------------------------------
# End this session on the server (scope=local: only this runner's session, never the
# account's other devices), then give the running app an expired access token, as after
# a long sleep. The app reads its store on every access.
curl -sS --max-time 30 -o /dev/null -X POST "$SUPABASE_URL/auth/v1/logout?scope=local" \
  -H "apikey: $SUPABASE_KEY" -H "Authorization: Bearer $access" || true
python3 - "$(app_config)" << 'PY'
import base64, json, sys, time
p = sys.argv[1]; cfg = json.load(open(p))
b64 = lambda d: base64.urlsafe_b64encode(json.dumps(d).encode()).rstrip(b"=").decode()
try:
    part = (cfg.get("authToken") or "").split(".")[1]
    payload = json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4)))
except Exception:
    payload = {}
payload["exp"] = int(time.time()) - 3600
cfg["authToken"] = b64({"alg": "HS256", "typ": "JWT"}) + "." + b64(payload) + ".expired"
json.dump(cfg, open(p, "w"))
PY
focus_target
key down ctrl; key down super; sleep 2.5
ui_dump signed-out
key up super; key up ctrl
sleep 3
ui_dump signed-out-after
seen=$(cat "$OUT/ui-signed-out.txt" "$OUT/ui-signed-out-after.txt" 2>/dev/null | grep -v '^== window' | grep -iE "sign|session|expired|log ?in|fail|error" | head -n 2 | paste -sd'|' | cut -c1-200)
# By the notice's own words, not its button: 0.5.14 has a button on Linux too, for the word limit.
if app_has 'sign in to keep dictating'; then
  if grep -qiE "signed out|sign in to keep" <<< "$seen"; then record PASS "Session ended: 'You're signed out' notice" "$seen"
  else record FAIL "Session ended: 'You're signed out' notice" "overlay showed: ${seen:-nothing readable}"; fi
else
  record INFO "Session ended while running: what the overlay shows" "${seen:-nothing readable} (this build has no 'You're signed out' notice, added on Mac and Windows in 0.5.10)"
fi
target_has_text && record FAIL "Signed out: nothing is typed" "typed: \"$(target_text | cut -c1-80)\""

# --- 6. Quit ----------------------------------------------------------------------------
quit_app && record PASS "Quits (SIGTERM, as at logout)" "" || { record FAIL "Quits (SIGTERM, as at logout)" "still running 20 s after SIGTERM: ${QUIT_LEFT:-?}"; pkill -9 -x "$APP_PROCESS"; }
sleep 2
if [ -n "$(key_server_pids)" ]; then record FAIL "Key listener exits with the app" "X11KeyServer still running"
else record PASS "Key listener exits with the app" ""; fi
if [ -z "${APPIMAGE_EXTRACT_AND_RUN:-}" ]; then
  [ "$(appimage_mounts)" -eq 0 ] && record PASS "AppImage mount is cleaned up" "" \
    || record FAIL "AppImage mount is cleaned up" "$(mount | grep /tmp/.mount_Blip | cut -c1-120)$( [ -n "$DESKTOP" ] && mount_holders)"
fi

# Relaunching with that ended session asks the user to sign in again.
launch_app; sleep 15
windows=""; for i in $(seq 1 10); do windows=$(app_windows); grep -qi welcome <<< "$windows" && break; sleep 3; done
if grep -qi welcome <<< "$windows"; then record PASS "Relaunch with an ended session shows sign-in" "windows: $windows"
else record FAIL "Relaunch with an ended session shows sign-in" "windows: ${windows:-none readable over AT-SPI} 45 s after launch$(app_running || echo '; the app is not running')"; fi
quit_app || pkill -9 -x "$APP_PROCESS"
exit 0
