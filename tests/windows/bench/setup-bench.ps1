# Sets up $env:RUNNER_TEMP\bench for the Whisper CPU benchmark: the engine packages the app
# ships (@fugood/whisper.node 1.0.22 with its CPU and Vulkan builds), the two models (the URLs
# in the app's models.js) and 10 s of speech, 16 kHz mono, in Windows' own voice.
$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:RUNNER_TEMP 'bench'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
Set-Location $dir
npm init -y | Out-Null
npm install --no-audit --no-fund @fugood/whisper.node@1.0.22 @fugood/node-whisper-win32-x64@1.0.22 @fugood/node-whisper-win32-x64-vulkan@1.0.22
if ($LASTEXITCODE) { throw "npm install failed ($LASTEXITCODE)" }

foreach ($m in 'ggml-base.bin', 'ggml-large-v3-turbo-q5_0.bin') {
  curl.exe -fsSL -o $m "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$m"
  if ($LASTEXITCODE) { throw "download of $m failed ($LASTEXITCODE)" }
}
Get-ChildItem *.bin | ForEach-Object { "$($_.Name) $($_.Length)" }

Add-Type -AssemblyName System.Speech
$s = New-Object System.Speech.Synthesis.SpeechSynthesizer
$fmt = New-Object System.Speech.AudioFormat.SpeechAudioFormatInfo(16000, [System.Speech.AudioFormat.AudioBitsPerSample]::Sixteen, [System.Speech.AudioFormat.AudioChannel]::Mono)
$s.SetOutputToWaveFile((Join-Path $dir 'speech.wav'), $fmt)
$s.Speak('The beta found forty two bugs, and Maria will own the fixes. I think we should move the launch to next week. Right, the new launch date is Thursday, March twelfth.')
$s.Dispose()
"speech.wav $((Get-Item (Join-Path $dir 'speech.wav')).Length) bytes"

# What the CPU offers (.NET reads CPUID), to compare with what each engine build uses.
$x86 = [System.Runtime.Intrinsics.X86.Avx2].Assembly
$cpuName = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim()
$flags = foreach ($n in 'Sse3', 'Ssse3', 'Avx', 'Avx2', 'Fma', 'Avx512F') {
  "$n=$([bool]($x86.GetType("System.Runtime.Intrinsics.X86.$n").GetProperty('IsSupported').GetValue($null)))"
}
"CPU: $cpuName, $([Environment]::ProcessorCount) logical CPUs; $($flags -join ' ')" | Tee-Object (Join-Path $dir 'cpu.txt')
