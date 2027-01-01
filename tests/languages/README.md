# Dictating in several languages

With the language set to **Auto-detect**, the app can work out the spoken language on the
device while the user speaks (beta feature `language_detect`), and tells Whisper, which
otherwise guesses. The Mac, Windows and Linux release tests all check it with the same
recordings.

| File | What it is |
|---|---|
| `clips.json`, `*.wav` | One person reading one sentence in each of 10 languages, with the sentence. From Google's [FLEURS](https://huggingface.co/datasets/google/fleurs), CC BY 4.0. Never put recordings of Blip's users here: this repo is public. |
| `detector.js` | Runs the installed app's detector on its own, in the app's own Electron. Checks that it names the 10 languages, leaves a language that isn't on the person's list to Auto-detect, and reports its speed, memory and the longest pause of the main thread. |
| `score.py` | How much of a clip's sentence is in the typed text. A text in the wrong language scores near 0. |
| `settings.py` | Reads the language settings from the app's `config.json`. |
| `picker.sh` | "Which languages do you speak?" on the Mac and Linux. |
| `../mac/languages.sh`, `../linux/languages.sh`, `../windows/languages.ps1` | The stage itself. |

The stage runs `detector.js`, then sets the app to Auto-detect with German, Spanish and Hindi
as its quick-switch favorites and dictates:

| Spoken | The detector must say | The text must be in |
|---|---|---|
| English, German, Spanish, Hindi | that language | that language |
| French, which is not on the list | `auto` (not sure, Whisper decides) | French |

Saying `auto` for a listed language is a warning, not a failure: Whisper then guesses, as it
does without the detector. In a build where the feature is off, only the typed text is checked.
A version without the detector skips the stage.

## "Which languages do you speak?"

The app can ask for up to three languages (0.5.14+, on with the same beta feature). One is the
chosen language; two or three are the favorites with Auto-detect on.

| Who | What must happen |
|---|---|
| Someone new, in onboarding (Mac, Windows, Linux with GNOME or KDE) | The screen comes after the microphone test; adding Spanish to English saves both |
| One language chosen | No card, and the setting stays |
| Auto-detect | The card is there once; Skip changes nothing; it does not come back after a restart |
| Auto-detect, picks German and Spanish on the card | They are saved, and dictation in each comes out in that language |

A build without it, or with the feature off, skips these.

To run only this stage (a few minutes): Actions → a release test → **Run workflow** →
`checks: languages`.
