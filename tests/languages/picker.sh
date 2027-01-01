# "Which languages do you speak?", on the Mac and Linux: sourced by their run-app.sh. What is
# checked, and why: README.md here. Windows has the same in ../windows/languages.ps1.
#   onboarding_languages_mac   Mac: from the screen after sign-in to the language screen
#   onboarding_languages       on that screen: add Spanish, continue
#   picker_stage               the one-time card (called by languages_stage)
PICKER_TITLE="Which languages do you speak?"
HOME_WINDOW="Blip AI"

picker_asar() { if [ "$(uname)" = Darwin ]; then echo "$APP/Contents/Resources/app.asar"; else echo "${APP_ASAR:-}"; fi; }
picker_in_build() {  # the app has it, and this test build has it switched on (build-flags.json)
  local asar; asar=$(picker_asar)
  [ -n "$asar" ] && grep -qaF '"language-picker-main.js"' "$asar" && grep -qaF '"language_detect"' "$asar"
}
picker_settings() { python3 "$here/../languages/settings.py" "$(app_config)" "$1"; }
picker_press() {  # picker_press LABEL [WINDOW]
  if [ "$(uname)" = Darwin ]; then with_timeout 70 osascript "$here/ui-press.applescript" "$APP_PROCESS" "$@" 2>&1
  else press "$@"; fi
}
picker_front() {  # Blip's window to the front, as a click on it would: the card waits for that
  if [ "$(uname)" = Darwin ]; then
    osa > /dev/null 2>&1 << OSA
tell application "System Events" to tell process "$APP_PROCESS"
  set frontmost to true
  perform action "AXRaise" of window "$HOME_WINDOW"
end tell
OSA
  elif [ -n "$DESKTOP" ]; then focus_window "$HOME_WINDOW"
  elif [ "$SESSION" = wayland ]; then swaymsg "[title=\"^$HOME_WINDOW\$\"] focus" > /dev/null 2>&1
  else xdotool search --name "^$HOME_WINDOW\$" windowactivate --sync > /dev/null 2>&1; fi
  sleep 1
}
picker_shown() {  # picker_shown NAME → 0 with the card on screen; the window's text in ui-NAME.txt
  ui_dump "$1" "$HOME_WINDOW"; grep -qF "$PICKER_TITLE" "$OUT/ui-$1.txt"
}
picker_wait() {  # picker_wait NAME → 0 once the card is there
  local try
  for try in 1 2 3; do picker_front; sleep 2; picker_shown "$1" && return 0; done
  return 1
}
picker_says() { grep -m1 -E '^(Blip will always write|Each time you dictate|Pick at least)' "$OUT/ui-$1.txt"; }
picker_window_text() { grep -v '^== window' "$OUT/ui-$1.txt" | awk 'NF' | head -n 5 | paste -sd'|' - | cut -c1-160; }

onboarding_languages_mac() {
  local i
  picker_in_build || return 0
  for i in 1 2 3 4 5 6 7; do
    ui_dump onboarding-languages
    grep -qF "$PICKER_TITLE" "$OUT/ui-onboarding-languages.txt" && { onboarding_languages; return; }
    grep -qiF "push-to-talk key" "$OUT/ui-onboarding-languages.txt" && break
    # The permissions screen: "Allow" for pasting, then for the microphone (the runner has
    # granted both), and only then does Continue work.
    if grep -qF "Grant the necessary permissions" "$OUT/ui-onboarding-languages.txt"; then
      { picker_press Allow; sleep 3; picker_press Allow; sleep 3; } > "$OUT/onboarding-allow.txt"
    fi
    picker_press Continue > "$OUT/onboarding-press-$i.txt"
    sleep 3
  done
  screenshot onboarding-languages-stuck
  record FAIL "Languages: onboarding asks which ones" "not reached; showing: $(grep -vE '^(== window|Welcome to|Sign up|Permissions|Set up|Try it|Action Mode|›)' "$OUT/ui-onboarding-languages.txt" | awk 'NF' | head -n 8 | paste -sd'|' - | cut -c1-300); presses: $(cat "$OUT"/onboarding-allow.txt "$OUT"/onboarding-press-*.txt 2> /dev/null | sort | uniq -c | paste -sd';' - | cut -c1-300)"
}
onboarding_languages() {
  local said got
  said=$(picker_says onboarding-languages)
  screenshot onboarding-languages
  record PASS "Languages: onboarding asks which ones" "on opening: ${said:-nothing said}"
  picker_press Spanish > "$OUT/onboarding-pick.txt"; sleep 1
  picker_press Continue >> "$OUT/onboarding-pick.txt"; sleep 2
  got=$(picker_settings show)
  if [[ "$got" == "auto en,es done"* ]]; then record PASS "Languages: Spanish added in onboarding" "saved: $got"
  else record FAIL "Languages: Spanish added in onboarding" "saved: $got (expected auto en,es done); presses: $(paste -sd';' "$OUT/onboarding-pick.txt" | cut -c1-200)"; fi
}

picker_stage() {
  local had="$HAD" got
  if ! picker_in_build; then record SKIP "Languages: the one-time card" "not in this build, or switched off"; return; fi
  # Someone with one language: nothing is shown, nothing changes.
  restart_with en "" fresh
  picker_front; sleep 6
  if picker_shown picker-one; then record FAIL "Languages: no card for someone with one language" "it was shown"
  elif [ -z "$(picker_window_text picker-one)" ]; then record WARN "Languages: no card for someone with one language" "the window's text couldn't be read"
  else record PASS "Languages: no card for someone with one language" "settings: $(picker_settings show)"; fi
  # Someone on Auto-detect: offered once; Skip changes nothing.
  restart_with auto "" fresh
  if picker_wait picker-card; then
    screenshot picker-card
    record PASS "Languages: card for someone on Auto-detect" "on opening: $(picker_says picker-card)"
    picker_press Skip "$HOME_WINDOW" > "$OUT/picker-skip.txt"; sleep 1
    got=$(picker_settings show)
    if picker_shown picker-skipped; then record FAIL "Languages: Skip closes it and changes nothing" "still there; press: $(cat "$OUT/picker-skip.txt")"
    elif [ "$got" = "auto - done shown=1" ]; then record PASS "Languages: Skip closes it and changes nothing" "settings: $got"
    else record FAIL "Languages: Skip closes it and changes nothing" "settings: $got (expected auto - done shown=1)"; fi
    restart_with auto ""
    picker_front; sleep 6
    if picker_shown picker-again; then record FAIL "Languages: the card does not come back" "shown again after a restart"
    else record PASS "Languages: the card does not come back" "settings: $(picker_settings show)"; fi
  else
    record FAIL "Languages: card for someone on Auto-detect" "not shown; the window says: $(picker_window_text picker-card); settings: $(picker_settings show)"
  fi
  # Picking German and Spanish there, then dictating in both.
  restart_with auto "" fresh
  if picker_wait picker-pick; then
    { picker_press German "$HOME_WINDOW"; sleep 1; picker_press Spanish "$HOME_WINDOW"; sleep 1; } > "$OUT/picker-save.txt"
    picker_shown picker-picked; screenshot picker-picked
    picker_press Save "$HOME_WINDOW" >> "$OUT/picker-save.txt"; sleep 2
    got=$(picker_settings show)
    if [[ "$got" =~ ^auto\ (en,)?de,es\ done\ shown=1$ ]]; then record PASS "Languages: German and Spanish picked on the card" "it said: $(picker_says picker-picked); saved: $got"
    else record FAIL "Languages: German and Spanish picked on the card" "saved: $got (expected auto en,de,es done shown=1); presses: $(paste -sd';' "$OUT/picker-save.txt" | cut -c1-240)"; fi
    LANG_NOTE=" (picked on the card)"
    language_dictation de German de
    language_dictation es Spanish es
    LANG_NOTE=""
  fi
  HAD="$had"
}
