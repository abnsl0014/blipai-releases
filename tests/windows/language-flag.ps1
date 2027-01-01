# The language flag beside the dictation pill (0.5.14+). Dot-sourced by run-app.ps1, signed in: the
# same two dictations as tests/mac/language-flag.sh. The screenshots stay on the runner.
function Flag-Dictation([string]$Mode, [string]$Label) {   # returns @{ Seen; None; Note }
  $dir = Join-Path $env:RUNNER_TEMP 'pill-flag'; New-Item -ItemType Directory -Force -Path $dir | Out-Null
  $tool = Join-Path $PSScriptRoot '..\pill-flag.py'; $phrase = $phrases[1]
  Stop-App | Out-Null; Start-Sleep -Seconds 1
  python $tool config (App-Config) $Mode
  Launch | Out-Null
  Wait-Until 30 { Key-Server-Running } | Out-Null; Start-Sleep -Seconds 10
  Focus-Target
  W keys down ctrl | Out-Null; W keys down win | Out-Null
  Start-Sleep -Milliseconds 700
  W screenshot (Join-Path $dir "$Mode-start.png") | Out-Null
  Speak $phrase
  Start-Sleep -Seconds 1
  W screenshot (Join-Path $dir "$Mode-later.png") | Out-Null
  W keys up win | Out-Null; W keys up ctrl | Out-Null
  Watch-Front
  $text = Wait-Text 30
  Start-Sleep -Seconds 2
  W screenshot (Join-Path $dir "$Mode-gone.png") | Out-Null
  if (-not $text) {   # what the app made of it: its message, and its capture lines (outcome, levels, timings)
    Ui-Dump "flag-$Mode-nothing-typed"
    Record INFO "Language flag: the app showed ($Label)" "$(Ui-Text "flag-$Mode-nothing-typed")".Substring(0, [math]::Min(200, "$(Ui-Text "flag-$Mode-nothing-typed")".Length))
  }
  Judge "Language flag: dictation types its text ($Label)" $phrase $text | Out-Null
  $note = "$(python $tool compare (Join-Path $dir "$Mode-start.png") (Join-Path $dir "$Mode-later.png") (Join-Path $dir "$Mode-gone.png") 2>&1)"
  @{ Seen = ($LASTEXITCODE -eq 0); None = ($LASTEXITCODE -eq 1); Note = $note }
}
# Text from the settings page: the build scrambles the strings in .js files, so those can't be looked for.
if (App-Has 'Blip shows the flag of the language in use') {
  $r = Flag-Dictation on 'two languages'
  Record $(if ($r.Seen) { 'PASS' } else { 'FAIL' }) 'Language flag: beside the pill for the whole dictation' $r.Note
  $r = Flag-Dictation off 'one language'
  Record $(if ($r.None) { 'PASS' } else { 'FAIL' }) 'Language flag: none for people with one language' $r.Note
  $l = App-Log
  if ($l) {
    Write-Host '::group::App log: the last dictations'
    Select-String -Path $l -Pattern '\[(capture|mic|stt-timing|paste-timing)\]' | Select-Object -Last 24 | ForEach-Object { $_.Line.Substring(0, [math]::Min(420, $_.Line.Length)) -replace '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}', '<email>' } | Write-Host
    Write-Host '::endgroup::'
  }
} else { Record SKIP 'Language flag' 'this version has none (added in 0.5.14)' }
