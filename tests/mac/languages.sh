# Sourced by run-app.sh (signed in, TextEdit open): dictating in several languages with the
# language set to Auto-detect. What is checked, and why: tests/languages/README.md.
#   languages_stage [keep]   keep: leave the app on Auto-detect (the run ends after this)

lang_lines() { local l; l=$(app_log); [ -n "$l" ] && grep -a '\[lang-detect\] S' "$l"; }
app_settings() {  # app_settings LANGUAGE FAVORITES(comma separated) → the two settings it had, same format
  python3 - "$(app_config)" "$1" "$2" << 'PY'
import json, sys
path, language, favorites = sys.argv[1:]
cfg = json.load(open(path))
print(cfg.get("dictationLanguage") or "en", ",".join(cfg.get("favoriteLanguages") or []))
cfg["dictationLanguage"] = language
cfg["favoriteLanguages"] = [f for f in favorites.split(",") if f]
json.dump(cfg, open(path, "w"))
PY
}
restart_with() {  # restart_with LANGUAGE FAVORITES [fresh]: as chosen in Settings, then opened again; fresh: never saw the card
  quit_app || pkill -9 -x "$APP_PROCESS"
  sleep 1
  [ "${3:-}" = fresh ] && picker_settings forget
  HAD=$(app_settings "$1" "$2")
  launch; sleep 12
  wait_until 20 key_server_running
}

language_dictation() {  # language_dictation CODE NAME WANT: WANT is what the app's detector should say
  local code="$1" name="$2" want="$3" clips="$here/../languages" before line named text t0 t1 score shown how try
  before=$(lang_lines | wc -l)
  focus_textedit
  "$KEYS" down fn; sleep 0.6
  for try in 1 2; do with_timeout 20 sox -q "$clips/$code.wav" -t coreaudio "BlackHole 2ch" && break; done
  sleep 0.8; "$KEYS" up fn
  t0=$(now_ms); text=$(wait_text 30); t1=$(now_ms)
  printf '%s' "$text" > "$OUT/typed-$code.txt"
  score=$(python3 "$clips/score.py" "$code" "@$OUT/typed-$code.txt")
  shown=$(printf '%s' "$text" | tr '\n' ' ' | python3 -c 'import sys; print(sys.stdin.buffer.read().decode("utf-8", "replace")[:90])')
  line=$(lang_lines | tail -n +"$((before + 1))" | tail -n 1 | sed 's/.*\[lang-detect\] //')
  named=$(cut -d' ' -f2 <<< "$line")
  how="typed \"$shown\", $((t1 - t0 - 2000)) ms after the key was released; detector: ${line:-not on in this build}"
  if [ "${score:-0}" -ge 50 ]; then record PASS "Auto-detect: $name comes out in $name${LANG_NOTE:-}" "$score% of the spoken words; $how"
  else record FAIL "Auto-detect: $name comes out in $name${LANG_NOTE:-}" "${score:-0}% of the spoken words (need 50%); $how"; fi
  [ -n "$LANG_ON" ] || return 0
  if [ "$named" = "$want" ]; then record PASS "Detector names $name as $want${LANG_NOTE:-}" "$line"
  elif [ "$named" = auto ]; then record WARN "Detector names $name as $want${LANG_NOTE:-}" "not sure, left to Whisper: $line"
  else record FAIL "Detector names $name as $want${LANG_NOTE:-}" "${line:-it logged nothing}"; fi
}

languages_stage() {
  local asar="$APP/Contents/Resources/app.asar"
  if ! grep -qaF '"language-detect"' "$asar"; then
    record SKIP "Dictating in several languages" "this version has no language detector"; return
  fi
  LANG_ON=""; grep -qaF '"language_detect"' "$asar" && LANG_ON=1   # baked into this test build (build-flags.json)
  ELECTRON_RUN_AS_NODE=1 with_timeout 120 "$APP/Contents/MacOS/$APP_PROCESS" "$here/../languages/detector.js" "$asar" "$RESULTS"
  if [ "${1:-}" != keep ]; then
    # The dictations before this stage ran with a chosen language: the detector stays out of those.
    if [ -z "$(lang_lines)" ]; then record PASS "Detector stays out when a language is chosen" "no detector lines in the app's log so far"
    else record FAIL "Detector stays out when a language is chosen" "$(lang_lines | tail -n 1)"; fi
  fi
  # Not in this build's flags, as in a real release: then it is on by account (../languages/account-flag.sh).
  if [ -z "$LANG_ON" ] && grep -qaF '"language-picker-main.js"' "$asar"; then
    account_flag_off_check
    had="$HAD"
    account_flag_on || { read -r was favorites <<< "$had"; restart_with "$was" "$favorites"; return; }
    HAD="$had"
  else
    restart_with auto de,es,hi
  fi
  language_dictation en English en
  language_dictation de German de
  language_dictation es Spanish es
  language_dictation hi Hindi hi
  language_dictation fr "French (not on the list)" auto
  picker_stage
  if [ -n "${LANG_BY_ACCOUNT:-}" ]; then had="$HAD"; account_flag_removed_check; HAD="$had"; fi
  [ "${1:-}" = keep ] || { read -r was favorites <<< "$HAD"; restart_with "$was" "$favorites"; }
}
