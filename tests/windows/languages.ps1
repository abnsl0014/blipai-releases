# Dot-sourced by run-app.ps1 (signed in, the text box open): dictating in several languages
# with the language set to Auto-detect. What is checked, and why: tests/languages/README.md.
#   Languages-Stage [-Keep]   -Keep: leave the app on Auto-detect (the run ends after this)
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
function Restart-With([string]$Language, [string]$Favorites) {   # as chosen in Settings, then opened again
  Stop-App | Out-Null
  Start-Sleep -Seconds 1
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
  if ($score -ge 50) { Record PASS "Auto-detect: $Name comes out in $Name" "$score% of the spoken words; $how" }
  else { Record FAIL "Auto-detect: $Name comes out in $Name" "$score% of the spoken words (need 50%); $how" }
  if (-not $script:LangOn) { return }
  if ($named -eq $Want) { Record PASS "Detector names $Name as $Want" $line }
  elseif ($named -eq 'auto') { Record WARN "Detector names $Name as $Want" "not sure, left to Whisper: $line" }
  else { Record FAIL "Detector names $Name as $Want" "$(if ($line) { $line } else { 'it logged nothing' })" }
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
  Restart-With 'auto' 'de,es,hi'
  Language-Dictation 'en' 'English' 'en'
  Language-Dictation 'de' 'German' 'de'
  Language-Dictation 'es' 'Spanish' 'es'
  Language-Dictation 'hi' 'Hindi' 'hi'
  Language-Dictation 'fr' 'French (not on the list)' 'auto'
  if (-not $Keep) { $was = $script:Had -split ' ', 2; Restart-With $was[0] "$($was[1])" }
}
