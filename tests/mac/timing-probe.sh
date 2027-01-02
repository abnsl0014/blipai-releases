#!/bin/bash
# PROBE (not for merging): how long the test's own tools take here, with Blip open and signed out.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; source "$here/lib.sh"
ms() { python3 -c 'import time; print(int(time.time() * 1000))'; }
T=""; timed() { local n="$1" a b; shift; a=$(ms); "$@" > /dev/null 2>&1; b=$(ms); T+="$n: $((b - a)) ms%0A"; }
busy() { top -l 2 -n 10 -o cpu -stats pid,command,cpu 2> /dev/null | tail -n 10 | awk '{printf "%s%%0A", $0}'; }
before=$(busy)
open -a "$APP"; wait_until 60 app_running; sleep 20
echo "::notice title=Busy before and after Blip opens::$(uptime)%0A$before%0Awith Blip:%0A$(busy)"
for i in 1 2 3; do
  timed "python3 starts" python3 -c pass
  timed "osascript does nothing" osascript -e 'return 1'
  timed "TextEdit: read its text" osascript -e 'tell application "TextEdit" to count documents'
  timed "read all of Blip's windows" osascript "$here/ui-text.applescript" "$APP_PROCESS"
  timed "read the overlay only" osascript "$here/ui-text.applescript" "$APP_PROCESS" "Blip AI Overlay"
  timed "screenshot" screencapture -x "$RUNNER_TEMP/probe.png"
  timed "key tool" "$KEYS" access
done
echo "::notice title=How long the test's tools take::$T"
# Do quick presses reach an event tap while the machine is as busy as it is now?
"$KEYS" watch 40 > "$OUT/probe-keys.txt" 2>&1 & w=$!
wait_until 10 grep -q TAP_READY "$OUT/probe-keys.txt"
for i in $(seq 1 15); do "$KEYS" down fn; sleep 0.4; "$KEYS" up fn; sleep 0.8; done
wait $w
echo "::notice title=Fn presses seen by an event tap::30 key events sent, seen: $(grep -c 'code=63' "$OUT/probe-keys.txt")"
exit 0
