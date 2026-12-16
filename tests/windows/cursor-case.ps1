# Dot-sourced by run-app.ps1 after the dictation checks (signed in, the target box open).
#
# Cursor-aware first letter (0.5.12-rc.6+). The Worker keeps a dictation's capital unless
# the cursor is mid-sentence (customer, 2026-12-13: "Hello Ayush." at the top of an email
# came out "hello Ayush"). On a Mac the app reads the text before the cursor and sends
# start / sentence_end / mid. The Windows app has no reader yet, so it sends nothing and
# the Worker guesses from the words: a greeting, thanks, a question or a request keeps
# its capital; "and ...", "because ...", "to ..." starts lowercase.
#
# Release builds log both on the [stt-timing] line: cursor=<label> case=<the Worker's
# X-Proxy-Start-Case, or "-" when the deployed Worker predates the change>. The first
# letter is judged only when the Worker reports a verdict; before it is deployed, INFO.
#
# Then a probe (INFO only, nothing the app does today): can UI Automation see the text
# before the cursor in Notepad and in Chrome (a textarea, and a contenteditable box like
# Gmail's and Claude's)? That is what a Windows reader would need.

function Cursor-FeatureExpected {   # 0.5.12 final, 0.5.12-rc.6+, or 0.5.13+
  $v = "$env:VERSION"
  if ($v -notmatch '^(\d+)\.(\d+)\.(\d+)(?:-(.*))?$') { return $false }
  $num = [version]"$($Matches[1]).$($Matches[2]).$($Matches[3])"
  $pre = $Matches[4]
  if ($num -gt [version]'0.5.12') { return $true }
  if ($num -lt [version]'0.5.12') { return $false }
  if (-not $pre) { return $true }
  if ($pre -match '^rc\.(\d+)$') { return ([int]$Matches[1] -ge 6) }
  return $false
}

function Last-SttTiming([int]$After) {
  $log = App-Log
  if (-not $log) { return '' }
  $lines = @(Get-Content $log -ErrorAction SilentlyContinue)
  if ($lines.Count -le $After) { return '' }
  $hit = $lines[$After..($lines.Count - 1)] | Where-Object { $_ -match '\[stt-timing\] client=' } | Select-Object -Last 1
  return "$hit"
}

function Cursor-Check([string]$Name, [string]$Phrase, [string]$WantCase) {
  Focus-Target
  $log = App-Log
  $before = if ($log) { @(Get-Content $log -ErrorAction SilentlyContinue).Count } else { 0 }
  Ptt $Phrase
  $typed = Wait-Text 30
  Start-Sleep -Seconds 1   # [stt-timing] is written just after the response
  $line = Last-SttTiming $before
  $label = if ($line -match ' cursor=([a-z_]+)') { $Matches[1] } else { '' }
  $verdict = if ($line -match ' case=(\S+)') { $Matches[1] } else { '' }
  $shown = ("$typed" -replace '\s+', ' ').Trim()
  if ($shown.Length -gt 120) { $shown = $shown.Substring(0, 120) }
  if (-not $shown) { Record FAIL $Name 'nothing was typed into the target window within 30 s'; return }

  if (-not $label) {
    if (Cursor-FeatureExpected) { Record FAIL "${Name}: label on the log line" "no cursor= label on the [stt-timing] line: $(if ($line) { $line } else { 'no [stt-timing] line' })" }
    else { Record SKIP "${Name}: label on the log line" 'this version doesn''t send the cursor (added in 0.5.12-rc.6)'; return }
  } elseif ($label -eq 'unknown') {
    Record PASS "${Name}: label on the log line" 'cursor=unknown (the Windows app has no cursor reader yet; the Worker guesses from the words)'
  } else {
    Record INFO "${Name}: label on the log line" "cursor=$label"
  }

  $letter = if ($shown -match '(\p{L})') { $Matches[1] } else { '' }
  if (-not $verdict -or $verdict -eq '-') {
    Record INFO "${Name}: first letter" "not judged: the deployed Worker has no cursor-aware casing yet (case=$(if ($verdict) { $verdict } else { 'none' })); typed: `"$shown`""
  } elseif (($WantCase -eq 'upper' -and $letter -cmatch '\p{Lu}') -or ($WantCase -eq 'lower' -and $letter -cmatch '\p{Ll}')) {
    Record PASS "${Name}: first letter" "$WantCase `"$letter`" (Worker: $verdict); typed: `"$shown`""
  } else {
    Record FAIL "${Name}: first letter" "expected $WantCase, got `"$letter`" (Worker: $verdict); typed: `"$shown`""
  }
}

Render-Speech @('Hello there.', 'and then we')
Cursor-Check 'Cursor: a greeting in an empty box keeps the capital' 'Hello there.' 'upper'
Cursor-Check 'Cursor: "and then we" starts lowercase' 'and then we' 'lower'

# --- Probe: UI Automation and the text before the cursor ---------------------------
function Caret-Probe([string]$Label) {
  $line = ''
  foreach ($try in 1..4) {      # Chromium builds its accessibility tree on the first request
    $line = "$(W caret)"
    if ($line -like 'textpattern*') { break }
    Start-Sleep -Milliseconds 1500
  }
  $parts = $line -split "`t"
  $how = $parts[0]
  $detail = "how=$how type=$($parts[1]) framework=$($parts[2]) process=$($parts[3]) before=`"$(if ($parts.Count -gt 4) { $parts[4] } else { '' })`""
  Record INFO "UIA probe: $Label" $detail
  Add-Content -Path (Join-Path $OUT 'uia-caret-probe.txt') -Value "$Label`t$line"
}

$prefix = 'I was thinking that '
try {
  # Notepad (Win32 edit control or the new Notepad's RichEdit).
  Start-Process notepad | Out-Null
  Start-Sleep -Seconds 3
  W focus 'Notepad' | Out-Null
  Start-Sleep -Milliseconds 500
  Set-Clipboard -Value $prefix
  W keys chord ctrl+v | Out-Null
  Start-Sleep -Milliseconds 800
  Caret-Probe 'Notepad'
  Get-Process notepad -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

  # Chrome: a textarea and a contenteditable box, each with the cursor after the prefix.
  $chrome = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
  if (-not $chrome) {
    Record INFO 'UIA probe: Chrome' 'Chrome is not installed on this runner'
  } else {
    foreach ($kind in 'textarea', 'contenteditable') {
      $html = Join-Path $env:RUNNER_TEMP "caret-$kind.html"
      $field = if ($kind -eq 'textarea') { "<textarea id=f rows=4 cols=60>$prefix</textarea>" } else { "<div id=f contenteditable=true style='border:1px solid #888;min-height:4em'>$prefix</div>" }
      @"
<!doctype html><title>Caret probe $kind</title><body>$field
<script>
const f = document.getElementById('f'); f.focus();
if (f.setSelectionRange) { f.setSelectionRange(f.value.length, f.value.length); }
else { const r = document.createRange(); r.selectNodeContents(f); r.collapse(false); const s = getSelection(); s.removeAllRanges(); s.addRange(r); }
</script>
"@ | Set-Content -Path $html -Encoding utf8
      $chromeProfile = Join-Path $env:RUNNER_TEMP "chrome-probe-$kind"
      Start-Process -FilePath $chrome -ArgumentList "--user-data-dir=`"$chromeProfile`"", '--no-first-run', '--no-default-browser-check', '--new-window', "file:///$($html -replace '\\', '/')" | Out-Null
      Start-Sleep -Seconds 6
      W focus "Caret probe $kind" | Out-Null
      Start-Sleep -Seconds 1
      Caret-Probe "Chrome $kind"
      Get-Process chrome -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
      Start-Sleep -Seconds 1
    }
  }
} catch {
  Record INFO 'UIA probe' "stopped: $($_.Exception.Message)"
}
