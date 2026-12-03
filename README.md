<img src="docs/images/app-icon.png" width="96" height="96" alt="QuotaBar icon">

# QuotaBar

**Codex and Antigravity subscription quotas in the macOS menu bar.**

QuotaBar shows remaining quota and time until reset without opening a terminal or dashboard. It is a native SwiftUI + AppKit app with Liquid Glass on macOS 26 and later.

[简体中文](README.zh-CN.md) · [MIT license](LICENSE)

Example menu bar with both weekly quotas selected

<img src="Sources/QuotaBar/ProviderIcons/codex.svg" width="14" height="14" alt="Codex"> <code>83% · 3d 6h</code><br>
<img src="Sources/QuotaBar/ProviderIcons/antigravity.svg" width="14" height="14" alt="Antigravity"> <code>92% · 5d 2h</code>

## Features

- **Account-level subscription quota & purchased credits** using your existing Codex sign-in. Purchased credits appear in the Codex panel section when available and can optionally be shown in the menu bar.
- **Configurable menu bar:** show remaining quota, reset countdown, Codex Credits, or just an icon; choose which returned windows to display.
- **Interactive Antigravity `statusLine` cache** adds a second menu bar row for Gemini Weekly below Codex with zero background CLI polling or extra backend calls. Optional manual CLI refresh (`agy usage --json`) is available in Settings. Each row uses its provider icon and the panel lists all reported model groups.
- **Weekly by default.** Other windows appear only when the service reports them.
- **Automatic refresh:** every 1, 5, 10, or 15 minutes; defaults to 1 minute. Manual refresh is also available.
- **Native Liquid Glass** on macOS 26+, with a unified glass title bar and content area in Settings. Older supported macOS versions use system material.
- **Multi-display positioning** for the quota panel and Settings.
- **Honest stale states:** failed requests retain the last reading with a `Stale` label.
- **Optional Launch at Login**, disabled by default.
- **Signed self-updates** in official release packages, powered by Sparkle 2. Checks are opt-in; downloads and installation require confirmation.

No Dock icon, analytics, or model-generation requests. Sparkle is the only third-party package dependency.

## Requirements

| | Requirement |
| --- | --- |
| Run | macOS 14 or later; Codex CLI signed in with a ChatGPT subscription |
| Build | Swift 6+ and the macOS 26+ SDK, provided by Xcode or Command Line Tools |
| Liquid Glass | macOS 26 or later |
| Tests | A logged-in macOS desktop session; some checks create native windows |

A newer SDK is required to compile the Liquid Glass APIs even when targeting older macOS versions. Local verification has been on Apple Silicon with Codex CLI `0.166.0`; Intel and older macOS runtime versions have not been verified.

## Official packages and updates

**[Download QuotaBar 0.3.0 for Apple Silicon](https://github.com/bestdonger/QuotaBar/releases/download/v0.3.0/QuotaBar-0.3.0-arm64.zip)** · macOS 14 or later · [Release notes](docs/releases/0.3.0.md)

- **First install or switching from a source build** — Extract the ZIP, quit QuotaBar if it is running, and move `QuotaBar.app` to `~/Applications/`, replacing the existing copy. Your preferences carry over.
- **Already using the official 0.2.0 package** — Open **Settings → Updates → Check for Updates…** to upgrade in place.
- **Want the Antigravity row?** On the published 0.3.0 ZIP above, follow the [0.3.0 collector guide](https://github.com/bestdonger/QuotaBar/blob/v0.3.0/README.md#personal-antigravity-snapshot). Source builds from `main` (and newer releases) read interactive `agy` `statusLine` reports locally with no background CLI polling. Codex works on its own.

Packages are ad-hoc signed, **not Apple Developer ID signed or notarized**. On first launch, macOS may block the app. If you trust this release, try opening it, then use **System Settings → Privacy & Security → Open Anyway** if offered. Update signatures do not remove Gatekeeper's first-install checks; do not disable Gatekeeper globally.

The first official-package launch asks whether to check automatically. If enabled, Sparkle checks the latest public stable GitHub Release daily while the app runs. **Settings → Updates** also provides **Check for Updates…** and the automatic-check toggle. Native dialogs show release notes and ask before downloading and installing. Signed feeds and archives are verified; background failures do not interrupt quota display. Checks contact GitHub and its download infrastructure; system-profile reporting is disabled.

## Install from source

First, install [Codex CLI](https://developers.openai.com/codex/cli/) and sign in:

```bash
codex login
```

Then build QuotaBar:

```bash
git clone https://github.com/bestdonger/QuotaBar.git
cd QuotaBar
bash scripts/build.sh
open ~/Applications/QuotaBar.app
```

**The build script installs directly to `~/Applications/QuotaBar.app`.** If QuotaBar is running, it closes the app, replaces it, and reopens it. Preferences are preserved. Installation verifies the new bundle and restores the old one if post-install verification fails.

Source builds are locally ad-hoc signed, not Developer ID signed or notarized. Their Settings identify them as development builds and disable official self-updates.

To update a source installation:

```bash
git pull --ff-only
bash scripts/build.sh
```

## Use

Click the menu bar icon or quota text to open the panel. Use **Settings…** to:

- Toggle **Remaining quota** and **Reset countdown**.
- Select available quota windows and optionally show **Codex Credits** in the menu bar.
- Change the refresh interval.
- Enable **Launch at Login**.
- Choose the Codex or Antigravity (`agy`) executable if auto-detection does not find it.

Turning off both metrics, or deselecting all windows, leaves the icon visible. Settings follow the screen where the panel was opened. Press **Escape** or click outside to dismiss the panel.

## How quota is read

Each Codex refresh starts a short-lived `codex app-server --stdio` process and calls `account/rateLimits/read` after the initialization handshake.

**Refreshes make a network request through Codex.** QuotaBar is not an offline reader of local session logs. The countdown between requests is calculated locally.

The result belongs to the subscription account signed into Codex. Activity from Pi or another client is reflected only if it consumes that same subscription allowance. Independent API-key billing is not included.

QuotaBar does not send a model turn, scrape browser cookies, copy credentials, or modify Codex/Pi configuration. Codex manages its own authentication and credential refresh. Codex quota snapshots stay in memory.

### Antigravity (`statusLine` cache & manual `agy usage --json`)

In source builds from `main` (and releases newer than 0.3.0), QuotaBar **never polls `agy` in the background**, following Antigravity's official guidance ([`antigravity-cli#2053`](https://github.com/google-antigravity/antigravity-cli/issues/2053)) and avoiding upstream concurrent-startup session resumption ([`antigravity-cli#1884`](https://github.com/google-antigravity/antigravity-cli/issues/1884)).

Instead, add QuotaBar's built-in silent ingest command to `~/.gemini/antigravity-cli/settings.json` so interactive `agy` sessions cache sanitized quota buckets locally (with `stack_with_default: true` to keep `agy`'s built-in status line):

```json
{
  "statusLine": {
    "type": "command",
    "command": "'/Users/<you>/Applications/QuotaBar.app/Contents/MacOS/QuotaBar' --ingest-antigravity-statusline >/dev/null 2>&1 || :",
    "stack_with_default": true
  }
}
```

The ingest command strips email, workspace, conversation, and transcript fields, writes only when a session reports a new or changed quota balance (throttling identical cross-session writes within 30s so repeated idle callbacks never hide staleness), and saves only quota buckets to `~/Library/Application Support/QuotaBar/antigravity-quota.json` (`0600`). QuotaBar watches that file, restores the last cached reading across restarts, and marks it `Stale` once older than `max(5 minutes, Refresh interval + 30s)` or past a reset time.

If you want an on-demand reading without opening interactive `agy`, **Settings → Antigravity connection → Refresh Now (CLI)** manually runs `agy usage --json` (`agy` 1.5.22+) and updates the cache. Avoid clicking **Refresh Now (CLI)** while another interactive `agy` turn is actively running until `antigravity-cli#1884` is fixed upstream.

> **Using the published 0.3.0 ZIP?** That release still reads snapshots from the external LaunchAgent collector—follow the [0.3.0 collector instructions](https://github.com/bestdonger/QuotaBar/blob/v0.3.0/README.md#personal-antigravity-snapshot) and keep the collector installed until you upgrade.
>
> **After upgrading from 0.3.0**, launch the upgraded QuotaBar once first (so any custom `agy` path from the old LaunchAgent is migrated automatically), then remove the obsolete LaunchAgent collector (keeping `antigravity-quota.json` if you want to retain the last cached reading):
>
> ```bash
> launchctl bootout "gui/$(id -u)/local.quotabar.antigravity" 2>/dev/null || true
> rm -f "$HOME/Library/LaunchAgents/local.quotabar.antigravity.plist" \
>       "$HOME/Library/Application Support/QuotaBar/antigravity_collector.py" \
>       "$HOME/Library/Application Support/QuotaBar/collector-session.json"
> ```

### What is intentionally not shown

- **Account-wide token counts:** the quota response used by QuotaBar does not provide them. Local session counters are not presented as account totals.
- **Subscription expiry or renewal dates:** the countdown is for **quota reset**, not billing.
- **Invented quota windows:** if Weekly is absent, the default selection shows `Weekly: Unavailable`. Select another returned window in Settings if needed.

## Troubleshooting

| State | Meaning / action |
| --- | --- |
| `Unavailable` | No successful reading yet. Check Codex installation and subscription sign-in. |
| `Stale` | The reading is old or a refresh failed. Check the error and last-update time in the panel. |
| `Reset pending` | The previous reset time has passed; QuotaBar is waiting for a fresh service reading. |
| `Restricted` | The service explicitly reported that ordinary subscription usage is unavailable. |
| Sign-in required | Run `codex login` in Terminal, then click **Refresh Now**. |
| Executable not found | Use **Choose executable…** in Settings. Auto-detection checks `~/.local/bin`, Homebrew paths, and `PATH`. |

Failed requests use exponential retry backoff. QuotaBar never turns a failed request into 0% remaining or assumes a reset means 100% available.

For a read-only connection check:

```bash
~/Applications/QuotaBar.app/Contents/MacOS/QuotaBar --check
~/Applications/QuotaBar.app/Contents/MacOS/QuotaBar --check-antigravity
```

This requests real quota and prints a summary without credentials or account identifiers. Treat the output as private usage data.

## Development

```bash
# Run the executable test suites; no real account requests
bash scripts/test.sh

# Exercise real Sparkle dialogs, signature rejection, installation and relaunch
# Uses temporary apps, a localhost feed and an ephemeral test key; no publisher key
python3 scripts/test-updates.py

# Render synthetic fixtures and exercise windows on attached displays
swift run --build-system native QuotaBar --self-test --render-fixtures "$PWD/dist/qa"
```

Tests cover parsing, RPC transport, refresh races, display coordinates, constrained SwiftUI layouts, preferences, and installer rollback. Self-tests use injected quota data and isolated preferences. Installer tests operate on synthetic bundles.

The scripts currently select SwiftPM's native build system explicitly. Recent Swift versions may print a deprecation warning for this option.

| Path | Purpose |
| --- | --- |
| `Sources/QuotaCore/` | Quota parsing, formatting, RPC transport, window geometry |
| `Sources/QuotaBar/` | App state, native panels, Liquid Glass, settings, UI checks |
| `Tests/QuotaCoreTests/` | Standalone core test runner; no XCTest dependency |
| `scripts/` | Build, transactional installation, tests, icon generation |
| `Resources/` | App metadata and icon |

See [CONTRIBUTING.md](CONTRIBUTING.md) for bug reports and pull requests, and [Releasing](docs/RELEASING.md) for packaging, signing-key backup and the draft-only release workflow.

## Uninstall

Turn off **Launch at Login**, quit QuotaBar, and move `~/Applications/QuotaBar.app` to the Trash. If you previously installed the 0.3.0 Antigravity LaunchAgent collector, remove it with the cleanup command above.

To also remove saved display preferences:

```bash
defaults delete local.quotabar.app
```

This does not remove Codex or its login.

## License

[MIT](LICENSE). Sparkle's license and third-party notices are included in the packaged app at `Contents/Resources/Sparkle-LICENSE.txt` and in its framework. QuotaBar is an independent project and is not affiliated with or endorsed by OpenAI.
