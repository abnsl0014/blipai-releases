# The language flag on the dictation pill (0.5.14+). Dot-sourced by run-app.ps1, signed in: the
# same two dictations as tests/mac/language-flag.sh. The screenshots stay on the runner.
function Flag-Dictation([string]$Mode, [string]$Label) {   # returns @{ Seen; Note }
  $dir = Join-Path $env:RUNNER_TEMP 'pill-flag'; New-Item -ItemType Directory -Force -Path $dir | Out-Null
  $tool = Join-Path $PSScriptRoot '..\pill-flag.py'; $phrase = $phrases[1]
  Stop-App | Out-Null; Start-Sleep -Seconds 1
  python $tool config (App-Config) $Mode
  Launch | Out-Null
  Wait-Until 30 { Key-Server-Running } | Out-Null; Start-Sleep -Seconds 10
  Focus-Target
  W keys down ctrl | Out-Null; W keys down win | Out-Null
  Start-Sleep -Milliseconds 700
  W screenshot (Join-Path $dir "$Mode-during.png") | Out-Null
  Speak $phrase
  Start-Sleep -Seconds 1
  W screenshot (Join-Path $dir "$Mode-after.png") | Out-Null
  W keys up win | Out-Null; W keys up ctrl | Out-Null
  Watch-Front
  Judge "Language flag: dictation types its text ($Label)" $phrase (Wait-Text 30) | Out-Null
  $note = "$(python $tool compare (Join-Path $dir "$Mode-during.png") (Join-Path $dir "$Mode-after.png") 2>&1)"
  @{ Seen = ($LASTEXITCODE -eq 0); Note = $note }
}
if (App-Has 'set-favorite-languages') {
  $r = Flag-Dictation on 'two languages'
  Record $(if ($r.Seen) { 'PASS' } else { 'FAIL' }) 'Language flag: shows as the dictation starts, then goes' $r.Note
  $r = Flag-Dictation off 'one language'
  Record $(if ($r.Seen) { 'FAIL' } else { 'PASS' }) 'Language flag: none for people with one language' $r.Note
} else { Record SKIP 'Language flag' 'this version has none (added in 0.5.14)' }
