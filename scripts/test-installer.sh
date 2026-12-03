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

# Headless CLI helpers (such as --ingest-antigravity-statusline) must not be killed or trigger a GUI relaunch,
# while an existing GUI instance is cleanly restarted.
mkdir -p "$DEST/Contents/MacOS"
/usr/bin/cc -x c - -o "$DEST/Contents/MacOS/QuotaBar" <<'EOF'
#include <unistd.h>
int main(void) { sleep(10); return 0; }
EOF
printf '%s\n' '#!/bin/sh' 'printf "%s\n" "$1" > "$OPEN_LOG"' > "$SANDBOX/bin/open"
chmod +x "$SANDBOX/bin/open"
"$DEST/Contents/MacOS/QuotaBar" --ingest-antigravity-statusline --cache-dir "$SANDBOX/cache" &
HELPER_PID=$!
trap 'kill "$HELPER_PID" 2>/dev/null || true; rm -rf "$SANDBOX"' EXIT
sleep 0.1
OPEN_LOG="$SANDBOX/open.log" bash "$ROOT/scripts/install.sh" "$SOURCE" "$DEST" >/dev/null
kill -0 "$HELPER_PID" 2>/dev/null
test ! -e "$SANDBOX/open.log"
kill "$HELPER_PID" 2>/dev/null || true
wait "$HELPER_PID" 2>/dev/null || true
echo 'PASS installer ignores headless statusLine helper and does not launch GUI'

mkdir -p "$DEST/Contents/MacOS"
/usr/bin/cc -x c - -o "$DEST/Contents/MacOS/QuotaBar" <<'EOF'
#include <unistd.h>
int main(void) { sleep(10); return 0; }
EOF
"$DEST/Contents/MacOS/QuotaBar" &
GUI_PID=$!
trap 'kill "$GUI_PID" 2>/dev/null || true; rm -rf "$SANDBOX"' EXIT
sleep 0.1
OPEN_LOG="$SANDBOX/open.log" bash "$ROOT/scripts/install.sh" "$SOURCE" "$DEST" >/dev/null
if kill -0 "$GUI_PID" 2>/dev/null; then exit 1; fi
grep -qx "$DEST" "$SANDBOX/open.log"
echo 'PASS installer restarts running GUI instance'

# A PID that exits between the two ps lookups must not trigger a GUI launch.
rm -f "$SANDBOX/open.log"
mkdir -p "$SANDBOX/mock-ps"
cat > "$SANDBOX/mock-ps/ps" <<EOF
#!/bin/sh
if [ "\$1" = "-axo" ]; then
    printf '999999 %s/Contents/MacOS/QuotaBar\n' "$DEST"
    exit 0
fi
exit 1
EOF
chmod +x "$SANDBOX/mock-ps/ps"
PATH="$SANDBOX/mock-ps:$PATH" OPEN_LOG="$SANDBOX/open.log" bash "$ROOT/scripts/install.sh" "$SOURCE" "$DEST" >/dev/null
test ! -e "$SANDBOX/open.log"
echo 'PASS installer skips vanished PIDs without launching GUI'

# Install paths containing flag-like tokens (e.g. "apps --check test") must still restart a running GUI.
FLAG_DEST="$SANDBOX/apps --check test/QuotaBar.app"
mkdir -p "$FLAG_DEST/Contents/MacOS"
/usr/bin/cc -x c - -o "$FLAG_DEST/Contents/MacOS/QuotaBar" <<'EOF'
#include <unistd.h>
int main(void) { sleep(10); return 0; }
EOF
"$FLAG_DEST/Contents/MacOS/QuotaBar" &
FLAG_GUI_PID=$!
trap 'kill "$FLAG_GUI_PID" 2>/dev/null || true; rm -rf "$SANDBOX"' EXIT
sleep 0.1
rm -f "$SANDBOX/open.log"
OPEN_LOG="$SANDBOX/open.log" bash "$ROOT/scripts/install.sh" "$SOURCE" "$FLAG_DEST" >/dev/null
if kill -0 "$FLAG_GUI_PID" 2>/dev/null; then exit 1; fi
grep -qx "$FLAG_DEST" "$SANDBOX/open.log"
echo 'PASS installer restarts GUI even when install path contains flag-like tokens'
