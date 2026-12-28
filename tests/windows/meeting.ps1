# Meeting notes (beta): a scripted two-person meeting, recorded and transcribed on this PC.
# Dot-sourced by run-app.ps1 after the dictation checks, while the test account is signed
# in; it uses run-app.ps1's helpers (Launch, Ui-Dump, App-Has, Stop-App). Mirrors
# tests/mac/meeting.sh:
#   1. turns meeting notes on, as Turn On in the Meetings tab does, and downloads the two
#      speech models from the URLs the app's own Download uses, into its models folder;
#   2. starts a meeting with the meeting shortcut (Win+Alt+M);
#   3. plays tests/meeting-script.json on the default output. The runner's one virtual
#      cable carries it to both of the app's channels: the call audio (loopback) and the
#      mic (CABLE Output). So the mic lines are copies of the call audio, and the check is
#      that the app marks them as echoes instead of showing every line twice;
#   4. stops with the same shortcut and follows the meeting to "done", reading the
#      Meetings tab's "Transcribing… about N min left" and "Writing notes…";
#   5. checks the saved meeting JSON and recording (tests/meeting-check.py).
# A runner has no usable GPU: the transcriber falls back from Vulkan to the CPU build,
# which is the customer's case this release fixes.

# The app log's meeting lines (and what the app saved for its next meeting) in the job log,
# redacted as report.ps1 does, so a failure can be read without downloading the artifact.
# Runs after the stage however it ended, including when a meeting never started.
function Show-MeetingLog {
  $P = 'Meeting:'
  # What the app remembered for its next meeting: the transcriber profile that worked, and
  # its speed verdict ('too-slow' from 'meeting' when even the CPU build couldn't keep up).
  foreach ($key in 'meetingNotesSpeed', 'meetingNotesGpuProfile') {
    $v = Config-Value $key
    Record INFO "$P saved $key" $(if ($null -ne $v) { ($v | ConvertTo-Json -Compress -Depth 4) } else { 'none' })
  }
  $log = App-Log
  if (-not $log) { return }
  $meetingLog = Join-Path $OUT 'meeting-log.txt'
  Select-String -Path $log -Pattern '\[Meeting|meeting|speed check' | Select-Object -Last 200 | ForEach-Object { $_.Line } | Set-Content $meetingLog
  Write-Host '::group::App log: meeting lines (last 80)'
  Get-Content $meetingLog -Tail 80 -ErrorAction SilentlyContinue | ForEach-Object {
    $_ -replace 'eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+', '<jwt>' `
       -replace '((access_|refresh_)?token)=[^&" ]+', '$1=<redacted>' `
       -replace '(Bearer )[A-Za-z0-9._~+/-]+', '$1<redacted>' `
       -replace '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}', '<email>'
  } | Write-Host
  Write-Host '::endgroup::'
  $last = Get-ChildItem (Join-Path (Split-Path (App-Config)) 'meeting-notes') -Filter 'm-*.json' -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -Last 1
  if ($last) {
    Write-Host "::group::Transcript of $($last.Name) (the test's scripted voices)"
    python (Join-Path $PSScriptRoot '..\meeting-transcript.py') $last.FullName 2>&1 | Select-Object -Last 60 | Write-Host
    Write-Host '::endgroup::'
  }
}

function Meeting-Stage {
  $P = 'Meeting:'
  $scriptJson = Join-Path $PSScriptRoot '..\meeting-script.json'
  # Look in the asar's header, which lists every packaged folder: release builds obfuscate
  # main.js, so the require('./meeting-notes/session') text isn't there to find.
  if (-not (App-Has '"meeting-notes":{"files":')) { Record SKIP "$P meeting notes" 'this version has no meeting notes'; return }
  $script:MeetingStageRan = $true
  $config = App-Config
  $userData = Split-Path $config
  $modelsDir = Join-Path $userData 'models'
  $notesDir = Join-Path $userData 'meeting-notes'
  New-Item -ItemType Directory -Force -Path $modelsDir | Out-Null

  $log = App-Log
  $beta = if ($log) { Select-String -Path $log -Pattern 'beta access:' | Select-Object -Last 1 | ForEach-Object { $_.Line -replace '^.*\] ', '' } } else { $null }
  $baked = if ($log) { Select-String -Path $log -Pattern 'TEST BUILD: beta features baked in' | Select-Object -Last 1 | ForEach-Object { $_.Line -replace '^.*TEST BUILD', 'TEST BUILD' } } else { $null }
  Record INFO "$P beta access" "$(if ($beta) { $beta } else { 'not logged' })$(if ($baked) { "; $baked" })"

  # 1. Models (models.js URLs, what the app's Download fetches).
  $models = @(
    @{ f = 'ggml-large-v3-turbo-q5_0.bin'; u = 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin'; s = 574041195 },
    @{ f = 'ggml-silero-v5.1.2.bin'; u = 'https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v5.1.2.bin'; s = 885098 })
  foreach ($m in $models) {
    $file = Join-Path $modelsDir $m.f
    $size = { if (Test-Path $file) { (Get-Item $file).Length } else { 0 } }
    if ((& $size) -ne $m.s) { Invoke-Retry { curl.exe -fsSL --max-time 900 -o $file $m.u } | Out-Null }
    if ((& $size) -eq $m.s) { Record PASS "$P speech model in place: $($m.f)" "$($m.s) bytes" }
    else { Record FAIL "$P speech model in place: $($m.f)" "download failed ($(& $size) of $($m.s) bytes)"; return }
  }

  # Turn it on (Turn On + its consent dialog save these two); the shortcut is registered
  # at launch, so stop and relaunch.
  Stop-App | Out-Null
  $turnOn = Join-Path $env:RUNNER_TEMP 'meeting-turn-on.py'
  @'
import json, sys, time
p = sys.argv[1]
cfg = json.load(open(p, encoding="utf-8"))
mn = cfg.get("meetingNotes") or {}
mn.update(enabled=True, consentAt=int(time.time() * 1000))
cfg["meetingNotes"] = mn
json.dump(cfg, open(p, "w", encoding="utf-8"))
'@ | Set-Content -Path $turnOn -Encoding utf8
  python $turnOn $config
  Record INFO "$P turned on" 'meetingNotes.enabled and consentAt set in the app''s settings, as its Turn On does'
  # The workflow's meeting_env input: one BLIP_NAME=value for the app from here on, e.g.
  # BLIP_WHISPER_VARIANT=default to time the CPU transcriber. Cleared after the stage.
  if ($env:MEETING_APP_ENV -match '^(BLIP_[A-Z0-9_]+)=([^\r\n]*)$') {
    Set-Item -Path "Env:$($Matches[1])" -Value $Matches[2]
    Record INFO "$P app environment" "$($Matches[1])=$($Matches[2]) (the run's meeting_env input)"
  } elseif ($env:MEETING_APP_ENV) {
    Record WARN "$P app environment" "meeting_env ignored: '$($env:MEETING_APP_ENV)' isn't BLIP_NAME=value"
  }
  Launch | Out-Null
  Start-Sleep -Seconds 12
  if (-not (App-Running)) { Record FAIL "$P app runs with meeting notes on" 'the app exited'; Collect-CrashReports; return }
  $ready = Select-String -Path (App-Log) -Pattern 'ready \(beta access' | Select-Object -Last 1 | ForEach-Object { $_.Line -replace '^.*ready', 'ready' }
  if ("$ready" -notmatch 'beta access: true' -and "$baked" -notmatch 'meeting_notes') {
    # Neither the test account nor this build is in the beta. Beta users run this same
    # code, so turn the beta on with the app's own override (BLIP_BETA_FEATURES) and say so.
    # A build with meeting_notes baked in must not need this: it fails below instead.
    Stop-App | Out-Null
    $env:BLIP_BETA_FEATURES = 'meeting_notes'
    Launch | Out-Null
    Remove-Item Env:BLIP_BETA_FEATURES -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 12
    if (-not (App-Running)) { Record FAIL "$P app runs with meeting notes on" 'the app exited'; Collect-CrashReports; return }
    Record INFO "$P beta access" 'from BLIP_BETA_FEATURES=meeting_notes: the test account isn''t in the beta and this build has none baked in'
    $ready = Select-String -Path (App-Log) -Pattern 'ready \(beta access' | Select-Object -Last 1 | ForEach-Object { $_.Line -replace '^.*ready', 'ready' }
  }
  if ("$ready" -match 'beta access: true, enabled: true') { Record PASS "$P turned on, with beta access" "$ready" }
  else { Record FAIL "$P turned on, with beta access" "app logged: $(if ($ready) { $ready } else { 'nothing' }); without the beta (account flag or a test build's beta_features) the shortcut does nothing"; return }

  # 3a. Two voices where the runner has them.
  $turns = @((Get-Content -Raw $scriptJson | ConvertFrom-Json).turns)
  $files = @(); $voices = @{}
  for ($i = 0; $i -lt $turns.Count; $i++) {
    $f = Join-Path $env:RUNNER_TEMP "meeting-turn-$($i + 1).wav"
    $hint = if ($turns[$i].who -eq 'them') { 'female' } else { 'male' }
    $voices[$turns[$i].who] = "$(W speak-file $f $turns[$i].text $hint)"
    $files += $f
  }
  Record INFO "$P voices" "Them: $($voices['them']); You: $($voices['you']); both played on CABLE Input, which the app hears as call audio AND as the mic"
  function Wav-Seconds([string]$f) {   # PCM WAV: data bytes / byte rate
    $b = [IO.File]::ReadAllBytes($f)
    $rate = [BitConverter]::ToInt32($b, 28)
    if ($rate -le 0) { return 0 }
    return ($b.Length - 44) / $rate
  }

  # 2. Start. From 0.5.12 the app times one transcription pass after it's turned on (its
  # speed check, logged as "speed check: …") and a PC that fails it shows "too slow"
  # instead of recording. A runner may fail it: record that, then mark the check passed
  # and start again, so the meeting still runs through the transcriber's own fallbacks.
  $meeting = $null
  foreach ($attempt in 1, 2) {
    $before = @(Get-ChildItem $notesDir -Filter 'm-*.json' -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    $logLines = @(Get-Content (App-Log) -ErrorAction SilentlyContinue).Count
    $tStart = Get-Date
    W keys chord win+alt+m | Out-Null
    Start-Sleep -Milliseconds 1500
    Ui-Dump "meeting-start-$attempt-hud"   # the HUD ("Starting meeting…", "PC too slow") goes in seconds
    $deadline = $tStart.AddSeconds(25)
    do {   # at least once, however long the dump above took
      $new = Get-ChildItem $notesDir -Filter 'm-*.json' -ErrorAction SilentlyContinue | Where-Object { $before -notcontains $_.FullName } | Sort-Object Name | Select-Object -Last 1
      if ($new -and ((python -c "import json,sys; print(json.load(open(sys.argv[1], encoding='utf-8')).get('status',''))" $new.FullName 2>$null) -eq 'recording')) { $meeting = $new.FullName }
      else { Start-Sleep -Milliseconds 500 }
    } while ((Get-Date) -lt $deadline -and -not $meeting)
    Ui-Dump "meeting-start-$attempt"
    # The backend's plan limit answers within 3 s of the start; at the limit the app shows
    # "Meeting limit reached" and discards the meeting. Every test run's meeting counts
    # toward the test account's limit, so say that plainly instead of waiting 20 minutes.
    $limit = Get-Content (App-Log) -ErrorAction SilentlyContinue | Select-Object -Skip $logLines |
      Where-Object { $_ -match 'plan limit reached' } | Select-Object -First 1
    if (-not $limit) { Start-Sleep -Seconds 4; $limit = Get-Content (App-Log) -ErrorAction SilentlyContinue | Select-Object -Skip $logLines | Where-Object { $_ -match 'plan limit reached' } | Select-Object -First 1 }
    if ($limit) {
      Record FAIL "$P the test account has meetings left" "$($limit -replace '^.*\] ', ''): the app discards every meeting until the plan's limit resets. Give the release-test account a plan with no meeting limit, then re-run"
      return
    }
    $prompt = (@(Get-Content (Join-Path $OUT "ui-meeting-start-$attempt-hud.txt"), (Join-Path $OUT "ui-meeting-start-$attempt.txt") -ErrorAction SilentlyContinue) |
      Where-Object { $_ -match '(?i)meeting|limit|slow|download|start' } | Select-Object -Unique -First 4) -join '|'
    if ($meeting) { break }
    $speed = Config-Value 'meetingNotesSpeed'
    $speedLine = Select-String -Path (App-Log) -Pattern 'speed check' -ErrorAction SilentlyContinue | Select-Object -Last 1 | ForEach-Object { $_.Line -replace '^.*speed check', 'speed check' }
    if ($attempt -eq 2) { break }
    if ($speed -and $speed.status -eq 'too-slow') {
      if ($prompt -match '(?i)too slow') { Record PASS "$P a PC that failed the speed check says so instead of recording" "$speedLine; app showed: $prompt" }
      else { Record FAIL "$P a PC that failed the speed check says so instead of recording" "$speedLine; no 'too slow' shown: $prompt" }
      Stop-App | Out-Null
      python -c "import json,sys; p=sys.argv[1]; c=json.load(open(p, encoding='utf-8')); c['meetingNotesSpeed']['status']='ok'; json.dump(c, open(p, 'w', encoding='utf-8'))" $config
      Launch | Out-Null
      Start-Sleep -Seconds 12
      Record INFO "$P speed check overridden" 'meetingNotesSpeed set to ok and the app relaunched, so the meeting runs on the transcriber''s own fallbacks'
    } else {
      # No refusal: the shortcut itself may have been missed. Say so and press it once more.
      Record WARN "$P the shortcut's first press starts a meeting" "no recording meeting within 25 s ($(if ($speedLine) { $speedLine } else { 'no speed check logged' })); app showed: $prompt. Pressing it again"
    }
  }
  if (-not $meeting) { Record FAIL "$P starts with the shortcut (Win+Alt+M)" "no recording meeting within 25 s$(if ($speedLine) { " ($speedLine)" }); app showed: $prompt"; return }
  # Timed by the meeting's own startedAt (when capture began), since the UI dumps above take
  # seconds of their own and the app rewrites the file on every save.
  $startedAt = [long](python -c "import json,sys; print(int(json.load(open(sys.argv[1], encoding='utf-8')).get('startedAt') or 0))" $meeting)
  $startMs = $startedAt - [DateTimeOffset]::new($tStart).ToUnixTimeMilliseconds()
  Record PASS "$P starts with the shortcut (Win+Alt+M)" "$(Split-Path -Leaf $meeting) recording after $startMs ms$(if ($prompt) { "; $prompt" })"

  # 3. The conversation.
  Start-Sleep -Seconds 2
  $bg = @()
  for ($i = 0; $i -lt $turns.Count; $i++) {
    $ov = [double]("$($turns[$i].overlap_with_next)" -replace '^$', '0')
    if ($ov -gt 0) {
      $bg += Start-Process -FilePath $WTOOL -ArgumentList 'play', "`"$($files[$i])`"" -PassThru -WindowStyle Hidden
      Start-Sleep -Milliseconds ([int](1000 * [math]::Max(0.5, (Wav-Seconds $files[$i]) - $ov)))
    } else {
      W play $files[$i] | Out-Null
      Start-Sleep -Milliseconds 600
    }
    $pa = [double]("$($turns[$i].pause_after)" -replace '^$', '0')
    if ($pa -gt 0) { Start-Sleep -Milliseconds ([int](1000 * $pa)) }
  }
  $bg | ForEach-Object { $_.WaitForExit(30000) | Out-Null }
  Start-Sleep -Seconds 2

  # The Meetings tab shows the progress after Stop.
  W minimize 'Blip Test Target' | Out-Null
  $tab = W uia-press $APP_PROCESS 'Meetings'
  Record INFO "$P Meetings tab opened" "$tab"

  # 4. Stop.
  $tStop = Get-Date
  W keys chord win+alt+m | Out-Null
  Start-Sleep -Milliseconds 700
  Ui-Dump 'meeting-stop'
  $stopText = (Get-Content (Join-Path $OUT 'ui-meeting-stop.txt') -ErrorAction SilentlyContinue | Where-Object { $_ -match '(?i)meeting saved|transcrib|writing notes' } | Select-Object -First 2) -join '|'
  $wallMs = [int]($tStop - $tStart).TotalMilliseconds

  # Follow it to done: the CPU build is slow, so allow 25 minutes.
  $seen = New-Object System.Collections.Generic.List[string]
  $labels = New-Object System.Collections.Generic.List[string]
  $st = ''; $tTranscribed = $null; $tDone = $null; $nextDump = Get-Date
  $deadline = (Get-Date).AddMinutes(25)
  while ((Get-Date) -lt $deadline) {
    $st = "$(python -c "import json,sys; print(json.load(open(sys.argv[1], encoding='utf-8')).get('status',''))" $meeting 2>$null)"
    if ($st -and -not $seen.Contains($st)) { $seen.Add($st); Record INFO "$P status $st" "$([int]((Get-Date) - $tStop).TotalSeconds) s after Stop" }
    if ($st -eq 'writing-notes' -and -not $tTranscribed) { $tTranscribed = Get-Date }
    if ($st -eq 'done') { $tDone = Get-Date; break }
    if ((Get-Date) -ge $nextDump -and $st -ne 'recording') {
      W uia-text $APP_PROCESS | Set-Content (Join-Path $OUT 'ui-meeting-progress.txt')
      Select-String -Path (Join-Path $OUT 'ui-meeting-progress.txt') -Pattern 'Transcribing…( about \d+ min left)?|Writing notes…' -AllMatches |
        ForEach-Object { $_.Matches } | ForEach-Object { if (-not $labels.Contains($_.Value)) { $labels.Add($_.Value) } }
      $nextDump = (Get-Date).AddSeconds(4)
    }
    Start-Sleep -Seconds 1
  }
  if ($tDone) { Record PASS "$P reaches done" "$([int]($tDone - $tStop).TotalSeconds) s after Stop (statuses: $($seen -join ', '))" }
  else { Record FAIL "$P reaches done" "still '$st' 25 min after Stop (statuses: $($seen -join ', '))" }

  if ($stopText) { Record PASS "$P 'Meeting saved' prompt on Stop" $stopText } else { Record WARN "$P 'Meeting saved' prompt on Stop" 'not read from the prompt window within 0.7 s' }
  $backlog = "$(python -c "import json,sys; print((json.load(open(sys.argv[1], encoding='utf-8')).get('stats',{}).get('stt') or {}).get('maxBacklog',0))" $meeting 2>$null)"
  $lbl = $labels -join '|'
  if ($lbl -match 'min left') { Record PASS "$P 'Transcribing… about N min left' while there's a backlog" $lbl }
  elseif ($tDone -and ($tDone - $tStop).TotalSeconds -lt 10) { Record INFO "$P 'Transcribing… about N min left' while there's a backlog" "done $([int]($tDone - $tStop).TotalSeconds) s after Stop, too soon for the test to read the tab" }
  elseif ($seen.Contains('transcribing')) { Record FAIL "$P 'Transcribing… about N min left' while there's a backlog" "status was transcribing; the tab showed: $(if ($lbl) { $lbl } else { 'nothing read' }) (max backlog $backlog)" }
  else { Record INFO "$P 'Transcribing… about N min left' while there's a backlog" "no backlog left at Stop (max backlog $backlog)" }
  if ("$lbl$stopText" -match 'Writing notes') { Record PASS "$P 'Writing notes…' after transcribing" $lbl }
  elseif ($seen.Contains('writing-notes')) { Record WARN "$P 'Writing notes…' after transcribing" 'status was writing-notes but the text wasn''t read in time (checked every ~5 s)' }
  else { Record INFO "$P 'Writing notes…' after transcribing" 'no writing-notes status seen' }

  # 5. The saved meeting (a scripted voice: nothing private in it).
  Copy-Item $meeting (Join-Path $OUT ("meeting-" + (Split-Path -Leaf $meeting))) -ErrorAction SilentlyContinue
  $timings = Join-Path $OUT 'meeting-timings.txt'
  $tsv = python (Join-Path $PSScriptRoot '..\meeting-check.py') $meeting $scriptJson --platform windows --wall-ms $wallMs `
    --audio ($meeting -replace '\.json$', '.mp3') --timings $timings 2> (Join-Path $OUT 'meeting-check.err')
  foreach ($line in @($tsv)) {
    $p = "$line" -split "`t", 3
    if ($p.Count -ge 2) { Record $p[0] $p[1] $(if ($p.Count -ge 3) { $p[2] } else { '' }) }
  }
  $err = Get-Content (Join-Path $OUT 'meeting-check.err') -ErrorAction SilentlyContinue
  if ($err) { Record FAIL "$P meeting check ran" (($err | Select-Object -Last 2) -join ' ') }
  $os = (Get-CimInstance Win32_OperatingSystem).Caption
  $summary = @("### Meeting notes timings ($os)", '', '| | |', '|---|---|',
    "| Start key to stop key | $([int]($wallMs / 1000)) s |",
    "| Stop to transcribed | $(if ($tTranscribed) { "$([int]($tTranscribed - $tStop).TotalSeconds) s" } else { '-' }) |",
    "| Stop to done (notes) | $(if ($tDone) { "$([int]($tDone - $tStop).TotalSeconds) s" } else { '-' }) |")
  if (Test-Path $timings) { $summary += Get-Content $timings | ForEach-Object { $k, $v = $_ -split '=', 2; "| $k | $v |" } }
  $summary | Set-Content (Join-Path $OUT 'meeting-summary.md')
  if ($env:GITHUB_STEP_SUMMARY) { $summary | Add-Content $env:GITHUB_STEP_SUMMARY }
}
$script:MeetingStageRan = $false
try { Meeting-Stage }
finally {
  if ($env:MEETING_APP_ENV -match '^(BLIP_[A-Z0-9_]+)=') { Remove-Item -Path "Env:$($Matches[1])" -ErrorAction SilentlyContinue }
  if ($script:MeetingStageRan) { Show-MeetingLog }
}
