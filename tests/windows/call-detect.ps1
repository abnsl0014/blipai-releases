# Call detection and calendar (0.5.14+). Dot-sourced by run-app.ps1 after meeting.ps1, signed in and
# with meeting notes on. The same steps as tests/mac/call-detect.sh: a real Chrome window holds a
# real microphone stream, which Windows lists in its "microphone in use" store and the app reads.
#   1. "Ask me": a page that only uses the mic gets no popup; one titled like a Google Meet call
#      does. A real mouse click on "Start notes" starts them, and they stop after the call.
#   2. "Start notes automatically" with a calendar: a reminder before the meeting, notes that start
#      by themselves named after it, and nothing kept when nobody spoke.
#   3. "Do nothing" does nothing.
$CD_CHROME = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
$CD_PROFILE = Join-Path $env:RUNNER_TEMP 'chrome-call'
$CD_PAGES = Join-Path $OUT 'call-pages.txt'
$CD_TOOL = Join-Path $PSScriptRoot '..\call-detect.py'
$script:CdMark = 0

function Cd-Mark { $l = App-Log; $script:CdMark = if ($l) { @(Get-Content $l -ErrorAction SilentlyContinue).Count } else { 0 } }
function Cd-Log { $l = App-Log; if ($l) { Get-Content $l -ErrorAction SilentlyContinue | Select-Object -Skip $script:CdMark } }
function Cd-Logged([string]$Text) { [bool](Cd-Log | Select-String -SimpleMatch -Pattern $Text -Quiet) }
function Cd-Last { $t = (Cd-Log | Select-String -SimpleMatch '[MeetingNotes]' | Select-Object -Last 3 | ForEach-Object { $_.Line -replace '^.*\[MeetingNotes\]', '[MeetingNotes]' }) -join ' '; $t.Substring(0, [math]::Min(260, $t.Length)) }
function Cd-Open([string]$Url, [switch]$NewWindow) {
  Start-Process -FilePath $CD_CHROME -ArgumentList "--user-data-dir=`"$CD_PROFILE`"", '--no-first-run', '--no-default-browser-check', '--disable-search-engine-choice-screen',
    '--use-fake-ui-for-media-stream', '--autoplay-policy=no-user-gesture-required', '--window-size=700,500', '--window-position=0,0', $(if ($NewWindow) { "--new-window $Url" } else { $Url }) | Out-Null
}
function Cd-Close {
  # Closed as a person closes it, so Windows notes that the microphone is free; ended if it stays.
  $mine = { Get-CimInstance Win32_Process -Filter "Name='chrome.exe'" | Where-Object { $_.CommandLine -like "*$CD_PROFILE*" } }
  foreach ($p in @(& $mine)) { try { (Get-Process -Id $p.ProcessId -ErrorAction Stop).CloseMainWindow() | Out-Null } catch { } }
  Wait-Until 8 { -not (& $mine) } | Out-Null
  foreach ($p in @(& $mine)) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
}
function Cd-OnMic([string]$Page) { (Test-Path $CD_PAGES) -and [bool](Select-String -Path $CD_PAGES -SimpleMatch "${Page}: on the microphone" -Quiet) }
function Cd-Page { "$(Get-Content $CD_PAGES -Tail 1 -ErrorAction SilentlyContinue)" }
function Cd-Ids { @(python $CD_TOOL ids $script:CdDir | Where-Object { $_ }) }
function Cd-New { Cd-Ids | Where-Object { $script:CdBefore -notcontains $_ } | Select-Object -Last 1 }
# status, trigger, stopReason, calendarTitle; "gone" and three empty ones for a meeting that isn't there.
function Cd-Meeting([string]$Id) { , @(@("$(python $CD_TOOL meeting $script:CdDir $Id)" -split "`t") + '', '', '')[0..3] }
function Cd-PopupText([string]$Name, [string]$Until) {
  # Chromium fills in a window's accessibility tree only once something asks, so the first read finds
  # an empty "Chrome Legacy Window": read again until the button is there.
  for ($i = 0; $i -lt 5; $i++) {
    Ui-Dump $Name
    # Only the popup's window: the dashboard is open as well.
    $in = $false; $lines = @()
    foreach ($l in @(Get-Content (Join-Path $OUT "ui-$Name.txt") -ErrorAction SilentlyContinue)) {
      if ($l -match '^== window') { $in = $l -match 'Blip AI Meeting' } elseif ($in -and $l.Trim()) { $lines += $l.Trim() }
    }
    $text = ($lines | Select-Object -Unique -First 10) -join '|'
    if ($text -match $Until) { break }
    Start-Sleep -Seconds 1
  }
  $text
}
function Cd-Configure([string]$Mode, [string]$Calendar = '') {
  Stop-App | Out-Null
  Start-Sleep -Seconds 1
  $a = @('config', (App-Config), $Mode); if ($Calendar) { $a += $Calendar }
  $note = python $CD_TOOL @a 2>&1
  if ($note) { Record INFO 'Call detection: settings' "$note" }
  Cd-Mark
  Launch | Out-Null
  Wait-Until 40 { Cd-Logged 'ready (beta access' } | Out-Null
  if (-not (Cd-Logged 'beta access: true') -and -not $env:BLIP_BETA_FEATURES) {
    $env:BLIP_BETA_FEATURES = 'meeting_notes'   # as meeting.ps1 does when the test account isn't in the beta
    Stop-App | Out-Null; Cd-Mark; Launch | Out-Null
    Wait-Until 40 { Cd-Logged 'ready (beta access' } | Out-Null
  }
  Start-Sleep -Seconds 12   # it starts watching 5 s after launch
}

# One call after another in one Chrome, with the app never restarted: tests/calls-in-a-row.sh says why.
function Cd-Row([string]$Mode) {
  $P = "Call detection: calls in a row ($Mode):"; $found = 0; $again = 0; $step = 0; $before = $null
  Cd-Open 'http://127.0.0.1:8097/home'   # a window titled "Google Meet" that is no call, open all along
  Start-Sleep -Seconds 5
  foreach ($s in @(
      @('the first call (Meet)', '/call', 'abc-defg-hij', 'window', 'stop'),
      @('another Meet call in the same tab, 5 s later', '/call2', 'xyz-uvwx-rst', '5', 'stop'),
      @('then a Zoom call, 5 s later', '/zoom', 'Zoom Meeting', '5', 'keep'),
      @("then a Meet call 8 s later, the Zoom call's notes still on", '/call4', 'def-ghij-klm', '8', 'stop'),
      @('then a Meet call in a new tab, the old call still on the microphone', '/call3', 'klm-nopq-tuv', 'tab', 'stop'))) {
    $what, $page, $title, $off, $notes = $s; $step++   # titles without their dash: this file is read as ANSI
    $script:CdBefore = @(Cd-Ids)
    Cd-Mark
    Remove-Item $CD_PAGES -ErrorAction SilentlyContinue
    if ($off -eq 'window') { Cd-Open "http://127.0.0.1:8097$page" -NewWindow }
    elseif ($off -eq 'tab') { Cd-Open "http://127.0.0.1:8097$page" }   # a new tab in front
    else { Invoke-WebRequest -UseBasicParsing "http://127.0.0.1:8097/send?to=$page&off=$off" | Out-Null }
    if (-not (Wait-Until 40 { Cd-OnMic $title })) { Record FAIL "$P $what" "the page never got the microphone (the runner, not the app): $(Cd-Page)"; break }
    $t0 = Get-Date; $how = ''; $secs = 0
    if ($Mode -eq 'ask') {
      if (Wait-Until 45 { Cd-Logged 'popup: call' }) {
        $secs = [int]((Get-Date) - $t0).TotalSeconds
        Start-Sleep -Seconds 1
        $how = "$(W uia-press $APP_PROCESS 'Start notes' --until-gone)"
        Wait-Until 25 { [bool](Cd-New) } | Out-Null
      }
    } elseif (Wait-Until 45 { [bool](Cd-New) }) { $secs = [int]((Get-Date) - $t0).TotalSeconds }
    $id = Cd-New
    if (-not $id) {
      Record FAIL "$P $what" "$(if (Cd-Logged 'popup: call') { "popup shown, but no notes after the click: $how" } else { 'not noticed 45 s after Chrome took the microphone' }); app logged: $(Cd-Last)"
      Screenshot "calls-in-a-row-$Mode-$step"; continue
    }
    $found++
    Record PASS "$P $what" "noticed after $secs s, trigger $((Cd-Meeting $id)[1])"
    if ($before) {
      if ((Cd-Meeting $before)[0] -ne 'recording') { Record PASS "$P the notes left on end with their call" ((Cd-Meeting $before) -join ' ') }
      else { Record FAIL "$P the notes left on end with their call" "still recording; $(Cd-Last)" }
    }
    $before = $null
    Start-Sleep -Seconds 4
    if ($notes -eq 'keep') { $before = $id; continue }
    W keys chord win+alt+m | Out-Null   # the meeting shortcut, as a person stops them
    if (-not (Wait-Until 15 { (Cd-Meeting $id)[0] -ne 'recording' })) { W keys chord win+alt+m | Out-Null; Wait-Until 15 { (Cd-Meeting $id)[0] -ne 'recording' } | Out-Null }
    # Still in the call that was just stopped: nothing may come up for it again.
    Start-Sleep -Seconds 9
    if (@(Cd-Log | Select-String -SimpleMatch 'call on the mic').Count -gt 1) { $again++; Record FAIL "$P a call that was stopped is left alone" "after `"$what`": $(Cd-Last)" }
  }
  if ($found -and -not $again) { Record PASS "$P a call that was stopped is left alone" "nothing more in the 9 s after each stop" }
  Cd-Close
  Start-Sleep -Seconds 3
}

function Call-Stage {
  $P = 'Call detection:'; $base = 'http://127.0.0.1:8097'
  if (-not (App-Has '"detect":{"files":')) { Record SKIP "$P popup, automatic start, calendar" 'this version has no call detection (added in 0.5.14)'; return }
  if (-not $script:MeetingStageRan) { Record INFO $P 'runs where the meeting notes stage does'; return }
  if (-not $CD_CHROME) { Record SKIP "$P popup, automatic start, calendar" 'no Chrome on this runner to hold a call in'; return }
  $script:CdDir = Join-Path (Split-Path (App-Config)) 'meeting-notes'
  $script:CdServer = Start-Process python -ArgumentList "`"$CD_TOOL`"", 'serve', '8097', "`"$CD_PAGES`"" -WindowStyle Hidden -PassThru
  Wait-Until 20 { try { Invoke-WebRequest -UseBasicParsing "$base/event?in=36000" | Out-Null; $true } catch { $false } } | Out-Null

  # 1. "Ask me", the default.
  Cd-Configure ask
  if (-not (App-Running)) { Record FAIL "$P the app runs with call detection on" 'it exited'; return }

  # A browser on the microphone that isn't a call: nothing may show.
  Cd-Open "$base/page"
  if (Wait-Until 40 { Cd-OnMic 'Voice typing' }) {
    Start-Sleep -Seconds 22
    if ((Cd-Logged 'call on the mic') -or (Cd-Logged 'popup:')) { Record FAIL "$P a page that only uses the mic is left alone" (Cd-Last) }
    else { Record PASS "$P a page that only uses the mic is left alone" '22 s on the microphone, no popup' }
  } else { Record WARN "$P a page that only uses the mic is left alone" "Chrome never got the microphone: $(Cd-Page)" }
  Cd-Close
  Start-Sleep -Seconds 8

  # A call: the popup, a real click, notes, and their end with the call.
  $script:CdBefore = @(Cd-Ids)
  Cd-Mark
  Cd-Open "$base/call"
  if (-not (Wait-Until 40 { Cd-OnMic 'Meet - abc-defg-hij' })) {
    Record FAIL "$P Chrome holds the test's call" "no microphone in Chrome: $(Cd-Page) (the runner, not the app)"; return
  }
  if (Wait-Until 45 { Cd-Logged 'popup: call' }) {
    Record PASS "$P a call shows the popup" "$(Cd-Log | Select-String -SimpleMatch 'call on the mic' | Select-Object -First 1 | ForEach-Object { $_.Line -replace '^.*\] ', '' })"
    Screenshot call-popup
    $front = W fg
    $text = Cd-PopupText call-popup 'Start notes'
    if ($text -match 'Google Meet call' -and $text -match 'Start notes') { Record PASS "$P what the popup says" $text }
    else { Record FAIL "$P what the popup says" "expected `"Google Meet call`" and `"Start notes`"; read: $(if ($text) { $text } else { 'nothing' })" }
    if ($front -match 'Blip') { Record FAIL "$P the popup doesn't take the front" "front window: $front" }
    else { Record PASS "$P the popup doesn't take the front" "front window: $front" }
    if (Cd-New) { Record FAIL "$P nothing is recorded before the click" "$(Cd-New) started by itself" }
    else { Record PASS "$P nothing is recorded before the click" '' }
    $how = "$(W uia-press $APP_PROCESS 'Start notes' --until-gone)"
    $started = Wait-Until 25 { [bool](Cd-New) }
    if ($started -and $how -match '\(mouse click') { Record PASS "$P clicking `"Start notes`" starts them" $how }
    else { Record FAIL "$P clicking `"Start notes`" starts them" "$(if ($started) { 'started, but not by the first mouse click' } else { 'no meeting 25 s later' }): $how; $(Cd-Last)" }
    $id = Cd-New
    if ($id) {
      $row = Cd-Meeting $id
      if ($row[1] -eq 'detected') { Record PASS "$P the meeting knows it came from a call" 'trigger detected' } else { Record FAIL "$P the meeting knows it came from a call" ($row -join ' ') }
      Start-Sleep -Seconds 10
      Cd-Close
      if (Wait-Until 110 { (Cd-Meeting $id)[0] -ne 'recording' }) {
        $row = Cd-Meeting $id
        if ($row[2] -eq 'call-ended') { Record PASS "$P notes stop when the call has ended" 'stopReason call-ended' }
        else { Record FAIL "$P notes stop when the call has ended" "stopped, but because of: $($row[2])" }
      } else { Record FAIL "$P notes stop when the call has ended" "still recording 110 s after Chrome closed; $(Cd-Last)" }
    }
  } else { Record FAIL "$P a call shows the popup" "none 45 s after Chrome took the microphone; app logged: $(Cd-Last)"; Screenshot call-no-popup }
  Cd-Close
  Start-Sleep -Seconds 5

  Cd-Row ask

  # 2. "Start notes automatically", with a calendar whose meeting starts in 95 s.
  Invoke-WebRequest -UseBasicParsing "$base/event?in=95" | Out-Null
  Cd-Configure auto "$base/cal.ics"
  if (Wait-Until 90 { Cd-Logged 'popup: reminder' }) {
    $text = Cd-PopupText call-reminder 'take notes'
    if ($text -match 'Release test call' -and $text -match 'Join and take notes') { Record PASS "$P calendar reminder before the meeting" $text }
    else { Record FAIL "$P calendar reminder before the meeting" "expected the event's title and `"Join and take notes`"; read: $(if ($text) { $text } else { 'nothing' })" }
  } else { Record FAIL "$P calendar reminder before the meeting" "none by the start; app logged: $(Cd-Last)" }
  $script:CdBefore = @(Cd-Ids)
  Cd-Open "$base/call"
  if (Wait-Until 60 { [bool](Cd-New) }) {
    $id = Cd-New; $row = Cd-Meeting $id
    if ($row[1] -eq 'auto-detected') { Record PASS "$P starts by itself when set to" 'trigger auto-detected, no click' } else { Record FAIL "$P starts by itself when set to" ($row -join ' ') }
    if ($row[3] -eq 'Release test call') { Record PASS "$P the notes are named after the calendar meeting" $row[3] } else { Record FAIL "$P the notes are named after the calendar meeting" ($row -join ' ') }
    Start-Sleep -Seconds 6
    Cd-Close
    # Nobody spoke, so nothing is kept (the test's tone isn't speech).
    if (Wait-Until 60 { (Cd-Meeting $id)[0] -eq 'gone' }) { Record PASS "$P an automatic start nobody spoke in keeps nothing" 'deleted after the call ended' }
    else { Record FAIL "$P an automatic start nobody spoke in keeps nothing" "$((Cd-Meeting $id) -join ' '); $(Cd-Last)" }
  } else { Record FAIL "$P starts by itself when set to" "no meeting 60 s after Chrome took the microphone; app logged: $(Cd-Last)"; Cd-Close }

  Cd-Row auto

  # 3. "Do nothing": the rest of the test runs without it.
  Cd-Configure off
  Cd-Open "$base/call"
  Start-Sleep -Seconds 20
  if (Cd-Logged 'call on the mic') { Record FAIL "$P `"Do nothing`" does nothing" (Cd-Last) }
  else { Record PASS "$P `"Do nothing`" does nothing" '20 s into a call, no popup' }
  Cd-Close
}
$script:CdServer = $null
try { Call-Stage } catch { Record FAIL 'Call detection: the stage ran' "stopped: $($_.Exception.Message)" }
finally {
  if ($CD_CHROME) { Cd-Close }
  if ($script:CdServer) { Stop-Process -Id $script:CdServer.Id -Force -ErrorAction SilentlyContinue }
  Remove-Item Env:BLIP_BETA_FEATURES -ErrorAction SilentlyContinue
  $l = App-Log
  if ($l) {
    Write-Host '::group::App log: call detection'
    Select-String -Path $l -Pattern 'on the mic|call watch|popup:|calendar:|the call ended' | Select-Object -Last 40 | ForEach-Object { $_.Line -replace '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}', '<email>' } | Write-Host
    Write-Host '::endgroup::'
  }
}
