# Times one Whisper pass per setting (see whisper-cpu-bench.js) for each engine variant, model,
# recording and thread count given; by default both models on speech.wav at 2 threads (what the
# app uses on a 4-core PC) and at all threads. One process per pass, killed after 10 minutes.
# Prints RESULT or ERR lines and adds them to the job summary under $Title.
param(
  [Parameter(Mandatory)][string[]]$Variants,
  [Parameter(Mandatory)][string]$Title,
  [string[]]$Models = @('ggml-base.bin', 'ggml-large-v3-turbo-q5_0.bin'),
  [string[]]$Wavs = @('speech.wav'),
  [int[]]$Threads = @(2, [Environment]::ProcessorCount)
)
$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:RUNNER_TEMP 'bench'
Set-Location $dir
# Next to node_modules: node resolves require() from the script's folder, not the cwd.
$script = Join-Path $dir 'whisper-cpu-bench.js'
Copy-Item (Join-Path $PSScriptRoot 'whisper-cpu-bench.js') $script -Force
$rows = @()
foreach ($variant in $Variants) {
  foreach ($model in $Models) {
   foreach ($wav in $Wavs) {
    # $n, not $threads: variable names ignore case, so that would be the [int[]] parameter.
    foreach ($n in $Threads | Select-Object -Unique) {
      $p = Start-Process -FilePath node -ArgumentList "`"$script`"", $model, $wav, $n, $variant -NoNewWindow -PassThru -RedirectStandardOutput out.txt -RedirectStandardError err.txt
      $null = $p.Handle  # keeps ExitCode readable after WaitForExit
      if (-not $p.WaitForExit(600000)) { $p.Kill($true); $line = "RESULT variant=$variant model=$model wav=$wav threads=$n pass=>600000ms (killed)" }
      else {
        $line = (Get-Content out.txt | Where-Object { $_ -match '^(RESULT|ERR)' }) -join ' '
        if (-not $line) { $line = "ERR variant=$variant model=$model wav=$wav threads=$n exit=$($p.ExitCode): $((Get-Content err.txt -Tail 4) -join ' | ')" }
        # whisper.node quietly loads the default build when a variant's package is missing.
        if (Select-String -Path err.txt -Pattern 'Not found package' -Quiet) { $line = "ERR variant=$variant model=$model wav=$wav threads=${n}: its package didn't load, so this pass ran on the default build: $line" }
      }
      Write-Host $line
      $rows += $line
    }
   }
  }
}
"### $Title`n" | Add-Content $env:GITHUB_STEP_SUMMARY
"$(Get-Content (Join-Path $dir 'cpu.txt'))`n" | Add-Content $env:GITHUB_STEP_SUMMARY
$rows | ForEach-Object { "- $_" } | Add-Content $env:GITHUB_STEP_SUMMARY
