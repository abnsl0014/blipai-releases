# Mac release test

`.github/workflows/mac-release-test.yml` tests a Blip AI Mac release on one of GitHub's
Mac runners, the way a user gets it. It downloads the DMG from this repo, installs it,
launches it, signs in, dictates into TextEdit and quits. It also checks the files the
auto-updater installs.

It costs nothing: this repo is public, and GitHub doesn't charge for its standard runners,
Mac included, on public repos.

## When it runs

- **When a release is published here.** That's the moment it becomes "latest" for the
  updater.
- **By hand.** Actions → **Mac release test** → **Run workflow**. Enter a tag such as
  `v0.5.10` to test a draft before you publish it, or leave it empty for the latest release.
- **When the test itself changes** (`tests/mac/**` or the workflow). A line
  `Test-tag: v0.5.10` in the commit message makes that run test the given tag (a draft
  works) instead of the latest release.

## Setup: a test account

Sign-in and dictation need a Blip account. In this repo, go to Settings → Secrets and
variables → Actions and add:

| Secret | Value |
|---|---|
| `BLIP_TEST_EMAIL` | the test account's email |
| `BLIP_TEST_PASSWORD` | its password |

Use a separate account made only for this, never a real one: the logs and artifacts
are public. Screenshots taken after sign-in show the account's email, plan and usage, so
they stay on the runner and aren't uploaded (set `PUBLISH_SIGNED_IN_SCREENSHOTS: 1` in the
workflow's env to upload them while debugging with a throwaway account). Email addresses
and tokens are removed from every text file that is uploaded. It needs an
email and password sign-in, ideally on Pro so repeated runs don't hit the free word limit. Without these secrets,
sign-in and dictation are skipped with a warning, and everything else still runs.

## What it checks

| Step | Script | Checks |
|---|---|---|
| Runner setup | `setup-runner.sh` | A virtual mic (BlackHole) carries speech. Synthetic Fn+Space reaches an event tap. |
| Release files | `select-release.sh` | Downloads the universal DMG, `latest-mac.yml` and the updater zips. |
| Update path | `update-from-previous.sh` | Installs the previous release, launches it, and checks that its updater is offered this version. Latest published release only, since the updater never sees drafts. |
| Install | `install-app.sh` | DMG checksum and Applications shortcut. Version and universal binary. `codesign`, Gatekeeper and the stapled ticket. Mic and Apple Events entitlements and their Info.plist reasons. The `blipai://` scheme. A signed `MacKeyServer`. |
| Updater files | `verify-release.sh` | `latest-mac.yml` names this version, and the zips it lists are on the release with that size. Downloaded files match its sha512. Each zip holds an app of this version for the right CPU, signed by the same identity as the installed app (what Squirrel.Mac checks before it swaps in an update). Gatekeeper rejecting a zip's app is a warning: updates skip Gatekeeper, but someone opening that zip by hand is blocked. |
| Permissions | `grant-permissions.sh` | Grants Microphone, Accessibility, Input Monitoring and Automation of System Events, as a person does during onboarding, and System Audio Recording, which meeting notes ask for the first time a meeting starts (the call's audio is recorded with a Core Audio tap). |
| The app | `run-app.sh` | See below. |
| Cursor-aware first letter | `cursor-case.sh` (from `run-app.sh`) | See "Cursor-aware first letter" below. |
| Languages | `languages.sh` (from `run-app.sh`), `../languages/` | Dictation in five languages on Auto-detect, and the app's language detector on its own. See `../languages/README.md`. |
| Meeting notes | `meeting.sh` (from `run-app.sh`), `../meeting-check.py`, `../meeting-transcript.py`, `../meeting-script.json` | See "Meeting notes" below. |
| Language flag | `language-flag.sh` (from `run-app.sh`), `../pill-flag.py` | With two Quick switch languages the active one's flag sits in a circle left of the pill for the whole dictation: a real dictation with a screenshot 1 s in, one 3 s later and one when the pill is gone, compared there. With one language there is no color there. Both dictations must type their text. |
| Call detection | `call-detect.sh` (from `run-app.sh`), `../call-detect.py`, `click.swift`, `ui-where.applescript` | See "Call detection" below. |
| Report | `report.sh` | Writes the job summary, removes tokens and emails from the logs, and fails the job if any check failed. Warnings (real findings that don't break users) don't fail it. |

`run-app.sh` checks, in order:

1. **First launch.** The app launches, stays up and shows onboarding. On the latest release,
   its update check finds nothing newer.
2. **Sign-in.** The test account signs in through the `blipai://auth` link, the same link
   the website opens.
3. **Relaunch signed in.** The app relaunches and the Fn key listener is running.
4. **Dictation into TextEdit:**
   - push-to-talk (hold Fn)
   - hands-free (Fn+Space to start and stop)
   - filler words are left out
   - Esc cancels a hands-free dictation
   - Paste last transcript (Cmd+Ctrl+V)
   - system audio is muted while recording and restored after
   - dictating after the speakers change, and after a new default mic appears (as when
     AirPods connect), without restarting the app: with Auto-detect it switches to the
     new mic; with a mic chosen in Settings it keeps that one
   - on versions that have them (0.5.10+): a silent mic shows "No sound" and its
     **Open Settings** opens the microphone settings; a dictation whose transcription
     fails (the transcription servers are blocked for a moment) becomes a **Missed**
     item whose **Save audio** writes the recording and whose **Retry** transcribes it
   - the dictations are saved to history
5. **Meeting notes (beta)**, see below.
6. **Quit.** The app quits and its key listener exits with it.
7. **Session ended (0.5.10+).** With the session ended on the server and an expired
   token in the app, pressing Fn shows "You're signed out", and **Sign in** starts
   signing in again.

### Cursor-aware first letter

`cursor-case.sh` (0.5.12-rc.6+; older versions SKIP) dictates three short phrases into TextEdit:
into an empty document ("Hello there."), after "I was thinking that " ("and then we"), and
after "That works for me. " ("Sounds good to me."; not "Thank you.", which the app drops as a Whisper artefact). The app reads the text before the cursor at key
press and logs `cursor=start|mid|sentence_end` on its `[stt-timing]` line; the check wants
the exact label (TextEdit is a native app, so the read must work). The first letter (upper,
lower, upper) is judged only when the Worker reports its verdict (`case=…`, from the
`X-Proxy-Start-Case` header); with a Worker that predates the change (`case=-`) it is INFO.
Then, only with `CURSOR_CHROME_PROBE=1` (off by default: with it the step never finished on the runners), an INFO probe: the same Accessibility read against a Chrome textarea and a
contenteditable box, by default and with `AXManualAccessibility` set on Chrome.

### Word limit

`../word-limit.sh` (0.5.14+; older versions SKIP; `word-limit.ps1` on Windows) checks what someone
over their word limit sees, and that dictation works again after an upgrade **without restarting the
app** (up to 0.5.13 it didn't). The app is started with `BACKEND_URL` and `GROQ_PROXY_URL` pointing at
`../word-limit.py` on the runner, which passes everything on to the real servers and changes only what
the test turns on: the plan check's answer (over, Pro, down) and the speech server's word-limit
refusal. The test account's plan and counters are never touched, and nothing is paid for.

1. Over the limit while talking: told during the recording, nothing typed, the recording kept as Missed.
2. Upgraded without clicking anything: the blocked press asks again, the next one types, same process.
3. Refused by the speech server: the same notice, no second try on the older route, kept as Missed.
4. A blocked press: the notice outlasts the key release, and **Upgrade** takes a real click.
5. After Upgrade the app finds the new plan by itself.
6. **Retry** in History works for what the limit had stopped.
7. The first press after paying types.
8. Just upgraded while the speech server still refuses: still typed, through the older route.
9. The plan check failing blocks nobody.

Not covered: a real payment, and the real servers' own counting.

The last step clicks Upgrade during a hands-free dictation, with no keys held: the dictation must end, type
nothing and stay in History.

### Meeting notes

`meeting.sh` runs after the dictation checks, signed in. It skips itself on versions without
meeting notes, and fails at once if the account has no beta access (test builds bake it in
with the build workflows' `beta_features: meeting_notes`).

1. **Turn on.** Sets the two settings the Meetings tab's Turn On saves (on, consent given),
   and downloads the two speech models from the URLs the app's Download uses
   (`ggml-large-v3-turbo-q5_0.bin`, 574 MB, and the Silero VAD) into the app's models
   folder. Then it relaunches the app, which registers the meeting shortcut.
2. **Start** with Option+M, the meeting shortcut, within the first 90 s after launch: the
   app's speed check runs 90 s after launch and is skipped while a meeting is on.
3. **A scripted meeting** (`tests/meeting-script.json`, about 75 s): "Them" in one voice
   on the default output, which the app records as the call's audio, and "You" in another
   voice into BlackHole 2ch, the mic. Alternating turns, one overlap, a 6 s pause, and a
   reply that repeats the other side's words ("Okay, so we move the launch to next
   week."). A date, a number and an owner are planted in it.
4. **Stop** with Option+M; the "Meeting saved" prompt; then the Meetings tab's
   "Transcribing… about N min left" while there's a backlog and "Writing notes…", until
   the meeting is done (up to 20 minutes).
5. **The saved meeting** (`<userData>/meeting-notes/m-….json`, checked by
   `tests/meeting-check.py`): status done; both channels transcribed; each turn and the
   whole script present (at least 60 % of each turn's words, 85 % overall: synthetic
   voices over a digital path lose 2-5 % with Whisper, so a lower figure means a dropped or
   hidden turn); the planted facts; the repeated-words reply shown as yours, not hidden as
   an echo; no failed parts or give-up warning, no audio dropped, no silence padded after
   the start (WARN, not FAIL, for one pad on every channel while the app's main process was blocked over a second: the runner stalled), no clipped samples; the transcriber's timings; the MP3 recording within 3 s
   of the meeting's length; and the AI notes, with the planted facts.
   sox sometimes hangs opening a virtual device and plays nothing (about one meeting turn a
   run, now and then twice running). Each try gets the turn's speech length + 6 s, and a
   turn that hangs is played up to twice more: with afplay for a "them" turn (it goes to
   the default output), with sox after a second's pause for a "you" turn. Every try (start,
   end, exit code) goes to `meeting-turns.tsv`. The check prints, per turn, where it starts
   in the recording, how long the player took against the speech's length (a stalled
   virtual device is a warning), the recording's peak level there and the recall, and lists
   the turns played again. A turn's recall counts only its own lines: each transcript
   sentence goes to the turn it matches best. Where the tap also hears the You player, the
   next You turn repeats the end of a Them turn ("…move the launch to next week"), so the
   whole-transcript count would hide a lost ending. A turn whose own lines lack words found
   elsewhere is a warning, "each turn's words are in its own lines"; the whole-script check
   still counts words anywhere. For a turn under 85 % it says whether the recording has sound
   there (captured but not transcribed: the app), is silent where the player finished on
   time (the app's capture missed it), or is silent where the player hung (the test). A
   turn the player hung on every try fails "the test's voice reached the app", a test
   problem to re-run, and the transcript check leaves it out, saying so. "Parts sent to the
   transcriber" includes the parts that came back empty (`stats.emptyParts`, from
   0.5.12-beta.4).
   While the turns play, the test also records each BlackHole device itself with sox
   (`meeting-ref-system.wav`, `meeting-ref-mic.wav`; sox gets Microphone access in
   `grant-permissions.sh`). That says whether the device carried a turn at all, which the
   app's recording can't: per turn the check prints the share of the window with sound on
   BlackHole and in the app's recording, and a missing turn is "BlackHole carried nothing"
   (the runner; it fails "the test's voice reached the app"), "BlackHole carried it but the
   app's recording has less" (the app's capture) or "captured but not transcribed". It also
   prints the app's recording and each device as one character a second, so a gap shows at a
   glance. A device recording shorter than the time it ran lost samples (its later turns sit
   early), so the check says so and doesn't use it. Nor does it use one for a turn it doesn't
   reach, or for a turn where it has no sound but the app recorded and transcribed it: that
   recording is the one that lost samples, and the check warns that its shares are suspect. The meeting JSON's stats, audio, capture and warnings are printed in the job log,
   since the artifact can't always be downloaded.
   The workflow's `meeting_playback` input picks how the turns are played. `per-turn` (the
   default) starts a new player for each turn, as above. `tracks` mixes all the "them" turns
   into one WAV and all the "you" turns into another, with the same timing, and starts one
   player per device right after the meeting starts, so no process starts playing sound
   mid-meeting. Comparing the two on one runner says whether the app's call-audio capture
   misses sound from apps that start playing after the meeting began. `tracks-noise` is
   `tracks` with a noise floor about -69 dBFS under everything, so the players never output
   exact digital silence between turns. On macOS 26 `tracks` lost the same turns in every run
   while `per-turn` didn't; this tells whether the system-audio tap drops a process that has
   been playing exact zeros (it does: `tracks-noise` kept every turn on beta.8). In both
   tracks modes the check also lines the test's own BlackHole recordings up with the tracks,
   a second of speech at a time ("playback as BlackHole carried it"). A lag that grows means
   the player was held up; one that shrinks means the recorder lost samples; exact silence
   where the track has speech is a dropout. That's how the app's tap rebuilds would show up
   if they disturbed other apps' audio. `per-turn-64ch` is `per-turn` with the other side
   playing to BlackHole 64ch (installed only for this mode), an output that isn't the
   default, while the default output stays BlackHole 16ch: a call app set to headphones
   while the Mac's default stays on the speakers. The test's "system" recording follows the
   other side to BlackHole 64ch. It tells whether the app's tap hears an app on any output,
   not only the default one. `per-turn-swap` makes BlackHole 64ch the default output for the
   meeting and plays the other side to BlackHole 16ch, so it's still off the default output
   but on a 16-channel device. If an app goes unheard in `per-turn-64ch` but is heard here,
   the trigger is the 64-channel device, not where the default output is.
   `per-turn-probe` is `per-turn` after two rounds of 20 player opens on the other side's
   device, each with a second of silence and a 6 s limit: one before the meeting (no tap) and
   one with the meeting on before turn 1, while the app's tap reads zeros (a macOS 26 build
   rebuilds its tap once a second then). The "player hang probe" lines compare how often
   a player hangs with and without the app's tap (hangs out of 20; p50, p95 and max
   open-to-exit time), which the turns alone can't show: a hung player outputs nothing, and
   that by itself makes the app rebuild. For the opens during the meeting, the check lines
   each one up against the tap's rebuilds, read from the helper's lines on the app's stdout
   (`[AudioTapManager] …`, also printed in the job log), since the meeting keeps only 40.

The job summary has the timings: meeting length, Stop to transcribed, Stop to notes, passes
and average ms a pass. The artifact has the meeting JSON (a synthetic voice, nothing
private) and the app's meeting log lines.

If the runner's system-audio tap also hears what the test plays into the virtual mic,
"your side is transcribed" and "the repeated-words reply" are warnings that say so, not
failures: a real mic isn't played through the computer.

### Call detection

`call-detect.sh` runs after the meeting notes check, on 0.5.14 and later (it looks for
`meeting-notes/detect` in the app). `tests/call-detect.py` serves the pages on 127.0.0.1, and a
real Chrome window opens them and takes the real microphone, as a call in a browser does. Google
Meet itself needs an account, so a page titled as Meet titles a call stands in for it: the app
sees the same two things, Chrome on the microphone and the window's title.

1. **"Ask me"** (the default). A page titled "Voice typing" is on the microphone for 22 s: no
   popup. Then the call page: the popup shows, says "Google Meet call" and "Start notes", and
   nothing is recorded yet. A real mouse click on "Start notes" starts notes (`trigger:
   detected`). Chrome closes, and the notes stop by themselves (`stopReason: call-ended`).
2. **"Start notes automatically", with a calendar.** The test's calendar has a meeting 95 s from
   now. The reminder shows before it, with its title. The call page opens: notes start without a
   click (`trigger: auto-detected`), named after the calendar's meeting. Chrome closes; nobody
   spoke, so nothing is kept.
3. **"Do nothing"**: 20 s into a call, no popup.

**Calls in a row** (`../calls-in-a-row.sh`; Windows has its own copy in `call-detect.ps1`) runs after
1 and again after 2, in one Chrome with the app never restarted: a Meet call, another Meet call in
the same tab 5 s later, a Zoom call 5 s after that, a Meet call with the Zoom call's notes left
on, then a Meet call in a new tab while the old one still holds the microphone. A window titled
"Google Meet" (Meet's home page, not a call) is open all along. Notes start in each, are stopped
with the shortcut while the call is still open except that once, and nothing may come up again for
the call that was just stopped. The steps above
close Chrome and restart the app in between, and so passed on a 0.5.14 draft that found only the
first call after each launch. Desktops that hide window titles (GNOME and KDE on Wayland) run the
first three, in "Ask me" only.

The settings are written to the app's settings file with the app closed. Connecting a calendar in
the Meetings tab is covered by the app's own tests, not here.

Not covered, because a runner has no such hardware: the first dictation after the Mac
wakes from sleep, and real Bluetooth or USB microphones connecting or disconnecting.

The run's summary lists every check. The artifact `mac-release-test-<os>` holds screenshots
of each stage, the app's text at each stage, and the redacted logs.

## How it stands in for a person

- **Microphone.** BlackHole 2ch is the default input. The test renders each phrase with
  `say` ahead of time and plays it into BlackHole 2ch with sox. Playing a file starts at
  once, whereas `say` can take seconds to start talking on a cold runner. The default output
  is BlackHole 16ch, so Blip's "mute system audio while dictating" mutes that device and not
  the test's voice.
- **Which mic the app uses.** Auto-detect prefers a real microphone to a virtual default
  one. Apple-silicon runners have one, "Apple Virtual Sound Device", which hears nothing,
  so there the test chooses BlackHole 2ch in the app's settings first, as a user picks a
  mic. Intel runners have no other mic, so they test Auto-detect.
- **Keyboard.** `keys.swift` posts Fn, Space, Esc and Cmd+Ctrl+V as HID events, the same
  events a keyboard produces. MacKeyServer's event tap and Electron's global shortcuts see
  them as real key presses. The Fn key is set to "Do Nothing" first, as onboarding asks.
- **Permissions.** A person clicks Allow. The test writes the same rows into the TCC
  databases, which works because SIP is off on GitHub's Mac images. This is the only step
  that differs from a real install. The app is launched through LaunchServices, so macOS
  checks the app's own permissions and entitlements, not the runner's.

## Limits

- It runs on three standard runners: Apple silicon on macOS 15 and 26, and Intel on macOS
  15. Each is one machine with a synthetic voice. Accents,
  noisy rooms and real microphones aren't covered.
- Clicking through onboarding isn't automated. The test signs in through the deep link,
  then relaunches the app.
- The logs and artifacts are public. `report.sh` strips tokens and email addresses, and
  the session is signed out at the end, but don't dictate anything private here.
