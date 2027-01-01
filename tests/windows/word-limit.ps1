# The word limit (0.5.14+): blocked, told so, and working again after an upgrade without a restart.
# Dot-sourced by run-app.ps1, signed in; the same steps as ../word-limit.sh (Mac and Linux), with the
# same stand-in server (../word-limit.py), which never touches the test account's plan.
$WL_PORT = 47631
$WL_TOOL = Join-Path $PSScriptRoot '..\word-limit.py'
$WL_LOG = Join-Path $OUT 'word-limit-requests.log'

function Wl-Set { python $WL_TOOL set $WL_PORT @args | Out-Null }
function Wl-Count([string]$Name) { $n = python $WL_TOOL count $WL_PORT $Name 2>$null; if ("$n" -match '^\d+$') { [int]"$n" } else { 0 } }
function Wl-Down { W keys down ctrl | Out-Null; W keys down win | Out-Null }
function Wl-Up { W keys up win | Out-Null; W keys up ctrl | Out-Null; $script:ReleasedAt = Get-Date }
function Wl-Tap { Focus-Target; Wl-Down; Start-Sleep -Milliseconds 400; Wl-Up }
function Wl-LiveClicks { $l = App-Log; if ($l) { @(Select-String -Path $l -Pattern 'upgrade clicked .*recording=true').Count } else { 0 } }
function Wl-Missed { @(Get-BlipHistory | Where-Object { $_.status -eq 'missed' }).Count }
function Wl-Pid {   # the app's main process: the one that isn't a --type= helper
  Get-CimInstance Win32_Process -Filter "Name='$APP_PROCESS.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -notmatch '--type=' } | Select-Object -First 1 -ExpandProperty ProcessId
}
function Wl-Overlay([string]$Name) {   # what the overlay shows, on one line
  $lines = @()
  foreach ($try in 1..2) {   # Chromium fills in the accessibility tree only once something asks
    W uia-text $APP_PROCESS | Set-Content -Path (Join-Path $OUT "ui-$Name.txt")
    $in = $false; $lines = @()
    foreach ($l in @(Get-Content (Join-Path $OUT "ui-$Name.txt") -ErrorAction SilentlyContinue)) {
      if ($l -match '^== window') { $in = $l -match 'Overlay' } elseif ($in -and $l.Trim()) { $lines += $l.Trim() }
    }
    if (@($lines | Where-Object { $_ -notmatch '^Blip AI( Overlay)?$|Chrome Legacy Window' }).Count) { break }
    Start-Sleep -Milliseconds 500
  }
  ($lines | Select-Object -Unique -First 8) -join '|'
}
function Wl-NothingTyped([string]$Check, [int]$Before) {   # nothing in the text box, one more Missed item
  Start-Sleep -Seconds 4
  $typed = "$(Target-Text)".Trim(); $missed = Wl-Missed
  if ($typed) { Record FAIL $Check "typed: `"$typed`"" }
  elseif ($missed -gt $Before) { Record PASS $Check "nothing typed; kept in History as Missed ($Before -> $missed)" }
  else { Record FAIL $Check "nothing typed, but not in History either ($missed Missed items, $Before before)" }
}
function Wl-Shown([string]$Text) { if ($Text) { $Text.Substring(0, [math]::Min(200, $Text.Length)) } else { 'nothing readable' } }

function Word-Limit-Stage {
  $P = 'Word limit:'
  # Text from the home window: the build scrambles the strings in .js files.
  if (-not (App-Has 'Upgrade to transcribe this')) { Record SKIP 'Word limit' 'this version is blocked until a restart (fixed in 0.5.14)'; return }
  $a = 'Please send the quarterly report to the whole team before Friday afternoon.'
  $b = 'The quick brown fox jumps over the lazy dog near the river bank.'
  $c = 'Remember to water the plants on Saturday morning.'
  Render-Speech @($a, $b, $c)
  $server = Start-Process -FilePath python -ArgumentList "`"$WL_TOOL`"", 'serve', $WL_PORT, "`"$WL_LOG`"" -PassThru -WindowStyle Hidden `
    -RedirectStandardError (Join-Path $OUT 'word-limit-server.log')
  $ready = ''
  foreach ($i in 1..6) { Start-Sleep -Seconds 1; $ready = "$(python $WL_TOOL ready $WL_PORT 2>&1)"; if ($ready -match 'both servers answer') { break } }
  if ($ready -notmatch 'both servers answer') {
    Record FAIL "$P the test's server reaches the real ones" "a test problem, nothing about the app: $(Wl-Shown $ready)"
    Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue; return
  }
  Wl-Set plan=over refuse=none
  Stop-App | Out-Null; Start-Sleep -Seconds 2
  $env:BACKEND_URL = "http://127.0.0.1:$WL_PORT"; $env:GROQ_PROXY_URL = "http://127.0.0.1:$($WL_PORT + 1)"
  $up = Launch
  Remove-Item Env:BACKEND_URL, Env:GROQ_PROXY_URL -ErrorAction SilentlyContinue
  if (-not $up) { Record FAIL "$P the app starts for this stage" 'not running 30 s after launch'; Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue; return }
  Wait-Until 30 { Key-Server-Running } | Out-Null; Start-Sleep -Seconds 12
  $appPid = Wl-Pid

  # 1. Over the limit, found out while talking.
  $missed = Wl-Missed
  Focus-Target
  Wl-Down; Start-Sleep -Milliseconds 600; Speak $a
  $seen = Wl-Overlay 'word-limit-live'
  Wl-Up
  if ($seen -match 'reached your word limit') { Record PASS "$P told while still talking" (Wl-Shown $seen) }
  else { Record FAIL "$P told while still talking" "overlay showed: $(Wl-Shown $seen); plan checks: $(Wl-Count checks)" }
  Start-Sleep -Milliseconds 1500
  $seen = Wl-Overlay 'word-limit-release'
  Record $(if ($seen -match 'Saved in History') { 'PASS' } else { 'WARN' }) "$P the notice says the recording is kept" (Wl-Shown $seen)
  Wl-NothingTyped "$P over the limit types nothing and loses nothing" $missed

  # 2. Upgraded, without clicking anything in Blip. The first press is still blocked and finds out.
  Wl-Set plan=pro
  $checks = Wl-Count checks
  Wl-Tap
  Start-Sleep -Seconds 1
  Record INFO "$P the press after upgrading says" (Wl-Shown (Wl-Overlay 'word-limit-cleared'))
  if ((Wl-Count checks) -gt $checks) { Record PASS "$P a blocked press checks the plan again" "$checks -> $(Wl-Count checks) checks" }
  else { Record FAIL "$P a blocked press checks the plan again" "still $checks checks: the app never asks, so it stays blocked" }
  Start-Sleep -Seconds 3
  Focus-Target; Ptt $b
  Judge "$P works again after upgrading, without a restart" $b (Wait-Text 30) | Out-Null
  if ((Wl-Pid) -eq $appPid) { Record PASS "$P the app was not restarted" "pid $appPid all along" }
  else { Record FAIL "$P the app was not restarted" "pid $appPid, now $(Wl-Pid)" }

  # 3. The speech server refuses the dictation (the plan ran out since the last check).
  $missed = Wl-Missed; $older = Wl-Count older
  Focus-Target
  Wl-Down; Start-Sleep -Milliseconds 600; Speak $c; Wl-Set plan=over refuse=all; Start-Sleep -Milliseconds 500; Wl-Up
  Start-Sleep -Milliseconds 2500
  $seen = Wl-Overlay 'word-limit-refused'
  if ($seen -match 'reached your word limit') { Record PASS "$P refused by the server: says why" (Wl-Shown $seen) }
  else { Record FAIL "$P refused by the server: says why" "overlay showed: $(Wl-Shown $seen); refused: $(Wl-Count refused)" }
  if ((Wl-Count older) -eq $older) { Record PASS "$P refused by the server: not tried again on the older route" }
  else { Record FAIL "$P refused by the server: not tried again on the older route" "$((Wl-Count older) - $older) more request(s) there" }
  Wl-NothingTyped "$P refused by the server: nothing is lost" $missed

  # 4. Blocked at the press; the keys are released at once.
  Wl-Set refuse=none
  Start-Sleep -Seconds 4
  Wl-Tap
  Start-Sleep -Milliseconds 1500
  $seen = Wl-Overlay 'word-limit-blocked'
  if ($seen -match 'reached your word limit') { Record PASS "$P the notice stays after the keys are released" (Wl-Shown $seen) }
  else { Record FAIL "$P the notice stays after the keys are released" "overlay showed: $(Wl-Shown $seen)" }
  $how = ''
  foreach ($i in 1..2) {   # a fresh notice for the click
    if (Log-Has 'upgrade clicked') { break }
    Start-Sleep -Seconds 3
    Wl-Tap
    Start-Sleep -Milliseconds 600
    $how = "$(W uia-press $APP_PROCESS 'Upgrade' --until-gone)"
    Wait-Until 4 { Log-Has 'upgrade clicked' } | Out-Null
  }
  if (Log-Has 'upgrade clicked') { Record PASS "$P Upgrade works" (Wl-Shown $how) }
  else { Record FAIL "$P Upgrade works" "the app logged no click; $(Wl-Shown $how)" }
  Record-OverlayClick 'Upgrade' $how
  Start-Sleep -Seconds 3
  $browser = @(Get-Process -Name msedge, chrome, firefox -ErrorAction SilentlyContinue)
  Record INFO "$P the pricing page" $(if ($browser.Count) { "$($browser[0].ProcessName) opened" } else { 'no browser opened' })
  $browser | Stop-Process -Force -ErrorAction SilentlyContinue

  # 5. They pay in the browser. Blip looks for it every 15 s, so the first press works.
  $checks = Wl-Count checks
  Wl-Set plan=pro
  $t0 = Get-Date
  if (Wait-Until 25 { (Wl-Count checks) -gt $checks }) { Record PASS "$P after Upgrade, Blip looks for the new plan by itself" "after $([int]((Get-Date) - $t0).TotalSeconds) s, no key pressed" }
  else { Record FAIL "$P after Upgrade, Blip looks for the new plan by itself" 'no plan check in 25 s' }
  # 6. What the limit had stopped can be transcribed now. (Here, while it is the newest item in History: older
  # ones are folded, without their buttons.)
  $missed = Wl-Missed
  if ($missed -gt 0) {
    W minimize 'Blip Test Target' | Out-Null          # it stays on top of every window; Focus-Target restores it
    Start-Process -FilePath $env:APP_EXE | Out-Null   # the home window to the front, as from the Start menu
    Start-Sleep -Seconds 4
    $how = "$(W uia-press $APP_PROCESS 'Retry')"
    if (Wait-Until 60 { (Wl-Missed) -lt $missed }) { Record PASS "$P Retry in History works after upgrading" "Missed items: $missed -> $(Wl-Missed)" }
    else { Record FAIL "$P Retry in History works after upgrading" "still $missed Missed items 60 s after; press: $(Wl-Shown $how)" }
  }

  # 7. The first press.
  Start-Sleep -Seconds 1
  Focus-Target; Ptt $a
  Judge "$P the first press after paying types" $a (Wait-Text 30) | Out-Null

  # 8. The speech server hasn't heard of the upgrade yet; the backend has.
  Wl-Set refuse=fused
  $older = Wl-Count older
  Focus-Target; Ptt $b
  Judge "$P just upgraded, server behind: still typed" $b (Wait-Text 40) | Out-Null
  Record INFO "$P just upgraded, server behind" "refused $(Wl-Count refused) so far, then $((Wl-Count older) - $older) request(s) on the older route"
  Wl-Set refuse=none
  $t0 = Get-Date   # no plan check can be later than this one

  # 9. The backend is down: dictation goes on. (The plan is asked at most once a minute.)
  Wl-Set plan=down
  $checks = Wl-Count checks
  while (((Get-Date) - $t0).TotalSeconds -le 62) { Start-Sleep -Seconds 3 }
  Focus-Target; Ptt $c
  Judge "$P the plan check failing blocks nobody" $c (Wait-Text 40) | Out-Null
  Record INFO "$P plan checks that failed" "$((Wl-Count checks) - $checks)"

  # 10. Hands-free, and over the limit: Upgrade is clicked while still talking, with no keys held.
  Wl-Set plan=over
  Stop-App | Out-Null; Start-Sleep -Seconds 2
  $env:BACKEND_URL = "http://127.0.0.1:$WL_PORT"; $env:GROQ_PROXY_URL = "http://127.0.0.1:$($WL_PORT + 1)"
  $up = Launch
  Remove-Item Env:BACKEND_URL, Env:GROQ_PROXY_URL -ErrorAction SilentlyContinue
  if ($up) {
    Wait-Until 30 { Key-Server-Running } | Out-Null; Start-Sleep -Seconds 12
    $missed = Wl-Missed; $clicks = Wl-LiveClicks
    $check = "$P Upgrade takes a mouse click while still talking (hands-free)"
    Focus-Target
    W keys chord ctrl+win+space | Out-Null; Start-Sleep -Milliseconds 800; Speak $a
    # The app was just started: its buttons can be found only once something has asked for them.
    foreach ($i in 1..4) { $seen = Wl-Overlay 'word-limit-handsfree'; if ($seen -match 'Upgrade') { break }; Start-Sleep -Milliseconds 700 }
    # One mouse click: the button doesn't go away here, it moves along in the longer "Saved in History" notice.
    $how = "$(W uia-press $APP_PROCESS 'Upgrade')"
    $clicked = Wait-Until 4 { (Wl-LiveClicks) -gt $clicks }
    if ($clicked -and $how -match 'mouse click') {
      Record PASS $check (Wl-Shown $how)
      $check = "$P Upgrade works in the notice after that too"
      Start-Sleep -Milliseconds 800
      $how = "$(W uia-press $APP_PROCESS 'Upgrade')"
      if (Wait-Until 4 { $l = App-Log; $l -and (Select-String -Path $l -Pattern 'upgrade clicked phase=release' -Quiet) }) { Record PASS $check (Wl-Shown $how) }
      else { Record FAIL $check "the app logged no click; $(Wl-Shown $how); overlay: $(Wl-Shown (Wl-Overlay 'word-limit-handsfree-after'))" }
    }
    elseif ($clicked) { Record FAIL $check "only without the mouse: $(Wl-Shown $how)" }
    else {
      Record FAIL $check "the app logged no click; $(Wl-Shown $how); overlay: $(Wl-Shown (Wl-Overlay 'word-limit-handsfree'))"
      W keys chord ctrl+win+space | Out-Null   # stop the recording
    }
    Wl-NothingTyped "$P clicked while talking: nothing typed, nothing lost" $missed
    Start-Sleep -Seconds 1
    Get-Process -Name msedge, chrome, firefox -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  } else { Record FAIL "$P the app starts again for the hands-free step" 'not running 30 s after launch' }

  # Back to the real servers for the rest of the test.
  Write-Host '::group::Word limit: what the app asked for (time, server, request)'
  Select-String -Path $WL_LOG -Pattern 'usage/check|transcri|429|failed' -ErrorAction SilentlyContinue | Select-Object -Last 60 | ForEach-Object { $_.Line } | Write-Host
  Write-Host '::endgroup::'
  $l = App-Log
  if ($l) {
    Write-Host '::group::Word limit: the app''s log'
    Select-String -Path $l -Pattern '\[limit\]|\[stt-timing\] client|\[paste-timing\]|dictation start failed' | Select-Object -Last 40 | ForEach-Object { $_.Line.Substring(0, [math]::Min(300, $_.Line.Length)) } | Write-Host
    Write-Host '::endgroup::'
  }
  Stop-App | Out-Null; Start-Sleep -Seconds 2
  Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue
  Launch | Out-Null
  Wait-Until 30 { Key-Server-Running } | Out-Null; Start-Sleep -Seconds 12
}
$script:WlStageDone = $false
Word-Limit-Stage
$script:WlStageDone = $true
