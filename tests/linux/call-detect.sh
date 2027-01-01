# Call detection and calendar (0.5.14+). Sourced by run-app.sh after meeting.sh, on the jobs that run
# it. The same steps as tests/mac/call-detect.sh: a real Chrome tab holds a real microphone stream.
# Ubuntu's runners have Chrome; in the distro containers the stage is skipped.
#   X11: Chrome's window title says it is a call, so the popup names it.
#   Sway: the app reads titles through swaymsg.
#   GNOME and KDE on Wayland tell no app about others' windows: a page that records and plays sound
#   is only asked about ("Call in Chrome"), never started automatically, except during a calendar
#   meeting with a link. A page that records without sound is left alone.
# shellcheck shell=bash disable=SC2154
CD_POPUP_TITLE="Google Meet call"
CD_OTHER_PAGE=page
if [ "$SESSION" = wayland ] && [ -n "$DESKTOP" ]; then CD_POPUP_TITLE="Call in Chrome"; CD_OTHER_PAGE=quiet; fi   # titles hidden

cd_browser_ready() { command -v google-chrome > /dev/null; }
cd_open() {
  # Its own session, so closing it can't touch the app. Chrome's sandbox needs what Ubuntu's AppArmor
  # limit takes away from a copy started this way on some images; the call doesn't depend on it.
  setsid google-chrome --no-sandbox --user-data-dir="$RUNNER_TEMP/chrome-call" --no-first-run --no-default-browser-check --password-store=basic \
    --use-fake-ui-for-media-stream --autoplay-policy=no-user-gesture-required --window-size=800,500 --window-position=0,200 ${2:+"$2"} "$1" > "$OUT/chrome-call.log" 2>&1 < /dev/null &
}
cd_close() { pkill -f "$RUNNER_TEMP/chrome-call" 2> /dev/null; sleep 2; pkill -9 -f "$RUNNER_TEMP/chrome-call" 2> /dev/null; true; }
cd_quit() { quit_app || pkill -9 -x "$APP_PROCESS"; sleep 1; }
cd_launch() { LAUNCH_ENV="$CD_ENV" launch_app; }
cd_click() {  # a real click where there is a pointer to move (X11); AT-SPI's press elsewhere
  if [ "$SESSION" = x11 ]; then
    local w x y
    w=$(xdotool search --name '^Blip AI Meeting$' 2> /dev/null | tail -n 1)
    [ -n "$w" ] || { echo "the popup's window wasn't found"; return 1; }
    eval "$(xdotool getwindowgeometry --shell "$w" | grep -E '^(X|Y)=')"
    x=$((X + 86)); y=$((Y + 79))   # the middle of the first button (prompt.html)
    xdotool mousemove "$x" "$y"; sleep 0.3; xdotool click 1
    echo "mouse click at $x,$y"
  else press "$1" "Blip AI Meeting"; fi
}

cd_stop_notes() { chord super+alt+m; }   # the meeting shortcut, as a person stops them
source "$here/../calls-in-a-row.sh"

# --- the stage, the same steps on Mac and Linux ----------------------------------------------
# Lines of the app's log since cd_mark, and what the popup shows.
cd_mark() { CD_MARK=$(wc -l < "$(app_log)" 2> /dev/null | tr -d ' '); CD_MARK=${CD_MARK:-0}; }
cd_log() { tail -n +"$((CD_MARK + 1))" "$(app_log)" 2> /dev/null; }
cd_logged() { cd_log | grep -aq -- "$1"; }
cd_last() { cd_log | grep -a -E '\[MeetingNotes\]' | tail -n 3 | sed 's/^.*\[MeetingNotes\]/[MeetingNotes]/' | tr '\n' ' ' | cut -c1-260; }
cd_popup_text() {  # cd_popup_text NAME TEXT: what the popup shows, read again until TEXT is there
  # Chromium updates a window's accessibility tree up to a second after it draws the window.
  local text try
  for try in 1 2 3 4; do
    ui_dump "$1" "Blip AI Meeting"
    text=$(grep -v '^== window' "$OUT/ui-$1.txt" 2> /dev/null | awk 'NF && !seen[$0]++' | head -n 6 | tr '\n' '|' | cut -c1-200)
    grep -q "$2" <<< "$text" && break
    sleep 1
  done
  echo "$text"
}
cd_new_meeting() {  # the id of a meeting that isn't in $CD_BEFORE
  python3 "$here/../call-detect.py" ids "$CD_DIR" | grep -vxF -f <(printf '%s\n' "${CD_BEFORE:-none}") | tail -n 1 | grep .
}
cd_meeting() { python3 "$here/../call-detect.py" meeting "$CD_DIR" "$1"; }
cd_started() { [ -n "$(cd_new_meeting)" ]; }
cd_stopped() { [ "$(cd_meeting "$1" | cut -f1)" != recording ]; }
cd_gone() { [ "$(cd_meeting "$1")" = gone ]; }
cd_page_on_mic() { grep -q "$1: on the microphone" "$OUT/call-pages.txt" 2> /dev/null; }
cd_configure() {  # cd_configure MODE [CALENDAR_URL]: quit, change the settings, launch, wait until it watches
  cd_quit
  local note; note=$(python3 "$here/../call-detect.py" config "$(app_config)" "$@" 2>&1)
  [ -n "$note" ] && record INFO "Call detection: settings" "$note"
  cd_mark
  cd_launch
  wait_until 40 cd_logged 'ready (beta access'
  if ! cd_logged 'beta access: true' && [ -z "$CD_ENV" ]; then
    CD_ENV=BLIP_BETA_FEATURES=meeting_notes   # as meeting.sh does when the test account isn't in the beta
    cd_quit; cd_mark; cd_launch
    wait_until 40 cd_logged 'ready (beta access'
  fi
  sleep 12   # it starts watching 5 s after launch
}

call_stage() {
  local P="Call detection:" base="http://127.0.0.1:8097" id row text how
  if ! app_has '"detect":{"files":'; then record SKIP "$P popup, automatic start, calendar" "this version has no call detection (added in 0.5.14)"; return 0; fi
  if [ -z "${MEETING_STAGE_RAN:-}" ]; then record INFO "$P" "runs where the meeting notes stage does"; return 0; fi
  if ! cd_browser_ready; then record SKIP "$P popup, automatic start, calendar" "no Chrome on this runner to hold a call in"; return 0; fi
  CD_DIR="$(dirname "$(app_config)")/meeting-notes"
  CD_ENV=""
  python3 "$here/../call-detect.py" serve 8097 "$OUT/call-pages.txt" > /dev/null 2>&1 &
  local server=$!
  wait_until 15 curl -fsS "$base/event?in=36000"

  # 1. "Ask me", the default.
  cd_configure ask
  if ! app_running; then record FAIL "$P the app runs with call detection on" "it exited"; kill $server; return 0; fi

  # A browser on the microphone that isn't a call: nothing may show.
  cd_open "$base/$CD_OTHER_PAGE"
  if wait_until 30 cd_page_on_mic 'Voice typing'; then
    sleep 22
    if cd_logged 'call on the mic' || cd_logged 'popup:'; then record FAIL "$P a page that only uses the mic is left alone" "$(cd_last)"
    else record PASS "$P a page that only uses the mic is left alone" "22 s on the microphone, no popup"; fi
  else record WARN "$P a page that only uses the mic is left alone" "Chrome never got the microphone: $(tail -n 1 "$OUT/call-pages.txt" 2> /dev/null)"; fi
  cd_close
  sleep 8

  # A call: the popup, a real click, notes, and their end with the call.
  CD_BEFORE=$(python3 "$here/../call-detect.py" ids "$CD_DIR")
  cd_mark
  cd_open "$base/call"
  if ! wait_until 30 cd_page_on_mic 'Meet - abc-defg-hij'; then
    record FAIL "$P Chrome holds the test's call" "no microphone in Chrome: $(tail -n 1 "$OUT/call-pages.txt" 2> /dev/null) (the runner, not the app); Chrome: $(tail -n 2 "$OUT/chrome-call.log" 2> /dev/null | tr '\n' ' ' | cut -c1-240)"
    cd_close; kill $server; return 0
  fi
  if wait_until 45 cd_logged 'popup: call'; then
    record PASS "$P a call shows the popup" "$(cd_log | grep -a -m1 'call on the mic' | sed 's/^.*\] //' | cut -c1-120)"
    screenshot call-popup
    text=$(cd_popup_text call-popup "$CD_POPUP_TITLE")
    if grep -q "$CD_POPUP_TITLE" <<< "$text" && grep -q 'Start notes' <<< "$text"; then record PASS "$P what the popup says" "$text"
    else record FAIL "$P what the popup says" "expected \"$CD_POPUP_TITLE\" and \"Start notes\"; read: ${text:-nothing}"; fi
    if cd_started; then record FAIL "$P nothing is recorded before the click" "$(cd_new_meeting) started by itself"
    else record PASS "$P nothing is recorded before the click" ""; fi
    how=$(cd_click "Start notes")
    if wait_until 25 cd_started; then record PASS "$P clicking \"Start notes\" starts them" "$how"
    else
      record FAIL "$P clicking \"Start notes\" starts them" "no meeting 25 s after: ${how:-no click}; $(cd_last)"
      press "Start notes" "Blip AI Meeting" > /dev/null; wait_until 25 cd_started
    fi
    id=$(cd_new_meeting)
    if [ -n "$id" ]; then
      row=$(cd_meeting "$id")
      if [ "$(cut -f2 <<< "$row")" = detected ]; then record PASS "$P the meeting knows it came from a call" "trigger detected"
      else record FAIL "$P the meeting knows it came from a call" "$row"; fi
      sleep 10
      cd_close
      if wait_until 110 cd_stopped "$id"; then
        row=$(cd_meeting "$id")
        if [ "$(cut -f3 <<< "$row")" = call-ended ]; then record PASS "$P notes stop when the call has ended" "stopReason call-ended"
        else record FAIL "$P notes stop when the call has ended" "stopped, but because of: $(cut -f3 <<< "$row")"; fi
      else record FAIL "$P notes stop when the call has ended" "still recording 110 s after Chrome closed; $(cd_last)"; fi
    fi
  else record FAIL "$P a call shows the popup" "none 45 s after Chrome took the microphone; app logged: $(cd_last)"; screenshot call-no-popup; fi
  cd_close
  sleep 5

  cd_row ask

  # 2. "Start notes automatically", with a calendar whose meeting starts in 95 s.
  curl -fsS "$base/event?in=95" > /dev/null
  cd_configure auto "$base/cal.ics"
  if wait_until 90 cd_logged 'popup: reminder'; then
    text=$(cd_popup_text call-reminder "Join and take notes")
    if grep -q 'Release test call' <<< "$text" && grep -q 'Join and take notes' <<< "$text"; then record PASS "$P calendar reminder before the meeting" "$text"
    else record FAIL "$P calendar reminder before the meeting" "expected the event's title and \"Join and take notes\"; read: ${text:-nothing}"; fi
  else record FAIL "$P calendar reminder before the meeting" "none by the start; app logged: $(cd_last)"; fi
  CD_BEFORE=$(python3 "$here/../call-detect.py" ids "$CD_DIR")
  cd_open "$base/call"
  if wait_until 60 cd_started; then
    id=$(cd_new_meeting); row=$(cd_meeting "$id")
    if [ "$(cut -f2 <<< "$row")" = auto-detected ]; then record PASS "$P starts by itself when set to" "trigger $(cut -f2 <<< "$row"), no click"
    else record FAIL "$P starts by itself when set to" "$row"; fi
    if [ "$(cut -f4 <<< "$row")" = "Release test call" ]; then record PASS "$P the notes are named after the calendar meeting" "Release test call"
    else record FAIL "$P the notes are named after the calendar meeting" "$row"; fi
    sleep 6
    cd_close
    # Nobody spoke, so nothing is kept (the test's tone isn't speech).
    if wait_until 60 cd_gone "$id"; then record PASS "$P an automatic start nobody spoke in keeps nothing" "deleted after the call ended"
    else record FAIL "$P an automatic start nobody spoke in keeps nothing" "$(cd_meeting "$id"); $(cd_last)"; fi
  else record FAIL "$P starts by itself when set to" "no meeting 60 s after Chrome took the microphone; app logged: $(cd_last)"; cd_close; fi

  cd_row auto

  # 3. "Do nothing": the rest of the test runs without it.
  cd_configure off
  cd_open "$base/call"
  sleep 20
  if cd_logged 'call on the mic'; then record FAIL "$P \"Do nothing\" does nothing" "$(cd_last)"
  else record PASS "$P \"Do nothing\" does nothing" "20 s into a call, no popup"; fi
  cd_close
  kill $server 2> /dev/null
  echo "::group::App log: call detection"
  grep -a -E 'on the mic|call watch|popup:|calendar:|the call ended' "$(app_log)" 2> /dev/null | tail -n 40 | sed -E 's/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/<email>/g'
  echo "::endgroup::"
}
CD_STAGE_DONE=
call_stage
CD_STAGE_DONE=1
