# Windows release test

`.github/workflows/windows-release-test.yml` tests a Blip AI Windows release on GitHub's
Windows runners (Windows Server 2025 and 2022), the way a user gets it. It downloads the
installer from this repo, installs it silently, launches it, signs in, dictates into a
text box and quits. It also checks the files the auto-updater uses.

It costs nothing on this public repo. It runs at the same times as the Mac test (a release
is published, **Run workflow** by hand with an optional tag, or a change to
`tests/windows/**` with a `Test-tag: v0.5.10` line in the commit message), and it needs the
same two secrets, `BLIP_TEST_EMAIL` and `BLIP_TEST_PASSWORD`: see
[the Mac README](../mac/README.md) for both. The same privacy rules apply: screenshots taken
after sign-in stay on the runner, and emails and tokens are removed from uploaded logs.

## What it checks

| Step | Script | Checks |
|---|---|---|
| Runner setup | `setup-runner.ps1` | Builds the helper tool (`wtool.cs`). Installs VB-CABLE, makes it the default playback and recording device, and checks that speech played on it comes back on the mic. Synthetic Ctrl+Win+Space reaches a low-level keyboard hook. |
| Release files | `select-release.ps1` | Downloads `Blip-AI-Setup-<version>.exe`, its blockmap and `latest.yml`. |
| Updater files | `verify-release.ps1` | `latest.yml` names this version; its files are on the release with that size and sha512; the blockmap for differential updates is there. An unsigned installer is a warning. |
| Update path and install | `install-app.ps1` | On the latest published release: installs the previous one, launches it, and checks that its updater is offered this version. Then installs this release with `/S` (per user, no admin), and checks the version, signature, Installed apps entry, Start menu and desktop shortcuts and `WinKeyServer.exe`. A failed installer is retried once; each failure is a warning with the crash Windows logged. |
| The app | `run-app.ps1` | See below. |
| Cursor-aware first letter | `cursor-case.ps1` (from `run-app.ps1`), `wtool caret` | See "Cursor-aware first letter" below. |
| Languages | `languages.ps1` (from `run-app.ps1`), `../languages/` | Dictation in five languages on Auto-detect, and the app's language detector on its own. See `../languages/README.md`. |
| Meeting notes | `meeting.ps1` (from `run-app.ps1`), `../meeting-check.py`, `../meeting-transcript.py`, `../meeting-script.json` | See "Meeting notes" below. |
| Language flag | `language-flag.ps1` (from `run-app.ps1`), `../pill-flag.py` | With two Quick switch languages the active one's flag sits in a circle left of the pill for the whole dictation: a real dictation with a screenshot 1 s in, one 3 s later and one when the pill is gone, compared there. With one language there is no color there. Both dictations must type their text. |
| Call detection | `call-detect.ps1` (from `run-app.ps1`), `../call-detect.py` | See "Call detection" below. |
| Report | `report.ps1` | The job summary; fails the job if any check failed. |

`run-app.ps1` checks, in order:

1. **First launch.** The app starts, stays up and shows onboarding; the `blipai://` link is
   registered; on the latest release, the update check finds nothing newer.
2. **Sign-in** through the `blipai://auth` link, then a relaunch signed in.
3. **Dictation into a text box:** push-to-talk (hold Ctrl+Win), hands-free (Ctrl+Win+Space),
   filler words left out, Esc cancels, Paste last transcript (Shift+Alt+Z), and history.
   On 0.5.10+: a failed transcription (the transcription servers blocked by the firewall
   for a moment) becomes a **Missed** item whose Save audio and Retry work; a silent mic
   shows "No sound" and its **Open Settings** opens the microphone settings.
4. **Session ended (0.5.10+).** With the session ended on the server and an expired token
   in the app, the shortcut shows "You're signed out", and **Sign in** starts signing in.
5. **Quit**, the key listener exits, and relaunching with the ended session shows sign-in.

The **App version** check compares the exe's file version with the release. A Windows file
version holds only numbers, so for a pre-release tag (`v0.5.12-beta.1`) it compares the
numeric part (0.5.12), and checks the full version in the app's own `package.json` inside
`app.asar` and on the Installed apps entry.

### Cursor-aware first letter

`cursor-case.ps1` (0.5.12-rc.6+; older versions SKIP). The Windows app has no cursor reader
yet, so its `[stt-timing]` line must say `cursor=unknown` and the Worker guesses from the
words: "Hello there." keeps its capital, "and then we" starts lowercase. The first letter is
judged only when the Worker reports its verdict (`case=…`); before it is deployed, INFO.
Then an INFO probe with `wtool caret`: what UI Automation sees just before the cursor in
Notepad and in Chrome (a textarea and a contenteditable box), the input a Windows reader
would need (`uia-caret-probe.txt`).

### Call detection

`call-detect.ps1` runs after the meeting notes check, on 0.5.14 and later: the same steps as on
the Mac (see [the Mac README](../mac/README.md#call-detection)). It also checks that the popup
doesn't become the front window, and that the first real mouse click on "Start notes" counts,
since Windows drops real clicks on some windows that can't take the focus.

### Word limit

`word-limit.ps1` (0.5.14+): the same steps as the Mac's (see [the Mac README](../mac/README.md#word-limit)),
with the same stand-in server. Upgrade is clicked with the mouse and then, if that does nothing, with a
click posted to the window; "Overlay's 'Upgrade' button takes a mouse click" says which one worked.

### Meeting notes

`meeting.ps1` runs after the dictation checks; it is the Windows half of the Mac test's
meeting check (see [the Mac README](../mac/README.md#meeting-notes) for the steps and the
limits), with Win+Alt+M as the shortcut, a 25-minute wait for done, and two differences
that come from the runner:

- **One cable for both channels.** Everything plays on CABLE Input, which the app records
  as the call's audio (loopback) and which also comes back on the mic. So the mic lines
  are copies of the call audio, and the check is that the app marks them as echoes and
  shows each line once, rather than "your side is transcribed".
- **No GPU.** The transcriber's Vulkan build loads in about a second on the runner, but
  its passes hang. On v0.5.12-beta.1 every pass hit the 180 s timeout and the meeting
  gave up after four, still on Vulkan, which is what the app's fallback to the CPU build
  has to handle (the case of customers on PCs without a usable GPU). The timings show what
  the fallback costs.

**Run workflow** also takes `meeting_env`: one `BLIP_NAME=value` the app gets for the
meeting check, e.g. `BLIP_WHISPER_VARIANT=default` to run the transcriber on the CPU build
from the start and time it. The app's meeting log lines are printed in the job log
(redacted), as well as saved in the artifact.

For the overlay's buttons (Open Settings, Sign in) it also checks that a real mouse
click works, separately from what the button does: the test clicks twice with the mouse,
then posts the same click straight to the window, which skips Windows' mouse-activation
step. On v0.5.10 only the posted click worked, on both runners: the page handles the
click, but the real clicks were dropped before it. That check fails until someone
confirms with a mouse on a real PC either way.

If the runner's virtual mic hears nothing, the dictation checks are skipped with that
reason rather than failed one by one.

## How it stands in for a person

- **Microphone.** The runner has no sound card. VB-CABLE's "CABLE Input" is the default
  output and "CABLE Output" the default mic, so what plays comes back as the mic. Phrases
  are synthesized with Windows' own voice and played by `wtool play`.
- **Two of the app's settings differ from a new install**, because the runner's only
  speaker is wired into its mic: "mute system audio while dictating" is off (it would
  silence the test's voice) and the app's sound effects are off (its start chime would be
  heard as the mic picking up sound). The report says so.
- **Keyboard and mouse.** `wtool keys` sends key presses with `SendInput`, as a keyboard
  does; Blip's `WinKeyServer` hook sees them as real. Buttons are clicked with the mouse
  at their position from UI Automation, after the pointer moves onto them (the test's
  text box, which stays on top, is minimized first when a home-window button is clicked).
- **Where the text goes.** `wtool target` is a window with a text box that mirrors its text
  to a file, and logs the keys and focus changes it gets (`target-box-events.txt` in the
  artifact). Before each dictation the test brings it to the front and checks that it is
  the front window.

## Limits

- Windows Server, not Windows 11, and no real audio hardware: sleep and wake, Bluetooth
  and USB mics, and speaker or mic changes aren't covered (the Mac test covers device
  changes).
- The installer and app are tested as published: unsigned builds are reported as warnings.

## Whisper CPU benchmark

`.github/workflows/whisper-cpu-bench.yml` times one transcription pass of speech on a
runner's CPU, with the base and turbo-q5 models, at 2 threads and at all threads, killing a pass
after 10 minutes. It answers how slow meeting transcription is on a PC with no usable GPU.
`bench/setup-bench.ps1` installs the engine packages, downloads the models, makes the speech and
logs what the CPU supports; `bench/run-bench.ps1` runs `bench/whisper-cpu-bench.js` once per
setting. Results are in the job log and summary.

- **shipped**: the engine packages the app ships (`@fugood/whisper.node` 1.0.22), its CPU and
  Vulkan builds. Their win32-x64 builds use SSE2 only, with no AVX2, FMA or F16C kernels, and on
  a 4-CPU runner take about 30x the audio's length for turbo q5 and 2x for base (run 47982155591).
- **build**: whisper.node built from source (its default branch; 1.0.22 has no tag) twice, with
  AVX, AVX2, FMA, F16C and BMI2 turned on and with them off as the control, each loaded as a
  variant package (`@fugood/node-whisper-win32-x64-avx2`, `-sse2`). The AVX2 build also times
  ggml-small-q5_1 and `speech-28s.wav`, one full meeting pack. Run 47986357932: the AVX2 build was
  about 9x faster than the shipped build for turbo q5 and 12x for base.

A push that changes the benchmark runs the source builds (a branch's workflow can't be started
by hand). Run by hand once it's on the default branch to time the shipped builds too.
