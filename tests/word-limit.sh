# The word limit (0.5.14+): blocked, told so, and working again after an upgrade without a restart.
# Sourced by tests/mac/run-app.sh and tests/linux/run-app.sh, signed in; the same steps on both
# (tests/windows/word-limit.ps1 is the Windows half). The app talks to the real servers through
# tests/word-limit.py, which only changes what the test turns on: the plan check's answer, and the
# speech server's refusal. The test account's plan is never touched.
#   1. Over the limit while talking: told during the recording; nothing is typed; the recording is
#      kept in History.
#   2. The account is upgraded, no click on Upgrade: the next (blocked) press notices, and the one
#      after it types. Up to 0.5.13 it stayed blocked until the app was restarted.
#   3. The speech server refuses a dictation for the word limit: the same notice, no second try on
#      the older route, kept in History.
#   4. A blocked press: the notice is still there after the keys are released, and Upgrade works.
#   5. Upgraded after clicking Upgrade: Blip finds the new plan by itself.
#   6. Retry in History works for the dictation the limit had stopped.
#   7. The first press after paying types.
#   8. Just upgraded, but the speech server's copy of the plan is behind: still typed.
#   9. The backend is down: nobody is blocked.
#  10. Hands-free, no keys held: Upgrade clicked while still talking ends the dictation, kept in History.
# shellcheck shell=bash disable=SC2154
WL_PORT=47631
WL_TOOL="$here/../word-limit.py"
WL_LOG="$OUT/word-limit-requests.log"
P="Word limit:"

if [ "$(uname)" = Darwin ]; then
  wl_launch() {
    open --env "BACKEND_URL=http://127.0.0.1:$WL_PORT" --env "GROQ_PROXY_URL=http://127.0.0.1:$((WL_PORT + 1))" \
      --stdout "$OUT/app-stdout.log" --stderr "$OUT/app-stderr.log" -a "$APP"
    wait_until 30 app_running && wait_until 30 key_server_running
  }
  wl_relaunch_plain() { launch; wait_until 30 key_server_running; }
  wl_focus() { focus_textedit; }
  wl_down() { "$KEYS" down fn; }
  wl_up() { "$KEYS" up fn; }
  wl_handsfree() { "$KEYS" chord fn+space; }
  wl_has_text() { textedit_has_text; }
  wl_text() { textedit_text; }
  wl_pid() { pgrep -x "$APP_PROCESS" | head -n 1; }
  wl_home() { open -a "$APP"; sleep 3; }
  # Built ahead: the notice is up for 8 s.
  wl_prepare() { [ -x "$RUNNER_TEMP/click" ] || swiftc -O "$here/click.swift" -o "$RUNNER_TEMP/click" > "$OUT/swiftc-click.txt" 2>&1; }
  wl_close_browser() {  # says whether Upgrade opened one; the signed-out step looks for Safari too
    if pgrep -x Safari > /dev/null; then echo "Safari opened"; pkill -x Safari; sleep 1; else echo "no Safari"; fi
  }
  wl_click() {  # a real mouse click on Upgrade
    local at; at=$(with_timeout 25 osascript "$here/ui-where.applescript" "$APP_PROCESS" "Upgrade" "Blip AI Overlay" 2>&1)
    if [[ "$at" =~ ^[0-9]+\ [0-9]+$ ]] && [ -x "$RUNNER_TEMP/click" ]; then "$RUNNER_TEMP/click" $at
    else echo "not clicked: $(cut -c1-160 <<< "$at")"; fi
  }
else
  wl_launch() {
    export BACKEND_URL="http://127.0.0.1:$WL_PORT" GROQ_PROXY_URL="http://127.0.0.1:$((WL_PORT + 1))"
    launch_app; local ok=$?
    unset BACKEND_URL GROQ_PROXY_URL
    return $ok
  }
  wl_relaunch_plain() { launch_app; }
  wl_focus() { focus_target; }
  wl_down() { key down ctrl; key down super; }
  wl_up() { key up super; key up ctrl; RELEASED_AT=$(date +%s%3N); }
  wl_handsfree() { chord ctrl+super+space; }
  wl_has_text() { target_has_text; }
  wl_text() { target_text; }
  wl_pid() { app_main_pid; }
  wl_home() { sleep 1; }
  wl_prepare() { :; }
  wl_close_browser() {
    if pgrep -f 'blipai\.app/#pricing' > /dev/null; then echo "a browser opened it"; pkill -f 'blipai\.app/#pricing'; sleep 1
    else echo "no browser here to open it"; fi
  }
  wl_click() {  # a real mouse click on X11; AT-SPI's press elsewhere (no pointer to move there)
    if [ "$SESSION" = x11 ]; then
      local at; at=$(with_timeout 20 "$PY" "$here/atspi.py" where "$APP_PROCESS" "Upgrade" "Blip AI Overlay" 2>&1)
      if [[ "$at" =~ ^(-?[0-9]+)\ (-?[0-9]+)\ (-?[0-9]+)\ (-?[0-9]+)$ ]]; then
        local x=${BASH_REMATCH[1]} y=${BASH_REMATCH[2]} in_x=${BASH_REMATCH[3]} in_y=${BASH_REMATCH[4]} win geo sw sh note=""
        # The window's place as the X server has it: on Arch, AT-SPI put the button at y=975 on an 800-pixel screen.
        win=$(xdotool search --onlyvisible --name '^Blip AI Overlay$' 2> /dev/null | tail -n 1)
        geo=$(xdotool getwindowgeometry --shell "$win" 2> /dev/null)
        if [ -n "$geo" ]; then
          local X Y WIDTH HEIGHT; eval "$(grep -E '^(X|Y|WIDTH|HEIGHT)=-?[0-9]+$' <<< "$geo")"
          note=" (window at $X,$Y, ${WIDTH}x$HEIGHT; AT-SPI: $x $y on the screen, $in_x $in_y in the window)"
          x=$((X + in_x)); y=$((Y + in_y))
        fi
        read -r sw sh <<< "$(xdotool getdisplaygeometry)"
        if [ "$x" -lt 0 ] || [ "$y" -lt 0 ] || [ "$x" -ge "$sw" ] || [ "$y" -ge "$sh" ]; then
          echo "not clicked: $x $y is off the ${sw}x$sh screen$note"; return
        fi
        xdotool mousemove "$x" "$y"; sleep 0.3; xdotool click 1; echo "clicked at $x $y$note"; return
      fi
    fi
    press "Upgrade" "Blip AI Overlay"
  }
fi

# TRACE (not for merging): when each thing happened, in the run's notes.
TR="$OUT/wl-trace.txt"; : > "$TR"
tr_at() { echo "$(date +%T) $* [$("$RUNNER_TEMP/taps" MacKeyServer 2> /dev/null | paste -sd';' -)]" >> "$TR"; }
tr_busy() { tr_at "busy: $(uptime | sed 's/.*load/load/'); $(top -l 2 -n 6 -o cpu -stats command,cpu 2> /dev/null | tail -n 6 | awk '{printf "%s, ", $0}')"; }
tr_alive() {  # how long Blip's main process takes to answer one small question
  local a b; a=$(python3 -c 'import time; print(time.time())')
  with_timeout 60 osascript -e "tell application \"System Events\" to count windows of process \"$APP_PROCESS\"" > /dev/null 2>&1
  b=$(python3 -c 'import time; print(time.time())'); tr_at "Blip answers in $(python3 -c "print(round($b - $a, 1))") s"
}
tr_note() {  # tr_note TITLE SINCE(HH:MM:SS)
  local app; app=$(app_log)
  echo "::notice title=$1::$(cut -c1-330 "$TR" | sed 's/%/%25/g' | awk '{printf "%s%%0A", $0}')"
  echo "::notice title=$1, the app's log::$(grep -aE '\[(capture|mic|mic-problem|limit|auth|stream-upload|stt-timing|paste-timing|stats|main-health)[^]]*\]|MeetingNotes|hotkey|blocked' "$app" 2> /dev/null | awk -v t="$2" '{ for (i = 1; i <= 3; i++) if ($i ~ /^\[?[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/ ) { x = $i; gsub(/[^0-9:.]/, "", x); if (substr(x, 1, 8) >= t) print; break } }' | head -n 40 | cut -c1-240 | sed -E 's/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/<email>/g; s/%/%25/g' | awk '{printf "%s%%0A", $0}')"
  echo "::notice title=$1, requests::$(awk -v t="$2" '$1 >= t' "$WL_LOG" | head -n 40 | sed 's/%/%25/g' | awk '{printf "%s%%0A", $0}')"
  : > "$TR"
}
wl_set() { python3 "$WL_TOOL" set "$WL_PORT" "$@" > /dev/null; }
wl_count() { python3 "$WL_TOOL" count "$WL_PORT" "$1" 2> /dev/null || echo 0; }
wl_talk() { wl_down; sleep 0.6; speak "$1"; sleep 0.8; wl_up; }
wl_overlay() {  # wl_overlay NAME: what the overlay shows, on one line
  ui_dump "$1" "Blip AI Overlay"
  grep -v '^== window' "$OUT/ui-$1.txt" 2> /dev/null | awk 'NF && !seen[$0]++' | head -n 6 | tr '\n' '|' | cut -c1-200
}
wl_missed() {  # how many dictations are waiting in History as Missed
  python3 -c '
import json, sys
print(sum(1 for r in json.load(open(sys.argv[1])).get("transcriptionHistory") or [] if r.get("status") == "missed"))
' "$(app_config)" 2> /dev/null || echo 0
}
wl_log_has() { grep -aq -- "$1" "$(app_log)" 2> /dev/null; }
wl_nothing_typed() {  # wl_nothing_typed CHECK MISSED_BEFORE: nothing in the text box, one more Missed item
  sleep 4
  local typed missed; typed=$(wl_text | tr '\n' ' ' | cut -c1-80); missed=$(wl_missed)
  if [ -n "$(tr -d '[:space:]' <<< "$typed")" ]; then record FAIL "$1" "typed: \"$typed\""
  elif [ "$missed" -gt "$2" ]; then record PASS "$1" "nothing typed; kept in History as Missed ($2 → $missed)"
  else record FAIL "$1" "nothing typed, but not in History either ($missed Missed items, $2 before)"; fi
}

word_limit_stage() {
  local a="Please send the quarterly report to the whole team before Friday afternoon."
  local b="The quick brown fox jumps over the lazy dog near the river bank."
  local c="Remember to water the plants on Saturday morning."
  local server pid seen missed older checks how t0 i ready
  # Text from the home window: the Mac build scrambles the strings in .js files.
  if ! app_has 'Upgrade to transcribe this'; then record SKIP "Word limit" "this version is blocked until a restart (fixed in 0.5.14)"; return; fi
  render_speech "$a" "$b" "$c"
  wl_prepare
  python3 "$WL_TOOL" serve "$WL_PORT" "$WL_LOG" > "$OUT/word-limit-server.log" 2>&1 &
  server=$!
  for i in 1 2 3 4 5 6; do sleep 1; ready=$(python3 "$WL_TOOL" ready "$WL_PORT" 2>&1) && break; done
  if ! grep -q 'both servers answer' <<< "$ready"; then
    record FAIL "$P the test's server reaches the real ones" "a test problem, nothing about the app: $(tail -n 1 <<< "$ready" | cut -c1-200)"
    kill $server 2> /dev/null; return
  fi
  wl_set plan=over refuse=none
  quit_app || pkill -9 -x "$APP_PROCESS"; sleep 2
  TR_T=$(date +%T); tr_busy; tr_at "starting Blip"
  if ! wl_launch; then record FAIL "$P the app starts for this stage" "not running 30 s after launch"; kill $server 2> /dev/null; return; fi
  tr_at "running"; sleep 15
  pid=$(wl_pid); tr_busy; tr_alive

  # 1. Over the limit, found out while talking.
  missed=$(wl_missed)
  wl_focus
  tr_at "keys down"; wl_down; sleep 0.6; speak "$a"; tr_at "spoken"
  sample "$pid" 2 -file "$OUT/wl-sample.txt" > /dev/null 2>&1; tr_at "sampled: $(sed -n '/Call graph/,$p' "$OUT/wl-sample.txt" 2> /dev/null | sed -n 3,60p | grep -oE '[0-9]+ [A-Za-z_:~]+[^(]{0,60}\(in [^)]*\)' | tail -n 3 | paste -sd'|' - | cut -c1-260)"
  seen=$(wl_overlay word-limit-live); tr_at "overlay read: $seen"
  wl_up; tr_at "keys up"
  if grep -q "reached your word limit" <<< "$seen"; then record PASS "$P told while still talking" "$seen"
  else record FAIL "$P told while still talking" "overlay showed: ${seen:-nothing readable}; plan checks: $(wl_count checks)"; fi
  sleep 1.5
  seen=$(wl_overlay word-limit-release)
  if grep -q "Saved in History" <<< "$seen"; then record PASS "$P the notice says the recording is kept" "$seen"
  else record WARN "$P the notice says the recording is kept" "overlay showed: ${seen:-nothing readable}"; fi
  wl_nothing_typed "$P over the limit types nothing and loses nothing" "$missed"

  tr_at "missed items: $missed, now $(wl_missed)"; tr_alive; tr_note "Trace 1, first press" "$TR_T"; TR_T=$(date +%T)

  # 2. Upgraded, without clicking anything in Blip. The first press is still blocked and finds out.
  wl_set plan=pro
  checks=$(wl_count checks)
  wl_focus
  wl_down; sleep 0.4; wl_up
  sleep 1
  seen=$(wl_overlay word-limit-cleared)
  record INFO "$P the press after upgrading says" "${seen:-nothing readable (it shows for 3 s)}"
  if [ "$(wl_count checks)" -gt "$checks" ]; then record PASS "$P a blocked press checks the plan again" "$checks → $(wl_count checks) checks"
  else record FAIL "$P a blocked press checks the plan again" "still $checks checks: the app never asks, so it stays blocked"; fi
  sleep 3
  tr_busy; tr_at "second press, keys down"; wl_focus; wl_talk "$b"; tr_at "keys up"
  judge "$P works again after upgrading, without a restart" "$b" "$(wait_text 30)"
  tr_alive; tr_note "Trace 2, after upgrading" "$TR_T"
  if [ "$(wl_pid)" = "$pid" ]; then record PASS "$P the app was not restarted" "pid $pid all along"
  else record FAIL "$P the app was not restarted" "pid $pid, now $(wl_pid)"; fi

  # 3. The speech server refuses the dictation (the plan ran out since the last check).
  missed=$(wl_missed); older=$(wl_count older)
  wl_focus
  wl_down; sleep 0.6; speak "$c"; wl_set plan=over refuse=all; sleep 0.5; wl_up
  sleep 2.5
  seen=$(wl_overlay word-limit-refused)
  if grep -q "reached your word limit" <<< "$seen"; then record PASS "$P refused by the server: says why" "$seen"
  else record FAIL "$P refused by the server: says why" "overlay showed: ${seen:-nothing readable}; refused: $(wl_count refused)"; fi
  if [ "$(wl_count older)" = "$older" ]; then record PASS "$P refused by the server: not tried again on the older route" ""
  else record FAIL "$P refused by the server: not tried again on the older route" "$(( $(wl_count older) - older )) more request(s) there"; fi
  wl_nothing_typed "$P refused by the server: nothing is lost" "$missed"

  # 4. Blocked at the press; the keys are released at once.
  wl_set refuse=none
  sleep 4
  wl_focus
  wl_down; sleep 0.4; wl_up
  sleep 1.5
  seen=$(wl_overlay word-limit-blocked)
  if grep -q "reached your word limit" <<< "$seen"; then record PASS "$P the notice stays after the keys are released" "$seen"
  else record FAIL "$P the notice stays after the keys are released" "overlay showed: ${seen:-nothing readable}"; fi
  # A fresh notice for the click (it is up for 8 s and reading it took some of that).
  for i in 1 2 3; do
    wl_log_has 'upgrade clicked' && break
    sleep 3
    wl_focus; wl_down; sleep 0.4; wl_up; sleep 0.6
    how=$(wl_click)
    wait_until 4 wl_log_has 'upgrade clicked'
  done
  if wl_log_has 'upgrade clicked'; then record PASS "$P Upgrade takes a click" "$(tail -n 1 <<< "$how" | cut -c1-200)$( [ "$i" -gt 2 ] && echo " (try $((i - 1)))")"
  else record FAIL "$P Upgrade takes a click" "the app logged no click; $(tail -n 1 <<< "$how" | cut -c1-240)"; fi

  # 5. They pay in the browser. Blip looks for it every 15 s, so the first press works.
  sleep 3
  record INFO "$P the pricing page" "$(wl_close_browser)"
  checks=$(wl_count checks)
  wl_set plan=pro
  t0=$(date +%s)
  if wait_until 25 wl_checked_since "$checks"; then record PASS "$P after Upgrade, Blip looks for the new plan by itself" "after $(( $(date +%s) - t0 )) s, no key pressed"
  else record FAIL "$P after Upgrade, Blip looks for the new plan by itself" "no plan check in 25 s"; fi
  # 6. What the limit had stopped can be transcribed now. (Here, while it is the newest item in History: older
  # ones are folded, without their buttons.)
  missed=$(wl_missed)
  if [ "$missed" -gt 0 ]; then
    wl_home
    how=$(press "Retry" "Blip AI")
    if wait_until 60 wl_fewer_missed "$missed"; then record PASS "$P Retry in History works after upgrading" "Missed items: $missed → $(wl_missed)"
    else record FAIL "$P Retry in History works after upgrading" "still $missed Missed items 60 s after; press: $(tail -n 1 <<< "$how" | cut -c1-140)"; fi
  fi

  # 7. The first press.
  sleep 1
  wl_focus; wl_talk "$a"
  judge "$P the first press after paying types" "$a" "$(wait_text 30)"

  # 8. The speech server hasn't heard of the upgrade yet; the backend has.
  wl_set refuse=fused
  older=$(wl_count older)
  wl_focus; wl_talk "$b"
  judge "$P just upgraded, server behind: still typed" "$b" "$(wait_text 40)"
  record INFO "$P just upgraded, server behind" "refused $(wl_count refused) so far, then $(( $(wl_count older) - older )) request(s) on the older route"
  wl_set refuse=none
  t0=$(date +%s)   # no plan check can be later than this one

  # 9. The backend is down: dictation goes on. (The plan is asked at most once a minute.)
  wl_set plan=down
  checks=$(wl_count checks)
  for i in $(seq 1 13); do [ $(( $(date +%s) - t0 )) -gt 62 ] && break; sleep 5; done
  wl_focus; wl_talk "$c"
  judge "$P the plan check failing blocks nobody" "$c" "$(wait_text 40)"
  record INFO "$P plan checks that failed" "$(( $(wl_count checks) - checks ))"

  # 10. Hands-free, and over the limit: Upgrade is clicked while still talking, with no keys held.
  wl_set plan=over
  quit_app || pkill -9 -x "$APP_PROCESS"; sleep 2
  if wl_launch; then
    sleep 15
    missed=$(wl_missed); older=$(wl_live_clicks)
    wl_focus; wl_handsfree; sleep 0.8; speak "$a"
    # The app was just started: its buttons can be found only once something has asked for them.
    for i in 1 2 3 4; do seen=$(wl_overlay word-limit-handsfree); grep -q Upgrade <<< "$seen" && break; sleep 0.7; done
    how=$(wl_click)
    if wait_until 4 wl_clicked_live "$older"; then record PASS "$P Upgrade takes a click while still talking (hands-free)" "$(tail -n 1 <<< "$how" | cut -c1-120)"
    else
      record FAIL "$P Upgrade takes a click while still talking (hands-free)" "the app logged no click; $(tail -n 1 <<< "$how" | cut -c1-160); overlay: $(wl_overlay word-limit-handsfree)"
      wl_handsfree   # stop the recording
    fi
    wl_nothing_typed "$P clicked while talking: nothing typed, nothing lost" "$missed"
    record INFO "$P the pricing page, clicked while talking" "$(wl_close_browser)"
  else record FAIL "$P the app starts again for the hands-free step" "not running 30 s after launch"; fi

  # Back to the real servers for the rest of the test.
  echo "::group::Word limit: what the app asked for (time, server, request)"
  grep -aE 'usage/check|transcri|429|failed' "$WL_LOG" 2> /dev/null | tail -n 60
  echo "::endgroup::"
  echo "::group::Word limit: the app's log"
  grep -a -E '\[limit\]|\[stt-timing\] client|\[paste-timing\]|dictation start failed' "$(app_log)" 2> /dev/null | tail -n 40 | cut -c1-300
  echo "::endgroup::"
  quit_app || pkill -9 -x "$APP_PROCESS"; sleep 2
  kill $server 2> /dev/null
  wl_relaunch_plain; sleep 15
}
wl_live_clicks() { grep -acE 'upgrade clicked .*recording=true' "$(app_log)" 2> /dev/null; }
wl_clicked_live() { [ "$(wl_live_clicks)" -gt "$1" ]; }
wl_checked_since() { [ "$(wl_count checks)" -gt "$1" ]; }
wl_fewer_missed() { [ "$(wl_missed)" -lt "$1" ]; }
WL_STAGE_DONE=
word_limit_stage
WL_STAGE_DONE=1
