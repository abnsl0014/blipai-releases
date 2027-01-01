# Linux release test

`.github/workflows/linux-release-test.yml` tests a Blip AI Linux release the way a user gets
it, on every distro the website's Linux guide names and both session types:

| Distro | Where it runs | Sessions |
|---|---|---|
| Ubuntu 24.04 | GitHub's Ubuntu 24.04 runner | X11, Wayland |
| Ubuntu 22.04 | GitHub's Ubuntu 22.04 runner | X11, Wayland |
| Debian 13 | `debian:trixie` container on an Ubuntu runner | X11, Wayland |
| Debian 12 | `debian:bookworm` container on an Ubuntu runner | X11, Wayland |
| Fedora 42 | `fedora:42` container on an Ubuntu runner | X11, Wayland |
| Arch | `archlinux:latest` container on an Ubuntu runner | X11, Wayland |
| Ubuntu 24.04 | GitHub's Ubuntu 24.04 runner | GNOME (Wayland) |
| Fedora 42 | `fedora:42` container on an Ubuntu runner | GNOME (Wayland), KDE Plasma (Wayland) |

X11 runs Openbox and Wayland runs Sway (the wlroots path, where the app types with `wtype`).
GNOME and KDE Plasma, the default desktops of Ubuntu, Debian, Fedora Workstation, Fedora KDE and
Kubuntu, have jobs of their own (`gnome` and `kde` in the matrix's `desktop`): there the app
pastes through the desktop's RemoteDesktop portal after asking for it in onboarding (see
[GNOME and KDE](#gnome-and-kde)).

The containers run privileged with the runner's `/dev`, so FUSE, `/dev/uinput` and the input
devices the app reads on Wayland work as on a normal install. They share the runner's kernel.

It costs nothing on this public repo. It runs at the same times as the Mac and Windows tests
(a release is published, **Run workflow** by hand with an optional tag, or a change to
`tests/linux/**` with a `Test-tag: v0.5.10` line in the commit message), and it needs the same
two secrets, `BLIP_TEST_EMAIL` and `BLIP_TEST_PASSWORD` (see [the Mac README](../mac/README.md)).
Screenshots taken after sign-in stay on the runner, and emails and tokens are removed from the
uploaded logs.

Four of the jobs also test meeting notes (0.5.12 and later): see [Meeting notes](#meeting-notes).

## What it checks

| Step | Script | Checks |
|---|---|---|
| The voice | workflow `voice` job | macOS's `say` speaks `phrases.txt` into WAV files (the Mac test's voice), and the meeting's turns (`../meeting-script.json`) as `meeting-<sha1>.wav` in the Mac meeting test's voices. |
| The voice, reused | workflow `speech` job, `reuse-speech.sh` | Takes the files from an earlier run when it has every text (they are named by the text), so no Mac is needed. |
| Self-check | `selfcheck.sh` | The test's own helpers, before anything runs: `version_at_least`, which gates the meeting stage. |
| Release files | `select-release.sh` | Downloads `Blip-AI-<version>.AppImage` (what `/download/linux` points to) and `latest-linux.yml`. |
| Updater files | `verify-release.sh` | `latest-linux.yml` names this version; the AppImage has the size and sha512 it gives; it's an x86_64 executable. |
| Runner setup | `setup-runner.sh`, `session.sh` | The display (X11: Xvfb + Openbox; Wayland: headless Sway with XWayland, the guide's wlroots path), PulseAudio with a virtual mic, the accessibility bus, the test's text box, and the guide's Wayland step: the user joins the `input` group. |
| Install | `install-app.sh` | Whether the AppImage mounts itself (FUSE) as downloaded, and after the guide's `libfuse2` fix if not. On the latest release, the previous release is offered this update. Then `~/.local/bin/BlipAI.AppImage`, as the guide says. |
| The app | `run-app.sh` | See below. |
| Languages | `languages.sh` (from `run-app.sh`), `../languages/` | Dictation in five languages on Auto-detect, and the app's language detector on its own. See `../languages/README.md`. |
| Report | `report.sh` | The job summary; fails the job if any check failed. |

`run-app.sh` checks, in order:

1. **First launch.** The app starts and stays up (if Chromium's sandbox stops it, as Ubuntu
   24.04's AppArmor limit on user namespaces does, that's a failure, and the test lifts the
   limit and goes on), shows onboarding, registers the `blipai://` handler and the `blip-ai`
   command, and checks for updates. On X11 it also runs the app's hotkey helper
   (`X11KeyServer`) on its own, which fails where the distro's glibc is older than the helper
   was built for.
2. **Sign-in** through the `blipai://auth` link, opened with `xdg-open` as Chrome would, then
   with `gio open` (GNOME, Firefox) if that fails.
3. **Relaunch signed in.** After the first dictation, the key listener is checked: on X11,
   `X11KeyServer`; on Wayland, the app holding `/dev/input` devices open.
4. **Dictation into the text box:** push-to-talk (hold Ctrl+Super), hands-free
   (Ctrl+Super+Space), filler words, Esc, Paste last transcript (Shift+Alt+Z), a failed
   transcription kept as a Missed item with Save audio and Retry, and history.
   Then, on the meeting jobs, **meeting notes** (`meeting.sh`, below) and **call detection**
   (`call-detect.sh`, below).
5. **Session ended** while the app runs: the "You're signed out" notice where the build has it,
   otherwise what the overlay shows.
6. **Quit** (SIGTERM, as at logout): the app, its key listener and its AppImage mount go away,
   and relaunching with the ended session asks to sign in.

## Word limit

`../word-limit.sh` (0.5.14+) runs on every job, before the session-ended step: the same steps as on the
Mac (see [the Mac README](../mac/README.md#word-limit)). Upgrade is clicked with the mouse on X11 and
through AT-SPI on Wayland.

## Meeting notes

`meeting.sh` (sourced by `run-app.sh` after the dictation checks) tests the meeting notes beta
end to end, as `tests/mac/meeting.sh` and `tests/windows/meeting.ps1` do on the other platforms.
It runs on five jobs, the ones whose matrix entry has `meeting: true` (`MEETING=1`):

| Job | Why |
|---|---|
| `ubuntu-24.04-x11` | X11: the shortcut through the app's X11 key grab and its key listener |
| `ubuntu-24.04-wayland` | Sway: the shortcut only through the app's `/dev/input` reader (Electron's global shortcuts see no keys on a headless wlroots desktop) |
| `ubuntu-22.04-x11` | An older glibc and PulseAudio, for the AppImage's own whisper.cpp engines |
| `fedora-42-gnome` | GNOME on Wayland, in a container: a desktop with its own Super shortcuts |
| `ubuntu-24.04-gnome` | GNOME on Wayland with Chrome, for call detection where window titles are hidden |

Elsewhere it records one INFO line and does nothing. It skips builds older than 0.5.12, comparing
only the numbers, so 0.5.12's prereleases (`0.5.12-rc.1`, `-beta.N`) count as 0.5.12
(`version_at_least` in `lib.sh`, tested by `selfcheck.sh`), and fails a 0.5.12 build whose
`app.asar` has no `meeting-notes` folder.

1. **Turn on.** Sets `meetingNotes.enabled` and `consentAt` in the app's settings, as the Meetings
   tab's Turn On does (its consent dialog is a GTK message box AT-SPI can't press), and relaunches.
   If neither the test account nor the build is in the beta, it relaunches with the app's own
   `BLIP_BETA_FEATURES=meeting_notes` and says so.
2. **The model.** Presses Super+Alt+M before the model is there, as someone who just turned it on
   does: the app says "Getting meeting notes ready" and downloads the model its Automatic setting
   picks (Small q5 with AVX2 and 6+ CPUs, else Base q5; a 4-vCPU runner gets Base) and the Silero
   VAD. Then it waits for the app's speed check. Up to 10 minutes for the download and 3 for the
   speed check.
3. **The meeting.** Super+Alt+M starts it (a new meeting file says `recording` within 25 s; one more
   press if not). The turns of `../meeting-script.json` play as in the Mac test: "Them" on the
   default output, which the app records as the call's audio (`parec` on its monitor), and "You"
   into the virtual mic's sink. A silent stream is held on the default output for the whole
   meeting, as a call app holds one: the app's call-audio capture follows whichever output has a
   stream when the default has none, so without it every "You" turn would have pulled the capture
   onto the mic's sink.
4. **Stop and follow.** Super+Alt+M stops it (not recording within 10 s), then the test follows the
   meeting to `done` (transcript, then AI notes), up to 25 minutes, as on Windows. It reads the
   "Meeting saved" prompt and the Meetings tab's "Finishing the transcript…" and "Writing notes…"
   along the way, and checks that the app transcribed on the AppImage's CPU engine for this
   processor (`whisper-engines/linux-x64-avx2` on a runner).
5. **Check.** `../meeting-check.py --platform linux` checks the saved meeting with the same bars as
   the Mac and Windows: Them's words at least 70% on the call channel, You's at least 70% on the mic
   channel, 85% of the whole script and 60% of every turn, the planted date, number and owner in the
   transcript and the notes, the reply that repeats the other side's words shown (70%), and a
   recording within 3 s of the time between the start and stop keys. ffmpeg (installed on these jobs)
   reads the recording. Diagnostics the Linux build doesn't record (`stats.stt`, `audioDroppedMs`,
   `stats.audio`) are INFO, not failures.

Which expectations apply comes from how PulseAudio is wired, read with `pactl` rather than assumed:
the mic is a remap of the "voice" sink's monitor and the call audio is the "speakers" monitor, so
the mic doesn't hear the call. That is the Mac's case (each side on its own channel, and a reply
that repeats the other side must not be hidden as an echo), not Windows', where one virtual cable
is both and the mic's copies of the call must be marked as echoes. If `session.sh` ever routes the
default output into the mic, the check switches with it (`--mic-hears-call`).

The job summary gets a "Meeting notes timings" table: the model, engine and speed check, start to
stop, stop to transcript and stop to notes. The job log has the app's meeting lines, the
transcript (the test's scripted voices), the meeting's counters, and whisper.cpp's and `parec`'s
errors, all redacted. The artifact has the meeting's JSON and MP3, `meeting-turns.tsv` (when
each turn played) and the UI text read along the way.

Every run's meeting counts toward the test account's plan: at its limit the app discards the
meeting, and the test fails with "the test account has meetings left".

## Call detection

`call-detect.sh` runs after the meeting on the jobs that have one, on 0.5.14 and later: the same
steps as on the Mac (see [the Mac README](../mac/README.md#call-detection)). It needs Chrome, which
Ubuntu's runners have; in the Fedora and Debian containers it is skipped. On X11 "Start notes" is
clicked with the mouse, elsewhere it is pressed through AT-SPI. GNOME on Wayland tells no app about
other apps' windows, so there the popup says "Call in Chrome", and the page that must be left alone plays no sound.

## GNOME and KDE

These jobs run the desktop itself, headless, and walk the onboarding a new user sees:

| Step | Script | Checks |
|---|---|---|
| Desktop | `setup-runner.sh`, `session.sh` | GNOME: `gnome-shell --headless --virtual-monitor 1280x800` (mutter, Xwayland for the app), `xdg-desktop-portal` and `xdg-desktop-portal-gnome`. KDE: `kwin_wayland --virtual --xwayland`, `xdg-desktop-portal-kde`, and what a Plasma install gives KWin: PipeWire (without it KWin doesn't offer the portal its screencast protocol and the portal refuses any RemoteDesktop session), `plasma-integration` and KDE's service cache (`kbuildsycoca6`, which KWin reads to let the portal use its privileged protocols). `XDG_CURRENT_DESKTOP` is what the login sets (`ubuntu:GNOME`, `GNOME`, `KDE`, and gnome-session's `GNOME_DESKTOP_SESSION_ID`), and the session bus is at a path, as systemd gives these logins (`dbus-launch`'s abstract socket is out of reach of the app's D-Bus library). `portal-probe.py` checks that the portal answers before anything that needs it is blamed on the app. The containers also get a system bus. |
| Website steps | `setup-runner.sh`, `user-steps.sh` | As on the other Wayland jobs: the guide's tools command (`wl-clipboard wtype`) and the `input` group. `/dev/uinput` stays root's, as on a stock install (`uinput-as-installed.sh`): the test's own keyboard runs as root there. |
| Onboarding | `onboarding.sh` | After sign-in: privacy, the Linux setup screen, the microphone test, the hotkey, "try it", action mode, Get Started. On setup, "Allow Blip to paste": the app asks the RemoteDesktop portal and the desktop shows its own dialog, which the test answers over AT-SPI the way a person does (GNOME: switch on "Allow Remote Interaction", then Share; KDE: Approve). Then the app must have the grant (its restore token). It checks the onboarding's instructions against the dialog's buttons, and, through all the dictation that follows (after a relaunch), that the desktop doesn't ask again. |
| Dictation | `run-app.sh` | The same checks as the other jobs. Each dictation's result says which way the text went: `paste-path.py` reads the paste tools the app ran (shims log `wtype`, `ydotool` and `wl-copy` with exit codes, since the release build logs nothing), the portal calls it made (`dbus-monitor`: `NotifyKeyboardKeycode` is the portal paste, a `Notify` is the clipboard fallback's "Paste with Ctrl+Shift+V" notice), and what the clipboard held when the box got the paste chord. |

A step the test itself couldn't do is reported as 🛠️ **HARNESS**, not as a failure of the app,
and still fails the job.

What stands in for a person there:

- **Keyboard and mouse at the desktop.** Headless GNOME Shell reads no input devices and starts in
  the overview, so `gnome-shell-extension/` (test only) gives its seat a keyboard: each of the
  test's key presses reaches GNOME as well as the app's `/dev/input` reader, as a real keyboard's
  do (`keys.py gnome`). It also closes the overview, focuses a window by title (a click), and
  takes screenshots. On KDE a KWin script (D-Bus scripting) focuses windows; KWin's virtual
  backend has a seat keyboard of its own.
- **Dialogs.** The portal's consent dialog and file chooser are the desktop's own windows (GTK 4,
  Qt), pressed over AT-SPI. Nothing about the portal is skipped or pre-granted.

## How it stands in for a person

- **Microphone.** PulseAudio has a "voice" sink whose monitor is the default input; the test
  plays the WAV files into it. The app's own sounds go to separate "speakers".
- **Keyboard.** On X11, `xdotool` sends key presses through XTEST, which the app's
  `X11KeyServer` (XInput2) sees like a keyboard. On Wayland, `keys.py` plugs in a virtual
  keyboard through `/dev/uinput`, which the app reads from `/dev/input` like a real one.
- **Typing target.** `target.py` is a GTK window with a text box that mirrors its text to a file
  and logs the keys and focus changes it gets. On Wayland it's a native Wayland window, so the
  app's `wtype` path is what types into it.
- **Reading and pressing the UI.** `atspi.py` uses AT-SPI, the accessibility bus screen readers
  use; the app is started with `--force-renderer-accessibility`. Release builds of the Linux
  app don't log much, so the test goes by what the app shows and does.

## Limits

- GNOME and KDE run headless: no GPU, one virtual monitor, and on GNOME the default session
  mode, not Ubuntu's (no Ubuntu Dock). KDE Plasma is KWin with its portal, not the whole Plasma
  shell, and its screenshots show only the Xwayland windows (the app's); KWin doesn't see the
  test's key presses (the app does), and nothing shows notifications there (Plasma's shell
  does), so the clipboard fallback's notice isn't seen on KDE. X11 runs with Openbox.
- Containers share the Ubuntu runner's kernel, so kernel-level differences between distros aren't
  covered; the distro's own libraries, FUSE, packages and desktop tools are.
- No sleep and wake, real microphones or Bluetooth; one synthetic voice for dictation, two for
  the meeting.
- Meeting notes: every job runs the PulseAudio daemon, so the app records call audio with `parec`
  on PulseAudio; its PipeWire paths (`pipewire-pulse`, `pw-record`) aren't covered. No GPU, so only
  the CPU engines; on a 4-vCPU runner Automatic picks Base, so Small and Large Turbo aren't
  transcribed with. The Meetings tab is read, not clicked (its sidebar item isn't an AT-SPI
  button): the app opens it itself when the shortcut is pressed before the model is there.
