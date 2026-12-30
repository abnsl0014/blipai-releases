# shellcheck shell=bash disable=SC2154
# One call after another in one Chrome, with the app never restarted. Sourced by the Mac's and
# Linux's call-detect.sh, which own the helpers. The rest of the stage closes Chrome and restarts
# the app between calls, and so passed on a 0.5.14 draft that found only the first call after each
# launch: every web call holds the microphone as "Chrome".
#
# Each step: notes start (a click in "ask", by themselves in "auto"), are stopped with the
# shortcut while the call is still open, and only then comes the next call.
cd_send() { curl -fsS "http://127.0.0.1:8097/send?to=$1&off=$2" > /dev/null; }
cd_row() {  # cd_row ask|auto
  local mode="$1" P="Call detection: calls in a row ($1):" hidden="" step=0 found=0 again=0 what page title off id how secs t0
  [ "$CD_POPUP_TITLE" = "Google Meet call" ] || hidden=1
  if [ -n "$hidden" ] && [ "$mode" = auto ]; then record INFO "$P" "this desktop hides window titles, so calls in a browser are only ever asked about"; return 0; fi
  while IFS='|' read -r what page title off <&3; do
    [ -n "$page" ] || continue
    if [ "$off" = tab ] && [ -n "$hidden" ]; then record INFO "$P $what" "can't be told apart where window titles are hidden"; continue; fi
    step=$((step + 1))
    CD_BEFORE=$(python3 "$here/../call-detect.py" ids "$CD_DIR")
    cd_mark
    : > "$OUT/call-pages.txt"
    case $off in
      window | tab) cd_open "http://127.0.0.1:8097$page" ;;   # Chrome is open already: a new tab in front
      *) cd_send "$page" "$off" ;;
    esac
    if ! wait_until 40 cd_page_on_mic "$title"; then
      record FAIL "$P $what" "the page never got the microphone (the runner, not the app): $(tail -n 1 "$OUT/call-pages.txt" 2> /dev/null)"; break
    fi
    t0=$(date +%s); how=""
    if [ "$mode" = ask ]; then
      if wait_until 45 cd_logged 'popup: call'; then
        secs=$(( $(date +%s) - t0 ))
        sleep 1; how=$(cd_click "Start notes")
        wait_until 20 cd_started || { press "Start notes" "Blip AI Meeting" > /dev/null; wait_until 20 cd_started; }
      fi
    else
      wait_until 45 cd_started && secs=$(( $(date +%s) - t0 ))
    fi
    id=$(cd_new_meeting)
    if [ -z "$id" ]; then
      record FAIL "$P $what" "$(if cd_logged 'popup: call'; then echo "popup shown, but no notes after the click: ${how:-no click}"; else echo "not noticed 45 s after Chrome took the microphone"; fi); app logged: $(cd_last)"
      screenshot "calls-in-a-row-$mode-$step"; continue
    fi
    found=$((found + 1))
    record PASS "$P $what" "noticed after ${secs} s, trigger $(cd_meeting "$id" | cut -f2)"
    sleep 4
    cd_stop_notes
    wait_until 15 cd_stopped "$id" || { cd_stop_notes; wait_until 15 cd_stopped "$id"; }
    # Still in the call that was just stopped: nothing may come up for it again.
    sleep 9
    [ "$(cd_log | grep -ac 'call on the mic')" -gt 1 ] && { again=$((again + 1)); record FAIL "$P a call that was stopped is left alone" "after \"$what\": $(cd_last)"; }
  done 3<< 'STEPS'
the first call (Meet)|/call|Meet - abc-defg-hij|window
another Meet call in the same tab, 5 s later|/call2|Meet - xyz-uvwx-rst|5
then a Zoom call, 5 s later|/zoom|Zoom Meeting|5
then a Meet call in a new tab, the old call still on the microphone|/call3|Meet - klm-nopq-tuv|tab
STEPS
  [ "$found" -gt 0 ] && [ "$again" = 0 ] && record PASS "$P a call that was stopped is left alone" "nothing more in the 9 s after each of $found stops"
  cd_close
  sleep 3
}
