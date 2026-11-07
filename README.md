<img src="docs/images/app-icon.png" width="96" height="96" alt="QuotaBar icon">

# QuotaBar

**Your Codex subscription quota, in the macOS menu bar.**

QuotaBar shows remaining quota and time until reset without opening a terminal or dashboard. It is a native SwiftUI + AppKit app with Liquid Glass on macOS 26 and later.

[简体中文](README.zh-CN.md) · [MIT license](LICENSE)

```text
Weekly: 83% · 3d 6h
```

*Example values, not live account data.*

## Features

- **Account-level subscription quota** using your existing Codex sign-in.
- **Configurable menu bar:** show remaining quota, reset countdown, or just an icon; choose which returned windows to display.
- **Weekly by default.** Other windows appear only when the service reports them.
- **Automatic refresh:** every 1, 5, 10, or 15 minutes; defaults to 1 minute. Manual refresh is also available.
- **Native Liquid Glass** on macOS 26+, with system material on older supported macOS versions.
- **Multi-display positioning** for the quota panel and Settings.
- **Honest stale states:** failed requests retain the last reading with a `Stale` label.
- **Optional Launch at Login**, disabled by default.

No Dock icon, third-party package dependencies, analytics, or model-generation requests.

## Requirements

| | Requirement |
| --- | --- |
| Run | macOS 14 or later; Codex CLI signed in with a ChatGPT subscription |
| Build | Swift 6+ and the macOS 26+ SDK, provided by Xcode or Command Line Tools |
| Liquid Glass | macOS 26 or later |
| Tests | A logged-in macOS desktop session; some checks create native windows |

A newer SDK is required to compile the Liquid Glass APIs even when targeting older macOS versions. Local verification has been on Apple Silicon with Codex CLI `0.166.0`; Intel and older macOS runtime versions have not been verified.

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

The app is locally ad-hoc signed, not Developer ID signed or notarized. This repository does not currently provide a notarized installer or automatic updates.

To update a source installation:

```bash
git pull --ff-only
bash scripts/build.sh
```

## Use

Click the menu bar icon or quota text to open the panel. Use **Settings…** to:

- Toggle **Remaining quota** and **Reset countdown**.
- Select available quota windows.
- Change the refresh interval.
- Enable **Launch at Login**.
- Choose the Codex executable if auto-detection does not find it.

Turning off both metrics, or deselecting all windows, leaves the icon visible. Settings follow the screen where the panel was opened. Press **Escape** or click outside to dismiss the panel.

## How quota is read

Each refresh starts a short-lived `codex app-server --stdio` process and calls `account/rateLimits/read` after the initialization handshake.

**Refreshes make a network request through Codex.** QuotaBar is not an offline reader of local session logs. The countdown between requests is calculated locally.

The result belongs to the subscription account signed into Codex. Activity from Pi or another client is reflected only if it consumes that same subscription allowance. Independent API-key billing is not included.

QuotaBar does not send a model turn, scrape browser cookies, copy credentials, or modify Codex/Pi configuration. Codex manages its own authentication and credential refresh. Quota snapshots stay in memory; only app preferences are persisted.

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
```

This requests real quota and prints a summary without credentials or account identifiers. Treat the output as private usage data.

## Development

```bash
# Run the executable test suites; no real account requests
bash scripts/test.sh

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

See [CONTRIBUTING.md](CONTRIBUTING.md) for bug reports and pull requests.

## Uninstall

Turn off **Launch at Login**, quit QuotaBar, and move `~/Applications/QuotaBar.app` to the Trash.

To also remove saved display preferences:

```bash
defaults delete local.quotabar.app
```

This does not remove Codex or its login.

## License

[MIT](LICENSE). QuotaBar is an independent project and is not affiliated with or endorsed by OpenAI.
