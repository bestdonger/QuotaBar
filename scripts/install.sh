#!/bin/bash
# Transactional bundle replacement. Source must already be signed.
set -euo pipefail
SOURCE="${1:?Usage: install.sh SOURCE.app DESTINATION.app}"
DEST="${2:?Usage: install.sh SOURCE.app DESTINATION.app}"
PARENT="$(dirname "$DEST")"
mkdir -p "$PARENT"
WORK="$(mktemp -d "$PARENT/.quotabar-install.XXXXXX")"
OLD_MOVED=0
NEW_INSTALLED=0
COMMITTED=0
RUNNING=0

cleanup() {
    status=$?
    trap - EXIT
    if [ "$COMMITTED" -ne 1 ]; then
        if [ "$NEW_INSTALLED" -eq 1 ]; then
            if ! mv "$DEST" "$WORK/failed.app"; then
                printf 'Rollback blocked; recovery files retained at %s\n' "$WORK" >&2
                exit 1
            fi
        fi
        if [ "$OLD_MOVED" -eq 1 ]; then
            if ! mv "$WORK/previous.app" "$DEST"; then
                printf 'Rollback failed; original app retained at %s/previous.app\n' "$WORK" >&2
                exit 1
            fi
        fi
    fi
    rm -rf "$WORK"
    if [ "$RUNNING" -eq 1 ] && [ -d "$DEST" ]; then open "$DEST" || true; fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Stage and verify on the destination filesystem before touching the installed app.
ditto "$SOURCE" "$WORK/new.app"
codesign --verify --strict "$WORK/new.app"
while read -r pid command; do
    if [ "$command" = "$DEST/Contents/MacOS/QuotaBar" ]; then
        RUNNING=1
        kill -TERM "$pid" 2>/dev/null || true
        for attempt in {1..50}; do
            if ! kill -0 "$pid" 2>/dev/null; then break; fi
            sleep 0.1
        done
        if kill -0 "$pid" 2>/dev/null; then
            printf 'QuotaBar did not exit; installation left unchanged.\n' >&2
            exit 1
        fi
    fi
done < <(ps -axo pid=,comm=)

if [ -e "$DEST" ]; then
    mv "$DEST" "$WORK/previous.app"
    OLD_MOVED=1
fi
mv "$WORK/new.app" "$DEST"
NEW_INSTALLED=1
codesign --verify --strict "$DEST"
COMMITTED=1
touch "$DEST"
if [ "${QUOTABAR_REGISTER_APP:-1}" = 1 ]; then
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" || true
fi
printf 'Installed: %s\n' "$DEST"
