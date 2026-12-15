# Dot-sourced by run-app.sh straight after the plain dictations (signed in, TextEdit open).
# It defines cursor_chrome_probe, which run-app.sh calls at the very end.
#
# Cursor-aware first letter (0.5.12-rc.6+). At each key press the app reads the text
# before the cursor (cursor-context.js, one read-only Accessibility query) and sends one
# label with the dictation: start (empty field / new line), sentence_end (after . ! ?)
# or mid (after a word or comma). The Worker keeps the capital unless the cursor is
# mid-sentence. Customer, 2026-12-13: "Hello Ayush." at the top of an email came out
# "hello Ayush", because every dictation under 5 words was lowercased.
#
# Release builds log both on the [stt-timing] line: cursor=<label> case=<the Worker's
# X-Proxy-Start-Case, or "-" when the deployed Worker predates the change>. So:
#   - the app's read is checked on any Worker (TextEdit is a native app, so the label
#     must be exact: start, mid, sentence_end);
#   - the first letter is checked only when the Worker reports a verdict; before the
#     Worker is deployed it's INFO.

cursor_feature_expected() {  # 0.5.12 final, 0.5.12-rc.6+, or 0.5.13+
  python3 - "${VERSION:-}" << 'PY'
import re, sys
v = sys.argv[1]
m = re.match(r'^(\d+)\.(\d+)\.(\d+)(?:-(.*))?$', v)
if not m: sys.exit(1)
num, pre = tuple(map(int, m.groups()[:3])), m.group(4)
if num > (0, 5, 12): sys.exit(0)
if num < (0, 5, 12): sys.exit(1)
if pre is None: sys.exit(0)
rc = re.match(r'^rc\.(\d+)$', pre)
sys.exit(0 if rc and int(rc.group(1)) >= 6 else 1)
PY
}

# Put PREFIX in TextEdit with the cursor at its end, in front.
textedit_prefix() {
  with_timeout 30 osascript - "$1" > /dev/null 2>&1 << 'OSA'
on run argv
  tell application "TextEdit"
    if (count of documents) is 0 then make new document
    set text of document 1 to (item 1 of argv)
    activate
  end tell
  delay 0.8
  tell application "System Events" to key code 125 using command down -- cursor to the end
end run
OSA
  sleep 1
}

# First letter typed after PREFIX ("" if none).
letter_after() {
  python3 - "$1" "$2" << 'PY'
import re, sys
prefix, text = sys.argv[1], sys.argv[2]
rest = text[len(prefix):] if text.startswith(prefix) else text
m = re.search(r'[^\W\d_]', rest)
print(m.group(0) if m else '')
PY
}

cursor_check() {  # cursor_check NAME PREFIX PHRASE WANT_LABEL WANT_CASE(upper|lower)
  local name="$1" prefix="$2" phrase="$3" want_label="$4" want_case="$5"
  local before typed line label verdict letter deadline
  textedit_prefix "$prefix"
  before=$(wc -l < "$(app_log)" 2>/dev/null || echo 0)
  "$KEYS" down fn; sleep 0.6; speak "$phrase"; sleep 0.8; "$KEYS" up fn
  # Wait for the dictation to land after the prefix.
  deadline=$(( $(date +%s) + 30 ))
  typed=""
  while [ "$(date +%s)" -lt "$deadline" ]; do
    typed=$(textedit_text)
    if [ "${#typed}" -gt "$(( ${#prefix} + 1 ))" ]; then sleep 2; typed=$(textedit_text); break; fi
    sleep 0.25
  done
  sleep 1  # [stt-timing] is written just after the response
  line=$(tail -n +"$(( before + 1 ))" "$(app_log)" 2>/dev/null | grep -a '\[stt-timing\] client=' | tail -n 1)
  label=$(sed -n 's/.* cursor=\([a-z_]*\).*/\1/p' <<< "$line")
  verdict=$(sed -n 's/.* case=\([^ ]*\).*/\1/p' <<< "$line")
  local shown; shown=$(printf '%s' "$typed" | tr '\n' ' ' | cut -c1-120)

  if [ "${#typed}" -le "$(( ${#prefix} + 1 ))" ]; then
    record FAIL "$name" "nothing was typed after \"$prefix\" within 30 s"
    return
  fi
  if [ -z "$label" ]; then
    if cursor_feature_expected; then record FAIL "$name: app reads the cursor" "no cursor= label on the [stt-timing] line: ${line:-no [stt-timing] line}"
    else record SKIP "$name: app reads the cursor" "this version doesn't send the cursor (added in 0.5.12-rc.6)"; return; fi
  elif [ "$label" = "$want_label" ]; then
    record PASS "$name: app reads the cursor" "cursor=$label (TextEdit)"
  else
    record FAIL "$name: app reads the cursor" "expected cursor=$want_label, the app sent cursor=$label"
  fi

  letter=$(letter_after "$prefix" "$typed")
  if [ -z "$verdict" ] || [ "$verdict" = "-" ]; then
    record INFO "$name: first letter" "not judged: the deployed Worker has no cursor-aware casing yet (case=${verdict:-none}); typed: \"$shown\""
  elif { [ "$want_case" = upper ] && [[ "$letter" =~ [[:upper:]] ]]; } || { [ "$want_case" = lower ] && [[ "$letter" =~ [[:lower:]] ]]; }; then
    record PASS "$name: first letter" "$want_case \"$letter\" (Worker: $verdict); typed: \"$shown\""
  else
    record FAIL "$name: first letter" "expected $want_case, got \"$letter\" (Worker: $verdict); typed: \"$shown\""
  fi
}

# Not "Thank you.": the app drops that as a Whisper artefact of near-silence, so nothing
# was typed (run 49457983975).
render_speech "Hello there." "and then we" "Sounds good to me."
cursor_check "Cursor: empty document keeps the capital" "" "Hello there." start upper
cursor_check "Cursor: mid-sentence starts lowercase" "I was thinking that " "and then we" mid lower
cursor_check "Cursor: after a full stop keeps the capital" "That works for me. " "Sounds good to me." sentence_end upper
osa -e 'tell application "TextEdit" to set text of document 1 to ""' > /dev/null 2>&1 || true

# --- Probe (INFO only): can the app's Accessibility read see Chrome's text? ----------
# The same query as cursor-context.js. Chrome and Electron apps (Gmail in Chrome, the
# Claude desktop app) keep their Accessibility tree off unless an assistive app asks, so
# the app sends no label there and the Worker guesses. Records what the read returns by
# default, and after asking Chrome to turn its tree on (AXManualAccessibility, the switch
# Chromium and Electron honour for third-party assistive apps).
CURSOR_PROBE_SCRIPT='tell application "System Events"
set p to first application process whose frontmost is true
try
set el to value of attribute "AXFocusedUIElement" of p
on error
return "U no-focused-element " & (name of p)
end try
try
set r to value of attribute "AXSelectedTextRange" of el
set caret to (item 1 of r) - 1
on error
return "U no-range " & (name of p)
end try
if caret is 0 then return "S"
try
set v to value of attribute "AXValue" of el
on error
return "U no-value " & (name of p)
end try
if class of v is not text then return "U value-not-text " & (name of p)
return "V" & (caret as text) & linefeed & v
end tell'
cursor_probe_read() {  # → one line: how it went and the text before the cursor
  with_timeout 10 osascript -e "$CURSOR_PROBE_SCRIPT" 2>&1 | python3 -c '
import sys
out = sys.stdin.read()
out = out[:-1] if out.endswith("\n") else out
if out.startswith("V") and "\n" in out:
    head, value = out.split("\n", 1)
    caret = int(head[1:])
    print("read before=%r" % value[:caret][-40:])
elif out == "S":
    print("read start")
else:
    print(out.strip()[:160] or "no output")'
}
# Called last by run-app.sh, after the app has quit: it opens Chrome and may leave an
# automation prompt on screen. Run before the meeting stage, the job then sat until its
# 60-minute limit on all three runners (run 49457983975).
cursor_chrome_probe() {
  chrome_app="/Applications/Google Chrome.app"
  if [ -d "$chrome_app" ]; then
    for kind in textarea contenteditable; do
      html="$OUT/caret-$kind.html"
      if [ "$kind" = textarea ]; then field='<textarea id=f rows=4 cols=60>I was thinking that </textarea>'
      else field="<div id=f contenteditable=true style='border:1px solid #888;min-height:4em'>I was thinking that </div>"; fi
      cat > "$html" << HTML
<!doctype html><title>Caret probe $kind</title><body>$field
<script>
const f = document.getElementById('f'); f.focus();
if (f.setSelectionRange) { f.setSelectionRange(f.value.length, f.value.length); }
else { const r = document.createRange(); r.selectNodeContents(f); r.collapse(false); const s = getSelection(); s.removeAllRanges(); s.addRange(r); }
</script>
HTML
      open -na "$chrome_app" --args --user-data-dir="$OUT/chrome-probe-$kind" --no-first-run --no-default-browser-check --new-window "file://$html"
      sleep 6
      osa -e 'tell application "Google Chrome" to activate' > /dev/null 2>&1 || true
      sleep 1
      record INFO "AX probe: Chrome $kind (default)" "$(cursor_probe_read)"
      osa -e 'tell application "System Events" to set value of attribute "AXManualAccessibility" of (first application process whose name is "Google Chrome") to true' > "$OUT/ax-manual-$kind.txt" 2>&1 || true
      sleep 2
      record INFO "AX probe: Chrome $kind (AXManualAccessibility on)" "$(cursor_probe_read)$( [ -s "$OUT/ax-manual-$kind.txt" ] && printf '; setting it said: %s' "$(head -c 120 "$OUT/ax-manual-$kind.txt")")"
      osa -e 'tell application "Google Chrome" to quit' > /dev/null 2>&1 || pkill -x "Google Chrome" || true
      sleep 2
    done
  else
    record INFO "AX probe: Chrome" "Chrome is not installed on this runner"
  fi
}
