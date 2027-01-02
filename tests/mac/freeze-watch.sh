#!/bin/bash
# PROBE (not for merging): during the whole test, how long Blip takes to answer a small question,
# and what its main thread is doing when it takes more than 4 s. Started by run-app.sh.
here="$(cd "$(dirname "$0")" && pwd)"; source "$here/lib.sh"
F="$OUT/freeze.tsv"; : > "$F"; n=0
now() { python3 -c 'import time; print(int(time.time() * 1000))'; }
main_stack() {  # the main thread's frames in a `sample` file, outermost first
  awk '/^Call graph:/ {g = 1; next} g && /main-thread/ {m = 1; next} m && /^ +[0-9]+ Thread_/ {exit} m && NF {print}' "$1" \
    | sed -E 's/^[ +!:|]*[0-9]+ //; s/  \(in ([^)]*)\).*/ [\1]/' | cut -c1-90 | awk '$0 != last {print; last = $0}' | tail -n 14 | paste -sd'>' -
}
while [ ! -e "$OUT/freeze.stop" ]; do
  pid=$(pgrep -x "$APP_PROCESS" | head -n 1)
  if [ -n "$pid" ]; then
    a=$(now); stack=""
    perl -e 'alarm shift; exec @ARGV' 90 osascript -e "tell application \"System Events\" to count windows of process \"$APP_PROCESS\"" > /dev/null 2>&1 & q=$!
    for _ in 1 2 3 4 5 6 7 8; do sleep 0.5; kill -0 $q 2> /dev/null || break; done
    if kill -0 $q 2> /dev/null && [ $n -lt 12 ]; then
      n=$((n + 1)); sample "$pid" 2 -file "$OUT/freeze-$n.txt" > /dev/null 2>&1
      stack=$(main_stack "$OUT/freeze-$n.txt")
    fi
    wait $q 2> /dev/null
    printf '%s\t%s\t%s\t%s\n' "$(date +%T)" "$(( $(now) - a ))" "$(sysctl -n vm.loadavg | awk '{print $2}')" "$stack" >> "$F"
  fi
  sleep 15
done
