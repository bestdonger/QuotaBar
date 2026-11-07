#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
SANDBOX="$(mktemp -d "${TMPDIR:-/tmp}/quotabar-install-tests.XXXXXX")"
trap 'rm -rf "$SANDBOX"' EXIT
mkdir -p "$SANDBOX/bin" "$SANDBOX/source.app/Contents" "$SANDBOX/apps"
SOURCE="$SANDBOX/source.app"
DEST="$SANDBOX/apps/QuotaBar.app"
printf 'new' > "$SOURCE/Contents/version"
# Test doubles operate only on synthetic bundles under this temporary directory.
printf '%s\n' '#!/bin/bash' 'if [ "${FAIL_STAGE:-0}" = 1 ]; then exit 1; fi' '/bin/cp -R "$1" "$2"' > "$SANDBOX/bin/ditto"
printf '%s\n' '#!/bin/bash' 'for arg in "$@"; do last="$arg"; done' 'if [ "${FAIL_VERIFY:-}" = "$last" ]; then exit 1; fi' 'exit 0' > "$SANDBOX/bin/codesign"
chmod +x "$SANDBOX/bin/ditto" "$SANDBOX/bin/codesign"
export PATH="$SANDBOX/bin:$PATH" QUOTABAR_REGISTER_APP=0
old_bundle() {
    rm -rf "$DEST"
    mkdir -p "$DEST/Contents"
    printf 'old' > "$DEST/Contents/version"
    touch "$DEST/Contents/obsolete"
}
assert_old() {
    grep -qx old "$DEST/Contents/version"
    test -f "$DEST/Contents/obsolete"
}
old_bundle
bash "$ROOT/scripts/install.sh" "$SOURCE" "$DEST" >/dev/null
grep -qx new "$DEST/Contents/version"
test ! -e "$DEST/Contents/obsolete"
echo 'PASS install replaces the entire bundle without obsolete files'
old_bundle
if FAIL_STAGE=1 bash "$ROOT/scripts/install.sh" "$SOURCE" "$DEST" >/dev/null 2>&1; then exit 1; fi
assert_old
echo 'PASS staging failure preserves the installed app'
old_bundle
if FAIL_VERIFY="$DEST" bash "$ROOT/scripts/install.sh" "$SOURCE" "$DEST" >/dev/null 2>&1; then exit 1; fi
assert_old
echo 'PASS verification failure restores the complete old bundle'
rm -rf "$DEST"
if FAIL_VERIFY="$DEST" bash "$ROOT/scripts/install.sh" "$SOURCE" "$DEST" >/dev/null 2>&1; then exit 1; fi
test ! -e "$DEST"
echo 'PASS failed first install leaves no broken app'
test -z "$(find "$SANDBOX/apps" -name '.quotabar-install.*' -print)"
echo 'PASS installer leaves no staging app copies'
