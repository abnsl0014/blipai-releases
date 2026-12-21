# Website screenshots

`.github/workflows/website-screenshots.yml` takes the pictures for the install guides on
[blipai.app/download](https://www.blipai.app/download) with the real release on real machines,
using the release tests' scripts. Run it (**Run workflow**) after a release changes what a
person sees while installing or in onboarding, then crop the pictures into the website repo
(`abnsl0014/BlipAIWebsite`, `public/images/download/`).

| Job | What it shows | Where |
|---|---|---|
| `windows` | The installer in Downloads; SmartScreen's "Windows protected your PC" and the page after **More info**, if it warns; each page of the installer wizard (who to install for, Install, Finish), clicked through; the first launch; and a control program to show whether SmartScreen warns on that runner at all (`windows.ps1`) | The artifact, as PNGs: nothing signs in |
| `linux-gnome` | The first launch; after sign-in, the onboarding's setup step ("Allow Blip to paste"), GNOME's paste dialog as it opens and with "Allow Remote Interaction" switched on, the microphone and push-to-talk screens (`../linux/onboarding.sh`) | First launch in the artifact; the rest encrypted (below) |

`windows.ps1` opens the installer the way a downloaded file opens: it copies it to Downloads,
marks it as coming from the internet (the `Zone.Identifier` stream a browser writes), turns on
SmartScreen's Warn setting (a Windows 10 and 11 default that Server runners may not have) and
opens it with the "open" verb a double-click uses. The release tests install with `/S` instead,
which shows nothing.

SmartScreen didn't warn on the first run (2026-12-21, v0.5.13 on Windows Server 2025): the
installer opened straight away. So the job also opens a never-seen unsigned program the same
way. If that one is stopped and Blip's isn't, Blip's signed installer has reputation; if
neither is, the runner's SmartScreen is off and the run says nothing about real PCs. On
2026-12-21 the control showed no SmartScreen warning either, so the runner can't tell; the
website keeps SmartScreen as an "if Windows shows this" line rather than a picture.

## Screenshots taken after sign-in

They show the test account, and this repo's artifacts are public, so as in the release tests
they're never uploaded as they are. Give the workflow `public_key`, the base64 of an RSA public
key in PEM, and `encrypt-private-screens.sh` uploads them encrypted to it
(`encrypted/private-screens.tgz.enc` and `encrypted/key.bin.enc`):

```bash
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:4096 -out screens-key.pem
openssl pkey -in screens-key.pem -pubout | base64 -w0      # → the public_key input

# after the run, in the unzipped artifact:
openssl pkeyutl -decrypt -inkey screens-key.pem -pkeyopt rsa_padding_mode:oaep \
  -pkeyopt rsa_oaep_md:sha256 -in encrypted/key.bin.enc -out pass.txt
openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -in encrypted/private-screens.tgz.enc \
  -pass file:pass.txt | tar -xz -C private-screens
```

Keep the private key off GitHub. Before a picture goes on the website, crop or blur anything
that shows the account.
