# The language flag beside the dictation pill (0.5.14+). Sourced by run-app.sh, signed in.
# With two Quick switch languages the active one's flag sits in a circle left of the pill for the
# whole dictation; with none the pill is as before. Each half is a real dictation: a screenshot 1 s
# in, one 3 s later and one when the pill is gone, compared there (../pill-flag.py), and the text it
# types. The screenshots stay on the runner.
# shellcheck shell=bash disable=SC2154
flag_dictation() {  # flag_dictation on|off → FLAG_SEEN (yes/no/unknown), FLAG_NOTE, FLAG_TEXT
  local phrase="Please send the quarterly report to the whole team before Friday afternoon." dir="$RUNNER_TEMP/pill-flag"
  mkdir -p "$dir"
  quit_app || pkill -9 -x "$APP_PROCESS"; sleep 1
  python3 "$here/../pill-flag.py" config "$(app_config)" "$1"
  launch
  wait_until 30 key_server_running; sleep 10
  focus_textedit
  "$KEYS" down fn
  sleep 0.9
  screencapture -x "$dir/$1-start.png"
  speak "$phrase"
  sleep 1
  screencapture -x "$dir/$1-later.png"
  "$KEYS" up fn
  FLAG_TEXT=$(wait_text 30)
  sleep 2
  screencapture -x "$dir/$1-gone.png"
  FLAG_NOTE=$(python3 "$here/../pill-flag.py" compare "$dir/$1-start.png" "$dir/$1-later.png" "$dir/$1-gone.png" 2>&1)
  case $? in 0) FLAG_SEEN=yes;; 1) FLAG_SEEN=no;; *) FLAG_SEEN=unknown;; esac
  judge "Language flag: dictation types its text ($2)" "$phrase" "$FLAG_TEXT"
}
# Text from the settings page: the build scrambles the strings in .js files, so those can't be looked for.
if app_has 'Blip shows the flag of the language in use'; then
  flag_dictation on "two languages"
  if [ "$FLAG_SEEN" = yes ]; then record PASS "Language flag: beside the pill for the whole dictation" "$FLAG_NOTE"
  else record FAIL "Language flag: beside the pill for the whole dictation" "$FLAG_NOTE"; fi
  flag_dictation off "one language"
  if [ "$FLAG_SEEN" = no ]; then record PASS "Language flag: none for people with one language" "$FLAG_NOTE"
  else record FAIL "Language flag: none for people with one language" "$FLAG_NOTE"; fi
  echo "::group::App log: the last dictations"
  grep -a -E '\[(capture|mic|stt-timing|paste-timing)\]' "$(app_log)" 2> /dev/null | tail -n 24 | cut -c1-420 | sed -E 's/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/<email>/g'
  echo "::endgroup::"
else
  record SKIP "Language flag" "this version has none (added in 0.5.14)"
fi
