#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build --build-system native -c release --product QuotaBar
BIN_DIR="$(swift build --build-system native -c release --show-bin-path)"

# Stage outside indexed project folders, then update the one installed copy.
STAGING="$(mktemp -d "${TMPDIR:-/tmp}/quotabar-build.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
APP="$STAGING/QuotaBar.app"
DEST="$HOME/Applications/QuotaBar.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/QuotaBar" "$APP/Contents/MacOS/QuotaBar"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - --identifier local.quotabar.app "$APP"
codesign --verify --strict "$APP"

bash scripts/install.sh "$APP" "$DEST"
printf '\nInstalled: %s\nLaunch: open "%s"\n' "$DEST" "$DEST"
