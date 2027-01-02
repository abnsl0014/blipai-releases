# The language feature switched on for one account, on the Mac and Linux: sourced by their run-app.sh.
# For a build where it is off (a real release). It is then on only for accounts whose beta_features
# list has language_detect, which the app reads from the backend each time its window opens. The test
# doesn't touch the account: ../word-limit.py stands between the app and the real backend and adds
# the feature to the answer. Windows has the same in ../windows/languages.ps1.
#   account_flag_off_check            before: the same account without it
#   account_flag_on                   from here on the app gets it; fails if the app doesn't take it
#   account_flag_removed_check        taken away again
# shellcheck shell=bash disable=SC2154
AF_PORT=47641
AF_TOOL="$here/../word-limit.py"
AF="Languages, by account:"

account_flag_saved() {  # what the app has noted down about the account
  python3 -c '
import json, sys
print("on" if (json.load(open(sys.argv[1])).get("betaAccess") or {}).get("languageDetect") else "off")
' "$(app_config)" 2> /dev/null
}
account_flag_is() { [ "$(account_flag_saved)" = "$1" ]; }
account_flag_none_used() {  # account_flag_none_used CHECK LINES_BEFORE
  local n; n=$(lang_lines | wc -l)
  if [ "$n" -eq "$2" ] && account_flag_is off; then record PASS "$1" "dictated on Auto-detect; the detector did nothing"
  else record FAIL "$1" "the app noted: $(account_flag_saved); detector: $(lang_lines | tail -n 1)"; fi
}
account_flag_off_check() {
  local before; before=$(lang_lines | wc -l)
  restart_with auto de,es,hi
  picker_front; sleep 6
  if picker_shown account-off; then record FAIL "$AF no card without the flag" "it was shown"
  elif [ -z "$(picker_window_text account-off)" ]; then record WARN "$AF no card without the flag" "the window's text couldn't be read"
  else record PASS "$AF no card without the flag" ""; fi
  LANG_NOTE=" (account without the flag)"; language_dictation de German de; LANG_NOTE=""
  account_flag_none_used "$AF off without the flag" "$before"
}
account_flag_on() {
  local i ready
  python3 "$AF_TOOL" serve "$AF_PORT" "$OUT/account-flag-requests.log" > "$OUT/account-flag-server.log" 2>&1 &
  AF_SERVER=$!
  for i in 1 2 3 4 5 6; do sleep 1; ready=$(python3 "$AF_TOOL" ready "$AF_PORT" 2>&1) && break; done
  if ! grep -q 'both servers answer' <<< "$ready"; then
    record FAIL "$AF the test's server reaches the real one" "a test problem, nothing about the app: $(tail -n 1 <<< "$ready" | cut -c1-200)"
    kill "$AF_SERVER" 2> /dev/null; return 1
  fi
  python3 "$AF_TOOL" set "$AF_PORT" beta=language_detect > /dev/null
  LAUNCH_ENV="BACKEND_URL=http://127.0.0.1:$AF_PORT"
  restart_with auto de,es,hi
  picker_front
  if wait_until 30 account_flag_is on; then record PASS "$AF on after reopening Blip once" "the profile was read $(python3 "$AF_TOOL" count "$AF_PORT" beta) time(s)"
  else
    record FAIL "$AF on after reopening Blip once" "the app noted: $(account_flag_saved); profile read $(python3 "$AF_TOOL" count "$AF_PORT" beta) time(s); $(tail -n 2 "$OUT/account-flag-requests.log" 2> /dev/null | paste -sd';' - | cut -c1-200)"
    account_flag_end; return 1
  fi
  LANG_ON=1; LANG_BY_ACCOUNT=1
}
account_flag_end() { LAUNCH_ENV=""; LANG_BY_ACCOUNT=""; LANG_ON=""; kill "$AF_SERVER" 2> /dev/null; }
account_flag_removed_check() {
  local before
  account_flag_end
  restart_with auto de,es,hi
  picker_front
  wait_until 30 account_flag_is off
  before=$(lang_lines | wc -l)
  LANG_NOTE=" (flag removed)"; language_dictation de German de; LANG_NOTE=""
  account_flag_none_used "$AF off again once the flag is removed" "$before"
}
