#!/bin/bash
# Writes the job summary from results.tsv, removes tokens and email addresses from every
# text file in the artifact (this repo and its artifacts are public), and fails the job
# if any check failed. Runs on the GitHub runner itself.
set -uo pipefail
source "$(dirname "$0")/lib.sh"

# redact() is in lib.sh. The meeting stage's files (meeting-*.json, .tsv, .txt, .md) are covered.
for f in "$OUT"/*.log "$OUT"/*.txt "$OUT"/*.tsv "$OUT"/*.events "$OUT"/*.json "$OUT"/*.md; do
  [ -f "$f" ] && { redact < "$f" > "$f.tmp" && mv "$f.tmp" "$f"; }
done

pass=$(grep -c '^PASS' "$RESULTS" || true)
fail=$(grep -c '^FAIL' "$RESULTS" || true)
warn=$(grep -c '^WARN' "$RESULTS" || true)
skip=$(grep -c '^SKIP' "$RESULTS" || true)
harness=$(grep -c '^HARNESS' "$RESULTS" || true)
where=$(cat "$OUT/distro.txt" 2>/dev/null || distro)
{
  echo "## Blip ${TAG:-?} on $where, ${SESSION}${DESKTOP:+ ($DESKTOP)}"
  echo
  echo "**$pass passed, $fail failed, $warn warnings, $skip skipped.** Screenshots and redacted logs are in the run's artifact."
  [ "$harness" -gt 0 ] && echo && echo "**🛠️ $harness test-harness problems:** the test couldn't do these steps, so they say nothing about the app."
  echo
  echo "| | Check | Detail |"
  echo "|---|---|---|"
  while IFS=$'\t' read -r status name detail _at; do
    case "$status" in
      PASS) icon="✅" ;; FAIL) icon="❌" ;; WARN|SKIP) icon="⚠️" ;; HARNESS) icon="🛠️" ;; *) icon="ℹ️" ;;
    esac
    echo "| $icon | $name | ${detail//|/\\|} |"
  done < "$RESULTS"
  # The meeting stage's timings table (meeting.sh), where it ran.
  [ -s "$OUT/meeting-summary.md" ] && { echo; cat "$OUT/meeting-summary.md"; }
} | redact >> "$GITHUB_STEP_SUMMARY"

# Every failed check in one note: GitHub keeps only the first 10 errors of a step.
failed=$(awk -F'\t' '$1 == "FAIL" {print $2 ": " substr($3, 1, 160)}' "$RESULTS" | redact | sed 's/%/%25/g' | awk '{printf "%s%%0A", $0}')
[ -n "$failed" ] && echo "::notice title=All failed checks ($fail)::$failed"

# The languages stage in one note on the run's page (also readable through GitHub's API).
languages=$(awk -F'\t' '$2 ~ /etector|^Auto-detect:/ && $2 !~ /picked on the card/ {print $1 "  " $2 "  " $3}' "$RESULTS" | redact | sed 's/%/%25/g' | awk '{printf "%s%%0A", $0}')
[ -n "$languages" ] && echo "::notice title=Languages::$languages"
picker=$(awk -F'\t' '$2 ~ /^Languages[:,]|picked on the card/ {print $1 "  " $2 "  " $3}' "$RESULTS" | redact | sed 's/%/%25/g' | awk '{printf "%s%%0A", $0}')
[ -n "$picker" ] && echo "::notice title=Languages picked::$picker"

echo "$pass passed, $fail failed, $warn warnings, $skip skipped${DESKTOP:+, $harness harness problems}"
[ "$fail" -eq 0 ] && [ "$harness" -eq 0 ]
