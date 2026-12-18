# Dot-sourced by run-app.ps1 after the cursor stage (signed in, text box open).
# Mirrors tests/mac/long-dictation.sh: dictations over 15 s (about 20 s and 40 s) on the
# runner's own network and on a 1 Mbit/s uplink. They upload about 32 KB of audio per
# second of speech; builds with the beta stream_upload baked in (0.5.12-stream.3 and later:
# from 15 s of recording) send it while it is recorded and log upload=stream on their
# [stt-timing] line. Every other build uploads at release, and the upload checks are INFO
# for them, so the same stage measures the baseline and the change.
# Slow uplink: a Policy-based QoS throttle on traffic to proxy.tryblipai.com for one
# dictation, removed after it.

$longText = 'Good morning everyone. I wanted to share a quick update on the garden project before our meeting on Thursday. ' +
  'The new raised beds are finished, and the soil was delivered on Monday afternoon. ' +
  'We planted tomatoes, peppers, and three kinds of lettuce along the south fence, where the light is best. ' +
  'The watering schedule is now twice a day, early in the morning and again after sunset. ' +
  'Next week we still need to fix the gate, label every row, and order more mulch for the paths. ' +
  'If you can help on Saturday, please bring gloves, a hat, and plenty of water. ' +
  'Thank you all for the hard work so far, it already looks wonderful.'
$longText2 = 'Here is the plan for the community library fair next month. ' +
  "We will set up twelve tables in the main hall, with children's books near the windows and cookbooks by the door. " +
  'Volunteers arrive at eight, the doors open at ten, and we close at four in the afternoon. ' +
  'Every visitor can take two free books, and there will be a reading corner with music for younger kids. ' +
  'Please sign up for one shift on the shared sheet before Friday, and tell Maria if you can bring a folding table. ' +
  'After the fair we will donate the remaining books to the hospital and the two schools nearby. ' +
  'Thanks again for helping make this a great day for the neighborhood.'
# About 20 s each: past the 15 s mark where streaming starts, under 30 s.
$midText = 'Quick note about the team lunch on Friday. We booked a table for ten at the Italian place across the street, at half past twelve. ' +
  'Please let me know by Wednesday if you have any allergies, and whether you prefer pasta or pizza. ' +
  'If it rains, we will order in and eat in the big meeting room on the third floor instead.'
$midText2 = 'Reminder for everyone working on the website this week. The new photos are in the shared folder, sorted by page. ' +
  'Please replace the old banner on the home page first, then update the prices on the plans page. ' +
  'Send me a link to the preview before Thursday evening, and I will check it on my phone and my laptop.'

$streamBuild = App-Has '"stream_upload"'   # build-flags.json of a test build with the beta baked in
Render-Speech @($longText, $longText2, $midText, $midText2)
$len1 = (Get-Item (Speech-File $longText) -ErrorAction SilentlyContinue).Length
$len2 = (Get-Item (Speech-File $longText2) -ErrorAction SilentlyContinue).Length
$len3 = (Get-Item (Speech-File $midText) -ErrorAction SilentlyContinue).Length
$len4 = (Get-Item (Speech-File $midText2) -ErrorAction SilentlyContinue).Length
Record INFO 'Long dictation speech' "WAV files of $len1 and $len2 bytes; 20 s takes: $len3 and $len4 bytes"

function Long-Dictation([string]$Name, [string]$Text) {   # sets $script:LdWait (ms) and $script:LdLine
  $log = App-Log
  $before = if ($log) { @(Get-Content $log -ErrorAction SilentlyContinue).Count } else { 0 }
  Focus-Target
  Ptt $Text
  $typed = Wait-Text 90
  Judge $Name $Text $typed 80 | Out-Null
  $script:LdWait = if ("$typed".Trim()) { [int]((Get-Item $TARGET_FILE).LastWriteTime - $script:ReleasedAt).TotalMilliseconds } else { '-' }
  $script:LdLine = ''
  if ($log) {
    $m = Get-Content $log -ErrorAction SilentlyContinue | Select-Object -Skip $before | Select-String -SimpleMatch '[stt-timing] client=' | Select-Object -Last 1
    if ($m) { $script:LdLine = $m.Line -replace '^.*\[stt-timing\] ', '' }
  }
}
function Upload-Of([string]$Line) { if ($Line -match 'upload=(\S+)') { $Matches[1] } else { '' } }
function Judge-Upload([string]$Check, [string]$Line) {
  $up = Upload-Of $Line
  if ($streamBuild) {
    if ($up -eq 'stream') { Record PASS $Check "upload=stream: $(if ($Line -match '(sent=\S+ atRelease=\S+)') { $Matches[1] })" }
    elseif ($Line) { Record FAIL $Check "upload=$(if ($up) { $up } else { 'batch' }) (expected stream); line: $($Line.Substring(0, [math]::Min(200, $Line.Length)))" }
    else { Record FAIL $Check 'no [stt-timing] line for this dictation' }
  } else {
    Record INFO $Check "this build has no stream_upload baked in: upload=$(if ($up) { $up } else { 'batch (at release)' })"
  }
}
function Short([string]$s, [int]$n = 220) { if ($s.Length -gt $n) { $s.Substring(0, $n) } else { $s } }

# L1. Long dictation on the runner's network.
Long-Dictation 'Long dictation (over 30 s) types everything' $longText
Record INFO 'Long dictation: keys released -> text' "$script:LdWait ms; $(Short $script:LdLine)"
Judge-Upload 'Long dictation streams while recording' $script:LdLine

# M1. A 20 s dictation on the runner's network (streams from 15 s).
Long-Dictation '20 s dictation types everything' $midText
Record INFO '20 s dictation: keys released -> text' "$script:LdWait ms; $(Short $script:LdLine)"
Judge-Upload '20 s dictation streams while recording' $script:LdLine

# L2. The same on a 1 Mbit/s uplink to the transcription server.
$slowIps = @(Resolve-DnsName -Name 'proxy.tryblipai.com' -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress } | ForEach-Object { $_.IPAddress }) | Sort-Object -Unique
if (-not $slowIps) {
  Record SKIP 'Long dictation on a slow uplink (1 Mbit/s)' 'could not resolve proxy.tryblipai.com'
} else {
  $i = 0
  $made = foreach ($ip in $slowIps) {
    $i++
    $prefix = if ($ip -match ':') { "$ip/128" } else { "$ip/32" }
    try {
      New-NetQosPolicy -Name "blip-slow-$i" -IPDstPrefixMatchCondition $prefix -IPProtocolMatchCondition TCP `
        -ThrottleRateActionBitsPerSecond 1000000 -PolicyStore ActiveStore -ErrorAction Stop | Out-Null
      $prefix
    } catch { "($($prefix) not throttled: $($_.Exception.Message))" }
  }
  Record INFO 'Uplink to proxy.tryblipai.com throttled to 1 Mbit/s (QoS policy)' ($made -join ', ')
  Long-Dictation 'Long dictation on a slow uplink types everything' $longText2
  $slowLongWait = $script:LdWait; $slowLongLine = $script:LdLine
  # M2. A 20 s dictation on the same slow uplink.
  Long-Dictation '20 s dictation on a slow uplink types everything' $midText2
  Record INFO 'Slow uplink, 20 s: keys released -> text' "$script:LdWait ms; $(Short $script:LdLine)"
  Judge-Upload 'Slow uplink: 20 s dictation streams while recording' $script:LdLine
  $script:LdWait = $slowLongWait; $script:LdLine = $slowLongLine
  Get-NetQosPolicy -PolicyStore ActiveStore -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'blip-slow-*' } |
    ForEach-Object { Remove-NetQosPolicy -Name $_.Name -PolicyStore ActiveStore -Confirm:$false -ErrorAction SilentlyContinue }
  Record INFO 'Slow uplink: keys released -> text' "$script:LdWait ms; $(Short $script:LdLine)"
  # How slow the upload really was (today's upload): up KB over (client - worker) ms.
  if (-not (Upload-Of $script:LdLine) -and $script:LdLine -match 'client=(\d+)ms' ) {
    $client = [int]$Matches[1]
    if ($script:LdLine -match 'worker=(\d+)') { $worker = [int]$Matches[1] } else { $worker = 0 }
    if ($script:LdLine -match 'up=(\d+)KB') { $up = [int]$Matches[1] } else { $up = 0 }
    if ($up -and $client -gt $worker) { Record INFO 'Slow uplink: measured' ('{0:N2} Mbit/s measured on the upload' -f ($up * 8 / 1000 / (($client - $worker) / 1000))) }
  }
  Judge-Upload 'Slow uplink: long dictation streams while recording' $script:LdLine
}
