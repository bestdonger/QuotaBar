#!/bin/bash
# Build a bundle without installing or launching it.
set -euo pipefail
cd "$(dirname "$0")/.."
MODE="${1:?Usage: package.sh development|release /absolute/path/QuotaBar.app}"
APP="${2:?An output .app path is required}"
case "$MODE" in development|release) ;; *) echo "Unknown distribution: $MODE" >&2; exit 1;; esac
[[ "$APP" == /*.app && ! -e "$APP" ]] || { echo "Use a new absolute .app path." >&2; exit 1; }
ARCH=()
if [[ "$MODE" == release ]]; then ARCH=(--arch arm64); fi
swift build --build-system native -c release "${ARCH[@]}" --product QuotaBar
BIN_DIR="$(swift build --build-system native -c release "${ARCH[@]}" --show-bin-path)"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN_DIR/QuotaBar" "$APP/Contents/MacOS/QuotaBar"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
ditto Sources/QuotaBar/ProviderIcons "$APP/Contents/Resources/ProviderIcons"
cp .build/checkouts/Sparkle/LICENSE "$APP/Contents/Resources/Sparkle-LICENSE.txt"
ditto "$BIN_DIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
/usr/libexec/PlistBuddy -c "Set :QBDistribution $MODE" "$APP/Contents/Info.plist"
# Preserve Sparkle's nested helper signatures. The enclosing app is ad-hoc signed;
# no Developer ID or notarization is claimed.
codesign --force --sign - --identifier local.quotabar.app "$APP"
codesign --verify --deep --strict "$APP"
if [[ "$MODE" == release ]]; then
    [[ "$(lipo -archs "$APP/Contents/MacOS/QuotaBar")" == arm64 ]]
fi
printf 'Packaged (%s): %s\n' "$MODE" "$APP"
