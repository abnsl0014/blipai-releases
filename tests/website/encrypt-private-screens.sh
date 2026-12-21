#!/bin/bash
# Encrypts the screenshots taken after sign-in ($RUNNER_TEMP/private-screens, see screenshot()
# in tests/linux/lib.sh) so they can go in the public artifact: a random 256-bit key encrypts
# the archive (AES-256-CBC, PBKDF2), and RSA-OAEP (SHA-256) encrypts that key to the public key
# given to the workflow. Only the private key's holder can open them; tests/website/README.md
# shows how. With no public key, nothing is uploaded and they stay on the runner.
set -uo pipefail
dir="$RUNNER_TEMP/private-screens"
out="$RUNNER_TEMP/blip-test/encrypted"
key="$RUNNER_TEMP/screens-key.pub"

if [ -n "${PUBLIC_KEY_B64:-}" ]; then printf '%s' "$PUBLIC_KEY_B64" | base64 -d > "$key"
elif [ -f tests/website/screens-key.pub ]; then cp tests/website/screens-key.pub "$key"
else echo "No public key given: the signed-in screenshots stay on the runner."; exit 0; fi
openssl pkey -pubin -in "$key" -noout 2> /dev/null || { echo "::error::public_key is not an RSA public key in PEM"; exit 1; }
[ -d "$dir" ] && [ -n "$(ls -A "$dir")" ] || { echo "No signed-in screenshots on this runner."; exit 0; }

mkdir -p "$out"
tar -czf "$RUNNER_TEMP/private-screens.tgz" -C "$dir" .
SCREENS_PASS=$(openssl rand -hex 32)
export SCREENS_PASS
openssl enc -aes-256-cbc -pbkdf2 -iter 200000 -salt -in "$RUNNER_TEMP/private-screens.tgz" \
  -out "$out/private-screens.tgz.enc" -pass env:SCREENS_PASS
printf '%s' "$SCREENS_PASS" | openssl pkeyutl -encrypt -pubin -inkey "$key" \
  -pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256 -out "$out/key.bin.enc"
rm -f "$RUNNER_TEMP/private-screens.tgz"
echo "Encrypted $(ls "$dir" | wc -l) screenshots: $(ls "$dir" | paste -sd' ')"
