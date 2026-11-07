#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Stage outside indexed project folders, then update the one installed copy.
STAGING="$(mktemp -d "${TMPDIR:-/tmp}/quotabar-build.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
APP="$STAGING/QuotaBar.app"
DEST="$HOME/Applications/QuotaBar.app"
bash scripts/package.sh development "$APP"
bash scripts/install.sh "$APP" "$DEST"
printf '\nInstalled: %s\nLaunch: open "%s"\n' "$DEST" "$DEST"
