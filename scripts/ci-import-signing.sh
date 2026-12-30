#!/bin/bash
# Runs only on GitHub's disposable macOS release runners: puts the Developer ID certificate
# and the notarization key from the release secrets into a temporary keychain.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && -n "${RUNNER_TEMP:-}" ]] || { echo "Import signing credentials only on a GitHub Actions runner."; exit 1; }
for name in APPLE_CERTIFICATE APPLE_CERTIFICATE_PASSWORD APPLE_API_PRIVATE_KEY APPLE_API_KEY APPLE_API_ISSUER; do
  [[ -n "${!name:-}" ]] || { echo "Missing release environment secret: $name"; exit 1; }
done

dir=$(mktemp -d "$RUNNER_TEMP/localflow-signing-XXXXXX")
trap 'rm -rf "$dir"' EXIT
keychain="$RUNNER_TEMP/localflow-signing.keychain-db"
password=$(openssl rand -hex 32)
# Output is discarded so a failing command can't print its credential-bearing arguments.
quiet() { "$@" >/dev/null 2>&1 || { echo "Could not import Apple signing credentials during: $1 $2. Check the release environment secrets."; exit 1; }; }

(umask 077; printf '%s' "$APPLE_CERTIFICATE" | base64 --decode > "$dir/identity.p12"; printf '%s' "$APPLE_API_PRIVATE_KEY" > "$dir/notarization.p8")
quiet security create-keychain -p "$password" "$keychain"
quiet security set-keychain-settings -lut 21600 "$keychain"
quiet security unlock-keychain -p "$password" "$keychain"
quiet security import "$dir/identity.p12" -k "$keychain" -P "$APPLE_CERTIFICATE_PASSWORD" -T /usr/bin/codesign
quiet security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain"
existing=$(security list-keychains -d user | sed 's/^ *"//; s/"$//')
quiet security list-keychains -d user -s "$keychain" $existing
quiet xcrun notarytool store-credentials localflow --key "$dir/notarization.p8" \
  --key-id "$APPLE_API_KEY" --issuer "$APPLE_API_ISSUER" --keychain "$keychain"
printf 'APPLE_KEYCHAIN_PATH=%s\nNOTARY_PROFILE=localflow\n' "$keychain" >> "$GITHUB_ENV"
echo "Imported Developer ID and validated notarization credentials."
