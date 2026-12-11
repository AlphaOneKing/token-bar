#!/usr/bin/env bash
# Builds Token bar and wraps it in build/TokenBar.app.
#   ./Scripts/build-app.sh            release build
#   CONFIG=debug ./Scripts/build-app.sh
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG" --product TokenBar
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

APP="build/TokenBar.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/TokenBar" "$APP/Contents/MacOS/TokenBar"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"  # made by Scripts/make-icon.swift

# Ad-hoc signature so macOS will launch it locally. Each rebuild changes the
# signature, so the keychain may ask again about "Claude Code-credentials".
codesign --force --sign - --timestamp=none "$APP"

echo "==> Built $APP"
echo "    Open it with:  open $APP"
echo "    Install it:    cp -R $APP /Applications/"
