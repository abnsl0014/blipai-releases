# PROBE (not for merging), sourced by run-app.sh before Blip is opened: what Blip's own key
# listener program prints, and when, if macOS switches it off.
TAPS="$RUNNER_TEMP/taps"; swiftc -O "$here/taps.swift" -o "$TAPS" 2> /dev/null
bin=$(find "$APP" -name MacKeyServer -type f | head -n 1)
L="$OUT/line.txt"; : > "$L"; T0=$(date +%s)
say_at() { echo "+$(( $(date +%s) - T0 )) s $*" >> "$L"; }
for how in press idle; do
  sleep 600 | "$bin" > "$OUT/line-out.txt" 2> "$OUT/line-err.txt" &
  sleep 3; p=$(pgrep -f "$bin" | head -n 1)
  "$KEYS" down fn; sleep 0.5; "$KEYS" up fn; sleep 1
  say_at "$how: started, $("$TAPS" MacKeyServer), events $(wc -l < "$OUT/line-out.txt" | tr -d ' '), said: $(tr '\n' ' ' < "$OUT/line-err.txt")"
  kill -STOP "$p"; "$KEYS" down fn; sleep 1; "$KEYS" up fn; sleep 6
  say_at "$how: frozen, $("$TAPS" MacKeyServer), said: $(tr '\n' ' ' < "$OUT/line-err.txt")"
  kill -CONT "$p"
  for s in 1 2 3 4 5 6; do sleep 0.5; [ -s "$OUT/line-err.txt" ] && break; done
  say_at "$how: running again for $s half seconds, $("$TAPS" MacKeyServer), said: $(tr '\n' ' ' < "$OUT/line-err.txt")"
  [ "$how" = press ] && { "$KEYS" down fn; sleep 0.5; "$KEYS" up fn; }
  sleep 5
  say_at "$how: 5 s later, $("$TAPS" MacKeyServer), events $(wc -l < "$OUT/line-out.txt" | tr -d ' '), said: $(tr '\n' ' ' < "$OUT/line-err.txt")"
  kill "$p"; sleep 1
done
echo "::notice title=What the listener prints::$(sed 's/%/%25/g' "$L" | awk '{printf "%s%%0A", $0}')"
exit 0
