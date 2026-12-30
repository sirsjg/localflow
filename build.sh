#!/bin/zsh
# Builds build/LocalFlow.app and installs it to ~/Applications (skip that with --no-install).
#
# Signing, first match wins:
#   LOCALFLOW_SIGN_ID       any identity; a "Developer ID Application" one also gets the hardened
#                           runtime and a timestamp, as notarization requires
#   "LocalFlow Self-Signed" from scripts/create-signing-cert.sh, so macOS permissions survive rebuilds
#   ad hoc                  works, but every rebuild resets the app's permissions
set -euo pipefail
cd "${0:A:h}"

INSTALL=1
[[ "${1:-}" == --no-install ]] && INSTALL=0
VERSION=$(<VERSION)

swift build -c release
APP=build/LocalFlow.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/LocalFlow "$APP/Contents/MacOS/LocalFlow"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp LICENSE "$APP/Contents/Resources/LICENSE"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>dev.localflow.LocalFlow</string>
  <key>CFBundleName</key><string>LocalFlow</string>
  <key>CFBundleDisplayName</key><string>LocalFlow</string>
  <key>CFBundleExecutable</key><string>LocalFlow</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>LocalFlow records your voice while you hold the dictation key, and during meetings you ask it to take notes on.</string>
</dict>
</plist>
PLIST

SIGN_ID=${LOCALFLOW_SIGN_ID:-}
if [[ -z "$SIGN_ID" ]] && security find-identity -p codesigning | grep -q "LocalFlow Self-Signed"; then
  SIGN_ID="LocalFlow Self-Signed"
fi
SIGN_ARGS=(--force --identifier dev.localflow.LocalFlow)
if [[ "$SIGN_ID" == "Developer ID Application"* ]]; then
  SIGN_ARGS+=(--options runtime --timestamp --entitlements Resources/LocalFlow.entitlements)
  [[ -n "${APPLE_KEYCHAIN_PATH:-}" ]] && SIGN_ARGS+=(--keychain "$APPLE_KEYCHAIN_PATH")
elif [[ -z "$SIGN_ID" ]]; then
  echo "warning: signing ad hoc; macOS permissions reset on every rebuild. Run scripts/create-signing-cert.sh once to fix."
fi
codesign "${SIGN_ARGS[@]}" --sign "${SIGN_ID:--}" "$APP"
echo "Built $APP ($VERSION, signed: ${SIGN_ID:-ad hoc})"

if (( INSTALL )); then
  mkdir -p ~/Applications
  pkill -x LocalFlow 2>/dev/null && sleep 0.5 || true
  rm -rf ~/Applications/LocalFlow.app
  cp -R "$APP" ~/Applications/
  echo "Installed ~/Applications/LocalFlow.app"
fi
