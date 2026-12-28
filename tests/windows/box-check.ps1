# Temporary: does the test's text box take a paste after being minimized? Before and after the fix.
param([string]$Source)
. "$PSScriptRoot/lib.ps1"
$fx = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319'
$refs = @('System.Windows.Forms.dll', 'System.Drawing.dll')
foreach ($dll in 'UIAutomationClient.dll', 'UIAutomationTypes.dll', 'WindowsBase.dll', 'System.Speech.dll') {
  $path = Get-ChildItem -Path $fx -Filter $dll -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName
  $refs += $(if ($path) { $path } else { $dll })
}
& (Join-Path $fx 'csc.exe') /nologo /optimize "/out:$WTOOL" ($refs | ForEach-Object { "/r:$_" }) (Join-Path $PSScriptRoot $Source)
Remove-Item "$TARGET_FILE*" -Force -ErrorAction SilentlyContinue
function Paste-Check([string]$When) {
  Set-Clipboard "pasted $When"
  W keys chord ctrl+v | Out-Null; Start-Sleep -Seconds 1
  Write-Host "$Source | $When | front: $(W fg) | box holds: '$(Get-Content -Raw $TARGET_FILE)'"
}
Focus-Target; Paste-Check 'at the start'
foreach ($i in 1..3) {
  W minimize 'Blip Test Target' | Out-Null
  Start-Process notepad; Start-Sleep -Seconds 3
  Focus-Target; Paste-Check "after being minimized, $i"
  Focus-Target; Paste-Check "straight after, $i"
}
Get-Content "$TARGET_FILE.events" | Write-Host
Get-Process wtool, notepad -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Seconds 1
