#!/bin/bash
# Maintainer-only: produce a signed stable release DRAFT. Never publish.
set -euo pipefail
cd "$(dirname "$0")/.."
REPO=bestdonger/QuotaBar
KEY_ACCOUNT=QuotaBar-bestdonger
PLIST=Resources/Info.plist
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")"
TAG="v$VERSION"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$BUILD" =~ ^[1-9][0-9]*$ ]]
[[ -z "$(git status --porcelain)" ]] || { echo "Commit all changes first." >&2; exit 1; }
[[ "$(git branch --show-current)" == main ]]
SHA="$(git rev-parse HEAD)"
REMOTE_SHA="$(gh api "repos/$REPO/commits/main" --jq .sha)"
[[ "$SHA" == "$REMOTE_SHA" ]] || { echo "Push the verified commit to main first." >&2; exit 1; }
if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
    echo "$TAG already exists; drafts are not overwritten." >&2; exit 1
fi
# Check monotonically increasing build numbers against the latest public stable release.
LATEST="$(gh release list --repo "$REPO" --limit 100 --json tagName,isDraft,isPrerelease,isLatest --jq '.[] | select(.isLatest and (.isDraft|not) and (.isPrerelease|not)) | .tagName')"
if [[ -n "$LATEST" ]]; then
    OLD_BUILD="$(gh api "repos/$REPO/contents/Resources/Info.plist?ref=$LATEST" --jq .content | base64 --decode | plutil -extract CFBundleVersion raw -o - -)"
    [[ "$BUILD" -gt "$OLD_BUILD" ]] || { echo "Increment CFBundleVersion." >&2; exit 1; }
fi
NOTES="docs/releases/$VERSION.md"
[[ -f "$NOTES" ]]
OUT="$PWD/dist/releases/$VERSION"
[[ ! -e "$OUT" ]] || { echo "Output already exists: $OUT" >&2; exit 1; }

bash scripts/test.sh
python3 scripts/test-updates.py
STAGING="$(mktemp -d "${TMPDIR:-/tmp}/quotabar-release.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
bash scripts/package.sh release "$STAGING/QuotaBar.app"
TOOLS="$PWD/.build/artifacts/sparkle/Sparkle/bin"
PUBLIC_KEY="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$PLIST")"
[[ "$("$TOOLS/generate_keys" --account "$KEY_ACCOUNT" -p)" == "$PUBLIC_KEY" ]] || {
    echo "Signing Keychain account does not match SUPublicEDKey." >&2; exit 1;
}
# Exercise the packaged executable without starting quota polling or the updater.
"$STAGING/QuotaBar.app/Contents/MacOS/QuotaBar" --self-test
mkdir -p "$OUT"
ARCHIVE="QuotaBar-$VERSION-arm64.zip"
ditto -c -k --sequesterRsrc --keepParent "$STAGING/QuotaBar.app" "$OUT/$ARCHIVE"
cp "$NOTES" "$OUT/${ARCHIVE%.zip}.md"
"$TOOLS/generate_appcast" --account "$KEY_ACCOUNT" --maximum-deltas 0 --embed-release-notes \
    --download-url-prefix "https://github.com/$REPO/releases/download/$TAG/" "$OUT"
"$TOOLS/sign_update" --account "$KEY_ACCOUNT" --verify "$OUT/appcast.xml"
SIGNATURE="$(python3 - "$OUT/appcast.xml" <<'PY'
import sys
import xml.etree.ElementTree as ET
enclosure = ET.parse(sys.argv[1]).find('./channel/item/enclosure')
print(enclosure.attrib['{http://www.andymatuschak.org/xml-namespaces/sparkle}edSignature'])
PY
)"
"$TOOLS/sign_update" --account "$KEY_ACCOUNT" --verify "$OUT/$ARCHIVE" "$SIGNATURE"
(cd "$OUT" && shasum -a 256 "$ARCHIVE" appcast.xml > SHA256SUMS)
# Refuse to attach locally changed sources to the earlier commit.
[[ -z "$(git status --porcelain)" && "$(git rev-parse HEAD)" == "$SHA" ]]
gh release create "$TAG" --repo "$REPO" --target "$SHA" --draft \
    --title "QuotaBar $VERSION" --notes-file "$NOTES" \
    "$OUT/$ARCHIVE" "$OUT/appcast.xml" "$OUT/SHA256SUMS"
echo "Draft created. Review its assets and notes; publish manually only after approval."
