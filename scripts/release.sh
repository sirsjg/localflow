#!/bin/zsh
# Builds the release archive that Homebrew installs: a Developer ID-signed, notarized
# LocalFlow.app, zipped, with its checksum and the metadata the tap reads. Output: release-assets/.
#
# Needs the Developer ID certificate in a keychain and notarization credentials stored with
#   xcrun notarytool store-credentials localflow --key AuthKey.p8 --key-id <id> --issuer <issuer>
# (or another profile named in NOTARY_PROFILE). CI sets these up from the release secrets.
# --skip-notarize makes a development archive that the tap will refuse.
set -euo pipefail
cd "${0:A:h}/.."

TEAM_ID=Y35XDMQK6U
NOTARIZE=1
[[ "${1:-}" == --skip-notarize ]] && NOTARIZE=0
VERSION=$(<VERSION)
[[ "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || { echo "error: VERSION must be x.y.z, got $VERSION"; exit 1; }
[[ "$(uname -m)" == arm64 ]] || { echo "error: release builds are made on Apple silicon"; exit 1; }
APP=build/LocalFlow.app
OUT=release-assets
NAME=LocalFlow-$VERSION-macos-apple-silicon.zip

if [[ -z "${LOCALFLOW_SIGN_ID:-}" ]]; then
  LOCALFLOW_SIGN_ID=$(security find-identity -p codesigning -v ${APPLE_KEYCHAIN_PATH:+"$APPLE_KEYCHAIN_PATH"} \
    | sed -n "s/.*\"\(Developer ID Application: .*($TEAM_ID)\)\"/\1/p" | head -1)
fi
[[ -n "$LOCALFLOW_SIGN_ID" ]] || { echo "error: no Developer ID Application certificate for team $TEAM_ID found"; exit 1; }
export LOCALFLOW_SIGN_ID

./build.sh --no-install
codesign --verify --deep --strict "$APP"
SIGNATURE=$(codesign -dv "$APP" 2>&1)
[[ "$SIGNATURE" == *"TeamIdentifier=$TEAM_ID"* ]] || { echo "error: not signed by team $TEAM_ID"; exit 1; }
[[ "$SIGNATURE" == *"(runtime)"* ]] || { echo "error: the hardened runtime is off"; exit 1; }

if (( NOTARIZE )); then
  AUTH=(--keychain-profile "${NOTARY_PROFILE:-localflow}")
  [[ -n "${APPLE_KEYCHAIN_PATH:-}" ]] && AUTH+=(--keychain "$APPLE_KEYCHAIN_PATH")
  TMP=$(mktemp -d)
  trap 'rm -rf "$TMP"' EXIT
  # A zip can't carry a notarization ticket: submit one, then staple the ticket to the app.
  ditto -c -k --sequesterRsrc --keepParent "$APP" "$TMP/LocalFlow.zip"
  xcrun notarytool submit "$TMP/LocalFlow.zip" "${AUTH[@]}" --wait --output-format json > "$TMP/result.json"
  STATUS=$(plutil -extract status raw "$TMP/result.json")
  if [[ "$STATUS" != Accepted ]]; then
    xcrun notarytool log "$(plutil -extract id raw "$TMP/result.json")" "${AUTH[@]}" || true
    echo "error: Apple notarization ended with: $STATUS"
    exit 1
  fi
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
  spctl --assess --type execute --verbose=2 "$APP"
fi

rm -rf "$OUT"
mkdir -p "$OUT"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/$NAME"
SHA=$(shasum -a 256 "$OUT/$NAME" | cut -d' ' -f1)
echo "$SHA  $NAME" > "$OUT/SHA256SUMS-macos-apple-silicon.txt"
cat > "$OUT/localflow-homebrew.json" <<JSON
{
  "schemaVersion": 1,
  "version": "$VERSION",
  "minimumMacOS": "14",
  "notarized": $( (( NOTARIZE )) && echo true || echo false ),
  "teamId": "$TEAM_ID",
  "artifacts": {
    "arm64": {
      "url": "https://github.com/sirsjg/localflow/releases/download/v$VERSION/$NAME",
      "sha256": "$SHA"
    }
  }
}
JSON
echo "Wrote $OUT/$NAME ($( (( NOTARIZE )) && echo notarized || echo NOT notarized ))"
