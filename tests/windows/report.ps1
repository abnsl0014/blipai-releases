# Writes the job summary from results.tsv, removes tokens and email addresses from every
# text file in the artifact (the repo and its artifacts are public), and fails the job
# if any check failed.
. "$PSScriptRoot/lib.ps1"

function Redact([string]$s) {
  $s = $s -replace 'eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+', '<jwt>'
  $s = $s -replace '((access_|refresh_)?token)=[^&" ]+', '$1=<redacted>'
  $s = $s -replace '(Bearer )[A-Za-z0-9._~+/-]+', '$1<redacted>'
  $s -replace '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}', '<email>'
}

$log = App-Log
if ($log) { Copy-Item $log (Join-Path $OUT 'main.log') -Force }
Get-ChildItem $OUT -File -Include *.log, *.txt, *.tsv, *.json -Recurse | ForEach-Object {
  $c = Get-Content -Raw $_.FullName
  if ($null -ne $c) { Set-Content -Path $_.FullName -Value (Redact $c) -NoNewline }
}

$lines = @(Get-Content $RESULTS | Where-Object { $_ })
$count = { param($s) @($lines | Where-Object { $_ -like "$s`t*" }).Count }
$pass = & $count 'PASS'; $fail = & $count 'FAIL'; $warn = & $count 'WARN'; $skip = & $count 'SKIP'
$os = Get-CimInstance Win32_OperatingSystem
$md = @("## Blip $env:TAG on $($os.Caption) ($env:PROCESSOR_ARCHITECTURE)", '',
        "**$pass passed, $fail failed, $warn warnings, $skip skipped.** Screenshots and redacted logs are in the run's artifact.", '',
        '| | Check | Detail |', '|---|---|---|')
foreach ($l in $lines) {
  $status, $name, $detail = $l -split "`t", 3
  $icon = switch ($status) { 'PASS' { '✅' } 'FAIL' { '❌' } { $_ -in 'WARN', 'SKIP' } { '⚠️' } default { 'ℹ️' } }
  $md += "| $icon | $name | $(($detail -replace '\|', '\|')) |"
}
Add-Content -Path $env:GITHUB_STEP_SUMMARY -Value (Redact ($md -join "`n")) -Encoding utf8
# The languages stage in one note on the run's page (also readable through GitHub's API).
$languages = @($lines | Where-Object { ($_ -split "`t")[1] -match '(?i)detector|^Auto-detect:' -and ($_ -split "`t")[1] -notmatch 'picked on the card' } | ForEach-Object { (Redact $_) -replace "`t", '  ' -replace '%', '%25' })
# Every failed check in one note: GitHub keeps only the first 10 errors of a step.
$failed = @($lines | Where-Object { ($_ -split "`t")[0] -eq 'FAIL' } | ForEach-Object { $c = (Redact $_) -split "`t"; "$($c[1]): $("$($c[2])".Substring(0, [math]::Min(160, "$($c[2])".Length)))" -replace '%', '%25' })
if ($failed.Count) { Write-Host "::notice title=All failed checks ($($failed.Count))::$($failed -join '%0A')" }
if ($languages.Count) { Write-Host "::notice title=Languages::$($languages -join '%0A')" }
$picker = @($lines | Where-Object { ($_ -split "`t")[1] -match '^Languages[:,]|picked on the card' } | ForEach-Object { (Redact $_) -replace "`t", '  ' -replace '%', '%25' })
if ($picker.Count) { Write-Host "::notice title=Languages picked::$($picker -join '%0A')" }
Write-Host "$pass passed, $fail failed, $warn warnings, $skip skipped"
if ($fail -gt 0) { exit 1 }
exit 0
