#!/bin/bash
# Writes the job summary from results.tsv, removes tokens and email addresses from every
# text file in the artifact (this repo and its artifacts are public), and fails the job
# if any check failed.
set -uo pipefail
source "$(dirname "$0")/lib.sh"

redact() {
  sed -E \
    -e 's/eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/<jwt>/g' \
    -e 's/((access_|refresh_)?token)=[^&" ]+/\1=<redacted>/g' \
    -e 's/(Bearer )[A-Za-z0-9._~+\/-]+/\1<redacted>/g' \
    -e 's/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/<email>/g'
}

log=$(app_log)
[ -n "$log" ] && redact < "$log" > "$OUT/main.log"
# Signed-in window text (ui-*.txt), the results file and saved app files (meeting-*.json)
# can show the account too.
for f in "$OUT"/*.log "$OUT"/*.txt "$OUT"/*.tsv "$OUT"/*.json; do
  [ -f "$f" ] && { redact < "$f" > "$f.tmp" && mv "$f.tmp" "$f"; }
done

pass=$(grep -c '^PASS' "$RESULTS" || true)
fail=$(grep -c '^FAIL' "$RESULTS" || true)
warn=$(grep -c '^WARN' "$RESULTS" || true)
skip=$(grep -c '^SKIP' "$RESULTS" || true)
{
  echo "## Blip ${TAG:-?} on $(sw_vers -productName) $(sw_vers -productVersion) ($(uname -m))"
  echo
  echo "**$pass passed, $fail failed, $warn warnings, $skip skipped.** Screenshots and redacted logs are in the run's artifact."
  echo
  echo "| | Check | Detail |"
  echo "|---|---|---|"
  while IFS=$'\t' read -r status name detail; do
    case "$status" in
      PASS) icon="✅" ;; FAIL) icon="❌" ;; WARN|SKIP) icon="⚠️" ;; *) icon="ℹ️" ;;
    esac
    detail="${detail//|/\\|}"
    echo "| $icon | $name | $detail |"
  done < "$RESULTS"
} | redact >> "$GITHUB_STEP_SUMMARY"

# Every failed check in one note: GitHub keeps only the first 10 errors of a step.
failed=$(awk -F'\t' '$1 == "FAIL" {print $2 ": " substr($3, 1, 160)}' "$RESULTS" | redact | sed 's/%/%25/g' | awk '{printf "%s%%0A", $0}')
[ -n "$failed" ] && echo "::notice title=All failed checks ($fail)::$failed"

# The languages stage in one note on the run's page (also readable through GitHub's API).
languages=$(awk -F'\t' '$2 ~ /etector|^Auto-detect:/ && $2 !~ /picked on the card/ {print $1 "  " $2 "  " $3}' "$RESULTS" | redact | sed 's/%/%25/g' | awk '{printf "%s%%0A", $0}')
[ -n "$languages" ] && echo "::notice title=Languages::$languages"
picker=$(awk -F'\t' '$2 ~ /^Languages[:,]|picked on the card/ {print $1 "  " $2 "  " $3}' "$RESULTS" | redact | sed 's/%/%25/g' | awk '{printf "%s%%0A", $0}')
[ -n "$picker" ] && echo "::notice title=Languages picked::$picker"

echo "$pass passed, $fail failed, $warn warnings, $skip skipped"
[ "$fail" -eq 0 ]
