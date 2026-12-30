#!/bin/zsh
# Builds LocalFlow.app and installs it to ~/Applications.
# Signs with the "LocalFlow Self-Signed" certificate (scripts/create-signing-cert.sh) when present,
# so macOS permissions survive rebuilds. Override with LOCALFLOW_SIGN_ID; otherwise signs ad hoc.
set -euo pipefail
cd "${0:A:h}"

swift build -c release
APP=build/LocalFlow.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/LocalFlow "$APP/Contents/MacOS/LocalFlow"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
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
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>LocalFlow records your voice while you hold the dictation key.</string>
</dict>
</plist>
PLIST
SIGN_ID=${LOCALFLOW_SIGN_ID:-}
if [[ -z "$SIGN_ID" ]] && security find-identity -p codesigning | grep -q "LocalFlow Self-Signed"; then
  SIGN_ID="LocalFlow Self-Signed"
fi
if [[ -z "$SIGN_ID" ]]; then
  echo "warning: signing ad hoc; macOS permissions reset on every rebuild. Run scripts/create-signing-cert.sh once to fix."
fi
codesign --force --sign "${SIGN_ID:--}" --identifier dev.localflow.LocalFlow "$APP"

mkdir -p ~/Applications
pkill -x LocalFlow 2>/dev/null && sleep 0.5 || true
rm -rf ~/Applications/LocalFlow.app
cp -R "$APP" ~/Applications/
echo "Installed ~/Applications/LocalFlow.app"
