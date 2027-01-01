#!/bin/bash
# Gets the test's voice from an earlier run, so the Linux jobs don't wait for a Mac (GitHub can be out
# of them for hours: 2026-12-28). The files are named by the text they say, so an earlier run's are
# right whenever every name is there. Usage: reuse-speech.sh DIR. Writes ready=true to GITHUB_OUTPUT.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; dir="$1"; repo="$GITHUB_REPOSITORY"
sha() { printf '%s' "$1" | sha1sum | cut -c1-12; }
need=()
while IFS= read -r text; do [ -n "$text" ] && need+=("$(sha "$text").wav"); done < "$here/phrases.txt"
while IFS= read -r text; do need+=("meeting-$(sha "$text").wav"); done \
  < <(python3 -c 'import json, sys; [print(t["text"]) for t in json.load(open(sys.argv[1]))["turns"]]' "$here/../meeting-script.json")
for id in $(gh api "repos/$repo/actions/artifacts?name=linux-test-speech&per_page=10" -q '.artifacts[] | select(.expired | not) | .id'); do
  rm -rf "$dir"; mkdir -p "$dir"
  gh api "repos/$repo/actions/artifacts/$id/zip" > "$dir.zip" && unzip -qo "$dir.zip" -d "$dir" || continue
  missing=0; for f in "${need[@]}"; do [ -s "$dir/$f" ] || missing=$((missing + 1)); done
  if [ "$missing" = 0 ]; then
    echo "the voice of an earlier run (artifact $id) has all ${#need[@]} texts"
    echo "ready=true" >> "$GITHUB_OUTPUT"
    exit 0
  fi
  echo "artifact $id lacks $missing of ${#need[@]} texts"
done
echo "no earlier run has every text: a Mac speaks them"
