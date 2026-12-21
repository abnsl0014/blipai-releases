# Screenshots for the install guide on blipai.app/download: Windows.
#
# install-app.ps1 installs silently (/S), which skips everything a person sees. This opens the
# installer the way a downloaded file opens: from the Downloads folder, marked as coming from
# the internet (Zone.Identifier), with the "open" verb a double-click uses. So Windows shows
# what a user gets: SmartScreen's "Windows protected your PC" if it warns, then each page of
# the installer wizard, which the test clicks through the way the guide says.
#
# Nothing here signs in, so every screenshot is safe in the public artifact. Run by
# .github/workflows/website-screenshots.yml after setup-runner.ps1 and select-release.ps1.
. "$PSScriptRoot/../windows/lib.ps1"

$shots = Join-Path $OUT 'screens'
function Shot([string]$Name) {
  W screenshot (Join-Path $shots "$Name.png") | Out-Null
  Write-Host "screenshot $Name"
}
function Dump([string]$Process, [string]$Name) {
  (W uia-text $Process) | Set-Content -Path (Join-Path $OUT "uia-$Name.txt") -Encoding utf8
}
function Open-AsDoubleClick([string]$Folder, [string]$Name) {
  # The shell's "open" verb, as a double-click in Explorer. It doesn't return while
  # SmartScreen's prompt is up, so it runs in a job and the script watches the screen.
  Start-Job -ScriptBlock {
    param($f, $n) (New-Object -ComObject Shell.Application).Namespace($f).ParseName($n).InvokeVerb('open')
  } -ArgumentList $Folder, $Name | Out-Null
}
function Visible([string]$Process) {
  # A titled top-level window (wtool), or any main window (SmartScreen's may have no title).
  [bool]((W windows $Process) -join '') -or
    [bool](Get-Process -Name $Process -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 })
}

# --- the download, as a browser leaves it ---------------------------------------------
$downloads = Join-Path $env:USERPROFILE 'Downloads'
New-Item -ItemType Directory -Force -Path $downloads | Out-Null
$name = Split-Path $env:SETUP -Leaf
$exe = Join-Path $downloads $name
Copy-Item -Path $env:SETUP -Destination $exe -Force
$zone = "[ZoneTransfer]`r`nZoneId=3`r`nReferrerUrl=https://www.blipai.app/download`r`nHostUrl=https://github.com/abnsl0014/blipai-releases/releases/download/$env:TAG/$name"
Set-Content -Path $exe -Stream Zone.Identifier -Value $zone
Record INFO 'Installer in Downloads, marked as downloaded' "$exe; $((Get-Content -Path $exe -Stream Zone.Identifier) -join ' ')"

# SmartScreen as a Windows 10 or 11 PC has it out of the box ("Check apps and files": Warn).
# Server runners may have it off; record what was there before turning it on.
$sysPolicy = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'
$explorer = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer'
$before = "policy EnableSmartScreen=$((Get-ItemProperty $sysPolicy -ErrorAction SilentlyContinue).EnableSmartScreen), " +
  "ShellSmartScreenLevel=$((Get-ItemProperty $sysPolicy -ErrorAction SilentlyContinue).ShellSmartScreenLevel), " +
  "SmartScreenEnabled=$((Get-ItemProperty $explorer -ErrorAction SilentlyContinue).SmartScreenEnabled)"
New-Item -Path $sysPolicy -Force -ErrorAction SilentlyContinue | Out-Null
Set-ItemProperty -Path $sysPolicy -Name EnableSmartScreen -Value 1 -Type DWord
Set-ItemProperty -Path $sysPolicy -Name ShellSmartScreenLevel -Value 'Warn' -Type String
Set-ItemProperty -Path $explorer -Name SmartScreenEnabled -Value 'Warn' -Type String
Record INFO 'SmartScreen set to Warn (a PC default)' "before: $before; smartscreen.exe: $(Test-Path "$env:WINDIR\System32\smartscreen.exe")"

# --- 1. the Downloads folder --------------------------------------------------------------
(New-Object -ComObject Shell.Application).MinimizeAll()   # the runner's consoles out of the picture
Start-Sleep -Seconds 2
Start-Process explorer.exe -ArgumentList "`"$downloads`""
Start-Sleep -Seconds 5
Shot '01-downloads'

# --- 2. open it, as a double-click does ---------------------------------------------------
$setupProc = [IO.Path]::GetFileNameWithoutExtension($name)
Open-AsDoubleClick $downloads $name
$warned = Wait-Until 40 { (Visible 'smartscreen') -or (Get-Process -Name $setupProc -ErrorAction SilentlyContinue) }
if (Visible 'smartscreen') {
  Start-Sleep -Seconds 2
  Shot '02-smartscreen'
  Dump 'smartscreen' 'smartscreen'
  Record INFO 'SmartScreen warns on the downloaded installer' ((Get-Content (Join-Path $OUT 'uia-smartscreen.txt')) -join ' | ')
  W uia-press smartscreen 'More info' | Out-Null
  Start-Sleep -Seconds 2
  Shot '03-smartscreen-more-info'
  Dump 'smartscreen' 'smartscreen-more-info'
  Record INFO 'SmartScreen after More info' ((Get-Content (Join-Path $OUT 'uia-smartscreen-more-info.txt')) -join ' | ')
  W uia-press smartscreen 'Run anyway' | Out-Null
} elseif ($warned) {
  Record INFO 'SmartScreen warns on the downloaded installer' 'no: the installer started straight away'
} else {
  Record WARN 'Installer opens from Downloads' "neither SmartScreen nor $setupProc within 40 s"
}

# --- 3. the installer: a wizard (who to install for, then Install, then Finish) --------------
# Each page is pictured once, then the test clicks the button the guide tells people to click.
if (Wait-Until 30 { Get-Process -Name $setupProc -ErrorAction SilentlyContinue }) {
  $pages = @(); $last = ''; $n = 0
  for ($i = 0; $i -lt 60 -and (Get-Process -Name $setupProc -ErrorAction SilentlyContinue); $i++) {
    Start-Sleep -Seconds 2
    $lines = @(W uia-text $setupProc | ForEach-Object { "$_".Trim() })
    $title = $lines | Where-Object { $_ -match '^(Choose|Installing|Completing|Installation|Welcome)' } | Select-Object -First 1
    if (-not $title) { continue }
    if ($title -ne $last) {
      $last = $title; $n++; $pages += $title
      Shot ('04-installer-{0:d2}' -f $n)
      $lines | Set-Content -Path (Join-Path $OUT ('uia-installer-{0:d2}.txt' -f $n)) -Encoding utf8
    } elseif ($title -match '^Installing') { continue }   # the progress page: nothing to click
    # The page's button (pressed again on the next pass if the page didn't move on).
    foreach ($button in 'Finish', 'Install', 'Next >') {
      if ($lines -contains $button) { W uia-press $setupProc $button | Out-Null; break }
    }
  }
  $done = Wait-Until 120 { -not (Get-Process -Name $setupProc -ErrorAction SilentlyContinue) }
  Record INFO 'Installer pages' "finished: $done; $($pages -join ' → ')"
} else {
  Record WARN 'Installer ran with its window' "no $setupProc process after Run anyway"
}

# --- 4. first launch (the installer starts the app when it's done) -----------------------
if (-not (Wait-Until 45 { App-Running })) {
  $app = Get-ChildItem -Path (Join-Path $env:LOCALAPPDATA 'Programs') -Filter "$APP_PROCESS.exe" -Recurse -Depth 2 -ErrorAction SilentlyContinue | Select-Object -First 1
  Record INFO 'App started by the installer' "no; starting $($app.FullName)"
  if ($app) { Start-Process -FilePath $app.FullName }
  Wait-Until 30 { App-Running } | Out-Null
}
Start-Sleep -Seconds 12
Shot '05-first-launch'
Dump $APP_PROCESS 'first-launch'
Record INFO 'First launch' "windows: $(App-Windows)"

Get-Process -Name $APP_PROCESS, WinKeyServer -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

# --- 5. control: does SmartScreen warn on this runner at all? ----------------------------
# A never-seen, unsigned program, marked as downloaded the same way. If SmartScreen stops
# this one but not Blip's installer, Blip's signed installer has earned reputation; if it
# stops neither, this runner's SmartScreen is off and says nothing about real PCs.
$control = Join-Path $downloads 'blip-smartscreen-control.exe'
$src = Join-Path $env:RUNNER_TEMP 'control.cs'
Set-Content -Path $src -Value 'public static class P { public static void Main() { System.Threading.Thread.Sleep(5000); } }'
& (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe') /nologo "/out:$control" $src | Out-Null
Set-Content -Path $control -Stream Zone.Identifier -Value "[ZoneTransfer]`r`nZoneId=3`r`nHostUrl=https://example.com/blip-smartscreen-control.exe"
Open-AsDoubleClick $downloads 'blip-smartscreen-control.exe'
$stopped = Wait-Until 30 { (Visible 'smartscreen') -or (Get-Process -Name 'blip-smartscreen-control' -ErrorAction SilentlyContinue) }
if (Visible 'smartscreen') {
  Start-Sleep -Seconds 2
  Shot '06-smartscreen-control'
  Dump 'smartscreen' 'smartscreen-control'
  W uia-press smartscreen 'More info' | Out-Null
  Start-Sleep -Seconds 2
  Shot '07-smartscreen-control-more-info'
  Record INFO 'SmartScreen control (an unknown unsigned program)' "warned: $((Get-Content (Join-Path $OUT 'uia-smartscreen-control.txt')) -join ' | ')"
} elseif ($stopped) {
  Record INFO 'SmartScreen control (an unknown unsigned program)' 'not warned: it ran, so SmartScreen is off on this runner'
} else {
  Shot '06-smartscreen-control-neither'   # whatever is on screen instead
  Record INFO 'SmartScreen control (an unknown unsigned program)' 'neither a warning nor the program within 30 s'
}
Get-Process -Name smartscreen, 'blip-smartscreen-control' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Get-Job | Stop-Job -PassThru | Remove-Job -Force
