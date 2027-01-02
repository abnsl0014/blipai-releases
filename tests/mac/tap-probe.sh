# PROBE (not for merging), sourced by run-app.sh once Blip is signed in: macOS switches Blip's
# key listener off (its owner is frozen for a moment while a key is pressed). Does it come back?
TAPS="$RUNNER_TEMP/taps"
swiftc -O "$here/taps.swift" -o "$TAPS" > "$OUT/swiftc-taps.txt" 2>&1 || echo "::warning title=taps.swift::$(head -c 600 "$OUT/swiftc-taps.txt" | tr '\n' ' ')"
TP="$OUT/tap-probe.txt"; : > "$TP"
tp() { echo "$(date +%T) $*" >> "$TP"; }
tap_state() { "$TAPS" MacKeyServer 2>&1 | paste -sd';' -; }
tp_presses() { grep -ac '\[capture\]' "$(app_log)" 2> /dev/null; }   # one line per recording
tp_press() {
  local before after; before=$(tp_presses); "$KEYS" down fn; sleep 1.5; "$KEYS" up fn; sleep 6; after=$(tp_presses)
  tp "$1: recordings $before -> $after, listener: $(tap_state)"
  [ "$after" -gt "$before" ]
}
tp "start: $(tap_state)"
tp_press "a press before"; tp_press "another one"
server=$(pgrep -f MacKeyServer | head -n 1)
kill -STOP "$server"; "$KEYS" down fn; sleep 1; "$KEYS" up fn; sleep 8
tp "listener frozen for 9 s: $(tap_state)"
kill -CONT "$server"; sleep 3
tp "listener running again: $(tap_state)"
if tp_press "a press right after"; then back=yes; else back=no; fi
if tp_press "the press after that"; then back="$back, 2nd yes"; else back="$back, 2nd no"; fi
# The same again at once, inside the app's 60 s pause between restarts.
server2=$(pgrep -f MacKeyServer | head -n 1)
kill -STOP "$server2"; "$KEYS" down fn; sleep 1; "$KEYS" up fn; sleep 8; kill -CONT "$server2"; sleep 3
tp "frozen a second time: $(tap_state)"
tp_press "a press right after the second time"
sleep 75
tp_press "a press 75 s later" && back="${back}, later yes" || back="${back}, later no"
tp "listener process before $server, now $(pgrep -f MacKeyServer | paste -sd, -)"
echo "::notice title=Key listener switched off by macOS, does it come back? $back::$(sed 's/%/%25/g' "$TP" | awk '{printf "%s%%0A", $0}')"
echo "::notice title=Key listener, the app's log::$(grep -aE 'Push-to-Talk|\[capture\]' "$(app_log)" | tail -n 25 | cut -c1-200 | sed 's/%/%25/g' | awk '{printf "%s%%0A", $0}')"
if [ "$(uname -m)" = arm64 ]; then quit_app; exit 0; fi
quit_app; sleep 3; launch; sleep 15   # Intel goes on with the full test, from a fresh start
