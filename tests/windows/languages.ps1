# Dot-sourced by run-app.ps1: dictating in several languages with the language set to
# Auto-detect (signed in, the text box open), and "Which languages do you speak?". What is checked, and why: tests/languages/README.md.
#   Languages-Stage [-Keep]   -Keep: leave the app on Auto-detect (the run ends after this)
#   Onboarding-Languages      from the screen after sign-in to the language screen: add Spanish
#   Picker-Stage              the one-time card (called by Languages-Stage)
$Clips = Join-Path $PSScriptRoot '..\languages'

function Lang-Lines {
  $l = App-Log
  if (-not $l) { return @() }
  return @(Get-Content $l -ErrorAction SilentlyContinue | Where-Object { $_ -match '\[lang-detect\] S' })
}
function App-Settings([string]$Language, [string]$Favorites) {   # sets the two settings; returns what they were, in the same form
  $was = python -c "import json, sys
p, language, favorites = sys.argv[1:4]
cfg = json.load(open(p, encoding='utf-8'))
print(cfg.get('dictationLanguage') or 'en', ','.join(cfg.get('favoriteLanguages') or []))
cfg['dictationLanguage'] = language
cfg['favoriteLanguages'] = [f for f in favorites.split('+') if f]
json.dump(cfg, open(p, 'w', encoding='utf-8'))" (App-Config) $Language ($Favorites -replace ',', '+')
  return "$was"
}
function Restart-With([string]$Language, [string]$Favorites, [switch]$Fresh) {   # as chosen in Settings, then opened again; -Fresh: never saw the card
  Stop-App | Out-Null
  Start-Sleep -Seconds 1
  if ($Fresh) { Picker-Settings 'forget' | Out-Null }
  $script:Had = App-Settings $Language $Favorites
  Launch | Out-Null
  Start-Sleep -Seconds 15
}

function Language-Dictation([string]$Code, [string]$Name, [string]$Want) {   # $Want: what the app's detector should say
  $before = @(Lang-Lines).Count
  Focus-Target
  W keys down ctrl | Out-Null; W keys down win | Out-Null
  Start-Sleep -Milliseconds 600
  W play (Join-Path $Clips "$Code.wav") | Out-Null
  Start-Sleep -Milliseconds 800
  W keys up win | Out-Null; W keys up ctrl | Out-Null
  $released = Get-Date
  $text = "$(Wait-Text 30)"
  $typed = Join-Path $OUT "typed-$Code.txt"
  [IO.File]::WriteAllText($typed, $text)
  $ms = if ($text.Trim()) { [int]((Get-Item $TARGET_FILE).LastWriteTime - $released).TotalMilliseconds } else { 0 }
  $score = [int](python (Join-Path $Clips 'score.py') $Code "@$typed")
  $shown = ($text -replace '\s+', ' ').Trim(); if ($shown.Length -gt 90) { $shown = $shown.Substring(0, 90) }
  $new = @(Lang-Lines | Select-Object -Skip $before)
  $line = if ($new.Count) { $new[-1] -replace '^.*\[lang-detect\] ', '' } else { '' }
  $named = if ($line) { ($line -split ' ')[1] } else { '' }
  $how = "typed `"$shown`", $ms ms after the keys were released; detector: $(if ($line) { $line } else { 'not on in this build' })"
  if ($score -ge 50) { Record PASS "Auto-detect: $Name comes out in $Name$($script:LangNote)" "$score% of the spoken words; $how" }
  else { Record FAIL "Auto-detect: $Name comes out in $Name$($script:LangNote)" "$score% of the spoken words (need 50%); $how" }
  if (-not $script:LangOn) { return }
  if ($named -eq $Want) { Record PASS "Detector names $Name as $Want$($script:LangNote)" $line }
  elseif ($named -eq 'auto') { Record WARN "Detector names $Name as $Want$($script:LangNote)" "not sure, left to Whisper: $line" }
  else { Record FAIL "Detector names $Name as $Want$($script:LangNote)" "$(if ($line) { $line } else { 'it logged nothing' })" }
}

# --- "Which languages do you speak?" --------------------------------------------------------
$PickerTitle = 'Which languages do you speak?'
function Picker-In-Build { (App-Has '"language-picker-main.js"') -and ($script:LangByAccount -or (App-Has '"language_detect"')) }   # has it, and it is on: in this test build, or for the account (below)
function Picker-Settings([string]$What) { "$(python (Join-Path $Clips 'settings.py') (App-Config) $What)" }
function Picker-Shown([string]$Name) { Ui-Dump $Name; return (Ui-Text $Name).Contains($PickerTitle) }
function Picker-Front { W uia-press $APP_PROCESS 'Home' | Out-Null; Start-Sleep -Seconds 1 }   # a click in Blip's window: the card waits until it is in front
function Picker-Wait([string]$Name) {
  foreach ($try in 1..3) { Picker-Front; Start-Sleep -Seconds 2; if (Picker-Shown $Name) { return $true } }
  return $false
}
function Picker-Says([string]$Name) { "$(Get-Content (Join-Path $OUT "ui-$Name.txt") | Where-Object { $_ -match '(Blip will always write|Each time you dictate|Pick at least)' } | Select-Object -First 1)".Trim() }
function Picker-Window-Text([string]$Name) { $t = Ui-Text $Name; $t.Substring(0, [math]::Min(160, $t.Length)) }

function Onboarding-Languages {
  if (-not (Picker-In-Build)) { return }
  $pressed = @()
  foreach ($i in 1..5) {
    if (Picker-Shown 'onboarding-languages') {
      $said = Picker-Says 'onboarding-languages'
      Screenshot 'onboarding-languages'
      Record PASS 'Languages: onboarding asks which ones' "on opening: $said"
      $pressed = @("$(W uia-press $APP_PROCESS 'Spanish')"); Start-Sleep -Seconds 1
      $pressed += "$(W uia-press $APP_PROCESS 'Continue')"; Start-Sleep -Seconds 2
      $got = Picker-Settings 'show'
      if ($got -like 'auto en,es done*') { Record PASS 'Languages: Spanish added in onboarding' "saved: $got" }
      else { Record FAIL 'Languages: Spanish added in onboarding' "saved: $got (expected auto en,es done); presses: $($pressed -join '; ')" }
      return
    }
    if ((Ui-Text 'onboarding-languages') -match 'push-to-talk key') { break }
    $pressed += "$(W uia-press $APP_PROCESS 'Continue')"
    Start-Sleep -Seconds 3
  }
  Record FAIL 'Languages: onboarding asks which ones' "not reached; showing: $(Picker-Window-Text 'onboarding-languages'); presses: $($pressed -join '; ')"
}

function Picker-Stage {
  if (-not (Picker-In-Build)) { Record SKIP 'Languages: the one-time card' 'not in this build, or switched off'; return }
  $had = $script:Had
  # Someone with one language: nothing is shown, nothing changes.
  Restart-With 'en' '' -Fresh
  Picker-Front; Start-Sleep -Seconds 6
  if (Picker-Shown 'picker-one') { Record FAIL 'Languages: no card for someone with one language' 'it was shown' }
  elseif (-not (Ui-Text 'picker-one')) { Record WARN 'Languages: no card for someone with one language' "the window's text couldn't be read" }
  else { Record PASS 'Languages: no card for someone with one language' "settings: $(Picker-Settings 'show')" }
  # Someone on Auto-detect: offered once; Skip changes nothing.
  Restart-With 'auto' '' -Fresh
  if (Picker-Wait 'picker-card') {
    Screenshot 'picker-card'
    Record PASS 'Languages: card for someone on Auto-detect' "on opening: $(Picker-Says 'picker-card')"
    $pressed = W uia-press $APP_PROCESS 'Skip'; Start-Sleep -Seconds 1
    $got = Picker-Settings 'show'
    if (Picker-Shown 'picker-skipped') { Record FAIL 'Languages: Skip closes it and changes nothing' "still there; press: $pressed" }
    elseif ($got -eq 'auto - done shown=1') { Record PASS 'Languages: Skip closes it and changes nothing' "settings: $got" }
    else { Record FAIL 'Languages: Skip closes it and changes nothing' "settings: $got (expected auto - done shown=1)" }
    Restart-With 'auto' ''
    Picker-Front; Start-Sleep -Seconds 6
    if (Picker-Shown 'picker-again') { Record FAIL 'Languages: the card does not come back' 'shown again after a restart' }
    else { Record PASS 'Languages: the card does not come back' "settings: $(Picker-Settings 'show')" }
  } else {
    Record FAIL 'Languages: card for someone on Auto-detect' "not shown; the window says: $(Picker-Window-Text 'picker-card'); settings: $(Picker-Settings 'show')"
  }
  # Picking German and Spanish there, then dictating in both.
  Restart-With 'auto' '' -Fresh
  if (Picker-Wait 'picker-pick') {
    $pressed = @("$(W uia-press $APP_PROCESS 'German')"); Start-Sleep -Seconds 1
    $pressed += "$(W uia-press $APP_PROCESS 'Spanish')"; Start-Sleep -Seconds 1
    Picker-Shown 'picker-picked' | Out-Null; Screenshot 'picker-picked'
    $pressed += "$(W uia-press $APP_PROCESS 'Save')"; Start-Sleep -Seconds 2
    $got = Picker-Settings 'show'
    if ($got -match '^auto (en,)?de,es done shown=1$') { Record PASS 'Languages: German and Spanish picked on the card' "it said: $(Picker-Says 'picker-picked'); saved: $got" }
    else { Record FAIL 'Languages: German and Spanish picked on the card' "saved: $got (expected auto en,de,es done shown=1); presses: $($pressed -join '; ')" }
    $script:LangNote = ' (picked on the card)'
    Language-Dictation 'de' 'German' 'de'
    Language-Dictation 'es' 'Spanish' 'es'
    $script:LangNote = ''
  }
  $script:Had = $had
}

# --- Switched on for one account ------------------------------------------------------------
# As in ../languages/account-flag.sh (Mac and Linux), which says why: for a build where the feature is off.
$AF_PORT = 47641
$AF_TOOL = Join-Path $PSScriptRoot '..\word-limit.py'
$AF = 'Languages, by account:'
$script:LangByAccount = $false
function Account-Flag-Saved {   # what the app has noted down about the account
  "$(python -c "import json, sys; print('on' if (json.load(open(sys.argv[1], encoding='utf-8')).get('betaAccess') or {}).get('languageDetect') else 'off')" (App-Config) 2>$null)"
}
function Account-Flag-Count { "$(python $AF_TOOL count $AF_PORT beta 2>$null)" }
function Account-Flag-None-Used([string]$Check, [int]$Before) {
  $lines = @(Lang-Lines); $saved = Account-Flag-Saved
  if ($lines.Count -eq $Before -and $saved -eq 'off') { Record PASS $Check 'dictated on Auto-detect; the detector did nothing' }
  else { Record FAIL $Check "the app noted: $saved; detector: $(if ($lines.Count) { $lines[-1] })" }
}
function Account-Flag-Off-Check {
  $before = @(Lang-Lines).Count
  Restart-With 'auto' 'de,es,hi'
  Picker-Front; Start-Sleep -Seconds 6
  if (Picker-Shown 'account-off') { Record FAIL "$AF no card without the flag" 'it was shown' }
  elseif (-not (Ui-Text 'account-off')) { Record WARN "$AF no card without the flag" "the window's text couldn't be read" }
  else { Record PASS "$AF no card without the flag" '' }
  $script:LangNote = ' (account without the flag)'; Language-Dictation 'de' 'German' 'de'; $script:LangNote = ''
  Account-Flag-None-Used "$AF off without the flag" $before
}
function Account-Flag-End {
  Remove-Item Env:BACKEND_URL -ErrorAction SilentlyContinue
  $script:LangByAccount = $false; $script:LangOn = $false
  if ($script:AfServer) { Stop-Process -Id $script:AfServer.Id -Force -ErrorAction SilentlyContinue; $script:AfServer = $null }
}
function Account-Flag-On {   # $true once the app has taken it
  $log = Join-Path $OUT 'account-flag-requests.log'
  $script:AfServer = Start-Process -FilePath python -ArgumentList "`"$AF_TOOL`"", 'serve', $AF_PORT, "`"$log`"" -PassThru -WindowStyle Hidden `
    -RedirectStandardError (Join-Path $OUT 'account-flag-server.log')
  $ready = ''
  foreach ($i in 1..6) { Start-Sleep -Seconds 1; $ready = "$(python $AF_TOOL ready $AF_PORT 2>&1)"; if ($ready -match 'both servers answer') { break } }
  if ($ready -notmatch 'both servers answer') {
    Record FAIL "$AF the test's server reaches the real one" "a test problem, nothing about the app: $($ready.Substring(0, [math]::Min(200, $ready.Length)))"
    Account-Flag-End; return $false
  }
  python $AF_TOOL set $AF_PORT beta=language_detect | Out-Null
  $env:BACKEND_URL = "http://127.0.0.1:$AF_PORT"   # for every start of the app until Account-Flag-End
  Restart-With 'auto' 'de,es,hi'
  Picker-Front
  if (Wait-Until 30 { (Account-Flag-Saved) -eq 'on' }) { Record PASS "$AF on after reopening Blip once" "the profile was read $(Account-Flag-Count) time(s)" }
  else {
    Record FAIL "$AF on after reopening Blip once" "the app noted: $(Account-Flag-Saved); profile read $(Account-Flag-Count) time(s)"
    Account-Flag-End; return $false
  }
  $script:LangOn = $true; $script:LangByAccount = $true
  return $true
}
function Account-Flag-Removed-Check {
  Account-Flag-End
  Restart-With 'auto' 'de,es,hi'
  Picker-Front
  Wait-Until 30 { (Account-Flag-Saved) -eq 'off' } | Out-Null
  $before = @(Lang-Lines).Count
  $script:LangNote = ' (flag removed)'; Language-Dictation 'de' 'German' 'de'; $script:LangNote = ''
  Account-Flag-None-Used "$AF off again once the flag is removed" $before
}

function Languages-Stage([switch]$Keep) {
  if (-not (App-Has '"language-detect"')) { Record SKIP 'Dictating in several languages' 'this version has no language detector'; return }
  $script:LangOn = App-Has '"language_detect"'   # baked into this test build (build-flags.json)
  $env:ELECTRON_RUN_AS_NODE = '1'
  # (A windowed program: PowerShell waits for it only through Start-Process.)
  $p = Start-Process -FilePath $env:APP_EXE -ArgumentList "`"$(Join-Path $Clips 'detector.js')`"", "`"$asar`"", "`"$RESULTS`"" -PassThru
  if (-not $p.WaitForExit(120000)) { $p.Kill(); Record FAIL 'Language detector on its own: names the language' 'still running after 2 min' }
  Remove-Item env:ELECTRON_RUN_AS_NODE
  if (-not $Keep) {
    # The dictations before this stage ran with a chosen language: the detector stays out of those.
    if (@(Lang-Lines).Count -eq 0) { Record PASS 'Detector stays out when a language is chosen' "no detector lines in the app's log so far" }
    else { Record FAIL 'Detector stays out when a language is chosen' "$(@(Lang-Lines)[-1])" }
  }
  # Not in this build's flags, as in a real release: then it is on by account.
  if (-not $script:LangOn -and (App-Has '"language-picker-main.js"')) {
    Account-Flag-Off-Check
    $mine = $script:Had
    $on = @(Account-Flag-On)[-1]   # (only the answer, whatever else the steps print)
    $script:Had = $mine
    if (-not $on) { $was = $mine -split ' ', 2; Restart-With $was[0] "$($was[1])"; return }
  } else {
    Restart-With 'auto' 'de,es,hi'
  }
  Language-Dictation 'en' 'English' 'en'
  Language-Dictation 'de' 'German' 'de'
  Language-Dictation 'es' 'Spanish' 'es'
  Language-Dictation 'hi' 'Hindi' 'hi'
  Language-Dictation 'fr' 'French (not on the list)' 'auto'
  Picker-Stage
  if ($script:LangByAccount) { $mine = $script:Had; Account-Flag-Removed-Check; $script:Had = $mine }
  if (-not $Keep) { $was = $script:Had -split ' ', 2; Restart-With $was[0] "$($was[1])" }
}
