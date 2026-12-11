#!/bin/bash
# Checks the test's own helpers before a run (the workflow's first step after checkout), so a
# broken gate shows up as itself rather than as a stage that silently didn't run. No app, no
# network, under a second.
#   version_at_least (lib.sh): the meeting stage runs on 0.5.12 and later, prereleases of 0.5.12
#   included (v0.5.12-rc.1 is a test draft of 0.5.12 and has meeting notes), but not on 0.5.11.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
OUT=$(mktemp -d)   # lib.sh makes its folders here, not in the run's artifact
export OUT
source "$here/lib.sh"

fails=0
expect() {  # expect yes|no COMMAND...
  local want="$1" got; shift
  if "$@"; then got=yes; else got=no; fi
  if [ "$got" = "$want" ]; then echo "ok    $* → $got"
  else echo "::error title=Test self-check::$* gave $got, expected $want"; fails=$((fails + 1)); fi
}

for v in 0.5.12 0.5.12-rc.1 v0.5.12-rc.1 0.5.12-beta.3 0.5.12-meetings.2 0.5.12-linux.1 0.5.12-notes.1 \
         0.5.13 0.5.100 0.6.0 1.0.0; do
  expect yes version_at_least "$v" 0.5.12
done
for v in 0.5.11 0.5.11-rc.9 0.5.9 0.5.1 0.4.99 "" garbage; do
  expect no version_at_least "$v" 0.5.12
done

rm -rf "$OUT"
[ "$fails" -eq 0 ] || { echo "$fails self-check(s) failed"; exit 1; }
echo "self-check passed"
