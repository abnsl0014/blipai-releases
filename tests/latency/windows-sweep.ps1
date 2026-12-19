# Latency sweep on a Windows runner (mirrors tests/latency/mac-sweep.sh): when should a
# dictation start streaming its audio?
#
# Runs after tests/windows/setup-runner.ps1, select-release.ps1 and install-app.ps1 (see
# .github/workflows/latency-sweep.yml). Signs in the test account, then for each setting
# relaunches the app with that setting and does push-to-talk dictations (hold Ctrl+Win) into
# the wtool text box, with speech played into VB-CABLE. Each release time goes to
# releases.tsv; parse.py matches it to the app's own [stt-timing] and [paste-timing] lines.
# Only timings are uploaded.
#
# Settings (env read by the app's fused-stream-upload.js):
#   batch      BLIP_STREAM_UPLOAD=0
#   stream-N   BLIP_STREAM_UPLOAD=1, BLIP_STREAM_UPLOAD_AFTER_MS=N
# Profile: fast only (the runner's own network). Windows has no built-in shaper like the
# Mac's dummynet, so the slow-network comparison is the Mac job's.
#
# Inputs (env): SETTINGS (default "batch 100 200 300 500 1000"), REPS (3)
. "$PSScriptRoot/../windows/lib.ps1"
# Python writes UTF-8 (the table has arrows); read its output as UTF-8, not the console code page.
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$env:PYTHONIOENCODING = 'utf-8'
$LAT = Join-Path $OUT 'latency'
New-Item -ItemType Directory -Force -Path $LAT | Out-Null
$RELEASES = Join-Path $LAT 'releases.tsv'
Set-Content -Path $RELEASES -Value $null -Encoding utf8
$SETTINGS = if ($env:SETTINGS) { $env:SETTINGS -split '\s+' | Where-Object { $_ } } else { @('batch', '100', '200', '300', '500', '1000') }
$REPS = if ($env:REPS) { [int]$env:REPS } else { 3 }
$SUPABASE_URL = if ($env:SUPABASE_URL) { $env:SUPABASE_URL } else { 'https://hqwmccawtepvundsgnil.supabase.co' }
$SUPABASE_KEY = if ($env:SUPABASE_KEY) { $env:SUPABASE_KEY } else { 'sb_publishable_TCu8hwzGitgxmzCu2rYHiA_6r3MImeD' }

function Now-Ms { [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() }
function Key-Server-Processes {
  @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
    Where-Object { $_.ExecutablePath -and $_.ExecutablePath -like "$env:INSTALL_DIR*" -and $_.Name -notlike 'Blip-AI*' })
}
function Key-Server-Running { [bool](Key-Server-Processes | Where-Object { $_.Name -match 'key' }) }
function Signed-In { [bool](Config-Value 'authToken') }

$PHRASES = [ordered]@{
  short  = 'Sounds good, see you tomorrow.'
  medium = 'Please send the quarterly report to the whole team before Friday afternoon.'
  long   = 'I looked at the numbers again this morning, and I think we should move the launch to next Thursday so the team has time to fix the last few bugs.'
}
Render-Speech @($PHRASES.Values)

if (Select-String -Path $RESULTS -Pattern "^FAIL`tVirtual microphone carries speech" -Quiet) {
  Record FAIL 'Sweep' "not run: this runner's virtual mic heard nothing (see 'Virtual microphone carries speech')"
  exit 0
}

# --- Sign in (as tests/windows/run-app.ps1 does) ---------------------------------------
if (-not $env:BLIP_TEST_EMAIL -or -not $env:BLIP_TEST_PASSWORD) {
  Record FAIL 'Sign in' 'the sweep needs the BLIP_TEST_EMAIL and BLIP_TEST_PASSWORD secrets'
  exit 0
}
$body = @{ email = $env:BLIP_TEST_EMAIL; password = $env:BLIP_TEST_PASSWORD } | ConvertTo-Json
try {
  $session = Invoke-RestMethod -Method Post -Uri "$SUPABASE_URL/auth/v1/token?grant_type=password" -TimeoutSec 30 `
    -Headers @{ apikey = $SUPABASE_KEY } -ContentType 'application/json' -Body $body
} catch { $session = $null; $authError = $_.ErrorDetails.Message }
if (-not $session.access_token) { Record FAIL 'Test account signs in (Supabase)' "$authError"; exit 0 }
$access = $session.access_token; $refresh = $session.refresh_token
Write-Host "::add-mask::$access"
Write-Host "::add-mask::$refresh"
New-Item -ItemType File -Force -Path (Join-Path $OUT '.signed-in') | Out-Null
Start-Process -FilePath $env:APP_EXE | Out-Null
Wait-Until 30 { App-Running } | Out-Null
Start-Sleep -Seconds 10
Start-Process "blipai://auth?token=$access&refresh_token=$refresh"
if (Wait-Until 45 { Signed-In }) { Record PASS 'Signs in' 'token saved by the app' }
else { Record FAIL 'Signs in' 'no token saved within 45 s'; exit 0 }
Start-Sleep -Seconds 3

# --- The sweep ---------------------------------------------------------------------------
function Launch-With([hashtable]$Vars) {
  Stop-App | Out-Null
  Start-Sleep -Seconds 2
  foreach ($name in 'BLIP_STREAM_UPLOAD', 'BLIP_STREAM_UPLOAD_AFTER_MS') { Remove-Item "env:$name" -ErrorAction SilentlyContinue }
  foreach ($k in $Vars.Keys) { Set-Item -Path "env:$k" -Value $Vars[$k] }   # the app inherits this process's environment
  Start-Process -FilePath $env:APP_EXE | Out-Null
  if (-not (Wait-Until 30 { App-Running })) { return $false }
  # The release test doesn't require the key-listener helper by name either: the shortcut
  # working (text arriving) is what shows keys reach the app.
  Start-Sleep -Seconds 15   # windows, key listener, mic prewarm and the connection warm-up settle
  return $true
}
function Dictate([string]$NetProfile, [string]$Setting, [string]$Phrase, [int]$Warmup) {
  Focus-Target
  W keys down ctrl | Out-Null; W keys down win | Out-Null
  Start-Sleep -Milliseconds 600
  Speak $PHRASES[$Phrase]
  Start-Sleep -Milliseconds 800
  W keys up win | Out-Null
  $released = Now-Ms   # releasing Win ends the Ctrl+Win chord
  W keys up ctrl | Out-Null
  Add-Content -Path $RELEASES -Value "$NetProfile`t$Setting`t$Phrase`t$Warmup`t$released" -Encoding utf8
  if (-not "$(Wait-Text 25)".Trim()) { Write-Host "no text for $Setting/$Phrase" }
  Start-Sleep -Milliseconds 1500
}

foreach ($s in $SETTINGS) {
  if ($s -eq 'batch') { $setting = 'batch'; $vars = @{ BLIP_STREAM_UPLOAD = '0' } }
  else { $setting = "stream-$s"; $vars = @{ BLIP_STREAM_UPLOAD = '1'; BLIP_STREAM_UPLOAD_AFTER_MS = $s } }
  if (-not (Launch-With $vars)) { Record FAIL "Launch: fast / $setting" "the app didn't start"; continue }
  Dictate 'fast' $setting 'medium' 1   # warm-up, not counted
  foreach ($rep in 1..$REPS) {
    foreach ($p in 'short', 'medium', 'long') { Dictate 'fast' $setting $p 0 }
  }
  Write-Host "done: fast / $setting"
}
Stop-App | Out-Null
try { Invoke-RestMethod -Method Post -Uri "$SUPABASE_URL/auth/v1/logout?scope=local" -TimeoutSec 30 -Headers @{ apikey = $SUPABASE_KEY; Authorization = "Bearer $access" } | Out-Null } catch { }

# --- Results: timings only ------------------------------------------------------------------
$log = App-Log
$os = (Get-CimInstance Win32_OperatingSystem).Caption -replace 'Microsoft ', ''
$platform = "windows $os"
$parse = python (Join-Path $PSScriptRoot 'parse.py') $RELEASES $log $platform (Join-Path $LAT 'records-windows.jsonl')
$parse | Set-Content (Join-Path $LAT 'parse.txt') -Encoding utf8
Write-Host $parse
Select-String -Path $log -Pattern '\[(stt|paste)-timing\]|\[stream-upload\]' | ForEach-Object { $_.Line } | Set-Content (Join-Path $LAT 'timing-lines.txt') -Encoding utf8
python (Join-Path $PSScriptRoot 'summarize.py') (Join-Path $LAT 'records-windows.jsonl') | Set-Content (Join-Path $LAT 'summary-windows.md') -Encoding utf8
"## Latency sweep: Blip $env:TAG on $platform`n" | Add-Content $env:GITHUB_STEP_SUMMARY
Get-Content (Join-Path $LAT 'summary-windows.md') -ErrorAction SilentlyContinue | Add-Content $env:GITHUB_STEP_SUMMARY
Record INFO 'Sweep' "$parse"
