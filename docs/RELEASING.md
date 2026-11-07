# Releasing QuotaBar

[简体中文](RELEASING.zh-CN.md)

## Distribution contract

- Stable releases only, Apple Silicon, macOS 14+. Bundle ID stays `local.quotabar.app`.
- `scripts/build.sh` installs a **development** build; official updates are disabled.
- `scripts/package.sh release /absolute/new/path/QuotaBar.app` builds a release bundle without installing or launching it.
- Sparkle 2.10.1 is pinned in `Package.swift` and `Package.resolved`. Its framework and signed helpers are embedded; the containing app is ad-hoc signed.
- No Developer ID, notarization, or CI signing secrets. Sparkle Ed25519 signatures authenticate updates; they are **not** Apple signing and do not eliminate first-install Gatekeeper checks.
- The first official launch asks for automatic-check permission. Enabled checks run daily; downloading and installation require native user confirmation. System-profile reporting and automatic downloads are disabled.
- The feed is `https://github.com/bestdonger/QuotaBar/releases/latest/download/appcast.xml`. Every public stable release must include that asset, its signed ZIP and `SHA256SUMS`.
- Feeds and archives require signatures. Do not edit a signed feed, notes or ZIP in place: regenerate and sign them. The ZIP URL points to its specific version tag, not `latest`.

## Signing key

The publisher's Ed25519 private key is in the local login Keychain under account **QuotaBar-bestdonger** (Sparkle's signing-key item). Only its public key is in `Resources/Info.plist`. The release script checks that the Keychain public key matches before signing; it never exports the private key.

After `swift package resolve`, display the public key:

```bash
.build/artifacts/sparkle/Sparkle/bin/generate_keys --account QuotaBar-bestdonger -p
```

**Make a manual encrypted backup before publishing.** Choose a private directory outside this repository, then explicitly export:

```bash
umask 077
.build/artifacts/sparkle/Sparkle/bin/generate_keys \
  --account QuotaBar-bestdonger -x /absolute/private/backup/quotabar-signing-key
```

Move the export into encrypted offline storage or a password manager and remove the plaintext copy after verifying the backup. Never commit, upload, paste into chat, or attach it to a release. To restore on another trusted Mac, use `generate_keys --account QuotaBar-bestdonger -f /path/to/backup`, then verify the public key with `-p`.

**Losing the only private key breaks the existing signed-update chain.** There is no Developer ID fallback in this distribution. Generating a replacement key alone cannot update existing installations; users would need to reinstall manually. A planned key migration must be tested and authorized while the original key is still available.

## Prepare a draft

Requires Swift/macOS SDK from the README, Python 3, a logged-in desktop, GitHub CLI authenticated as a repository maintainer, and access to the local signing key.

1. Increment `CFBundleShortVersionString` and strictly increase integer `CFBundleVersion` in `Resources/Info.plist`. Keep `QBDistribution=development` in source.
2. Write `docs/releases/<version>.md` (English and Chinese).
3. Run `bash scripts/test.sh` and `python3 scripts/test-updates.py`; review the code and results.
4. Commit and push to `main`. The release script requires a clean tree and exact agreement with GitHub's `main`.
5. Run:

   ```bash
   bash scripts/release.sh
   ```

The script reruns both suites, packages arm64, checks the packaged executable without starting the updater or quota polling, generates a signed appcast with embedded notes, verifies the feed, computes hashes and creates **only a GitHub draft** tagged `v<version>`. It does not install the package, change the running app, publish the release, or export any key.

Artifacts remain under `dist/releases/<version>/`; app staging is removed. Existing output directories and releases are not overwritten. If preparation fails, inspect the failure and any existing remote draft; deliberately move the local output aside before retrying. Never mutate an already public version's assets.

## Review, then publish manually

Check the draft's target commit, version/build, Apple Silicon ZIP, embedded Sparkle framework/license, release notes, signed `appcast.xml` and hashes. Confirm both signatures and the ZIP's archive URL refer to this version. Back up the key.

**Publication is a separate, explicit human action.** In GitHub, publish as a stable release and mark it latest. Drafts and prereleases must not serve the stable feed. After publication, verify the unauthenticated `releases/latest/download/appcast.xml` URL and versioned ZIP are reachable and unchanged. The feed URL returns no usable release until a stable release is published.

An existing source installation must be switched manually to the first official ZIP after publication, replacing `~/Applications/QuotaBar.app` with the app quit. Preferences survive because the bundle ID is unchanged. Future official releases can use Sparkle. During draft preparation, leave the locally installed development app unchanged.

## Verification and limits

`scripts/test-updates.py` compiles a separate synthetic AppKit app using the pinned Sparkle framework. It uses unique bundle IDs, isolated preferences, a loopback-only HTTP feed and an ephemeral test key (deleted afterward). It clicks actual Sparkle permission/install/relaunch buttons in-process, checks that requests wait for consent, and exercises:

- Successful old-to-new bundle replacement, relaunch and preference preservation.
- No newer version.
- A tampered archive rejected before extraction.
- A tampered signed feed rejected without downloading.
- A missing download rejected while retaining the old app.

Logs and synthetic window captures remain in a printed temporary directory; temporary apps, served archives and test preferences are removed. Production QuotaBar and the publisher key are never used. HTTP/local networking exceptions exist only in the test app, not production metadata.

These tests are **not** a public GitHub-delivery test, a notarization test, an older-macOS compatibility certification, or a 24-hour scheduled-check soak test. Draft-only delivery cannot establish public URL reachability; verify that after authorized publication. The production executable also runs its self-checks inside the packaged bundle, with no real quota or update requests.
