# Contributing

Bug reports and small, focused pull requests are welcome. English and Chinese are both fine.

## Report a bug

Include:

- macOS version, Mac architecture, and Codex CLI version (`codex --version`).
- What you expected, what happened, and reproduction steps.
- For window-placement bugs: display arrangement, scaling, and whether you used a mouse, keyboard, or accessibility action.
- A redacted screenshot or the error shown in QuotaBar, if useful.

Do **not** attach `auth.json`, access tokens, session logs, prompts, email addresses, or unredacted account usage.
You do not need to share credentials to report a bug.

## Make a change

1. Fork and clone the repository.
2. Keep the change focused and add a regression check where practical.
3. Run `bash scripts/test.sh` in a macOS desktop session.
4. For UI changes, also run the synthetic visual checks from the README and describe what you verified.

The build script installs into `~/Applications/QuotaBar.app` and restarts an existing instance.
For compilation without installation, use:

```bash
swift build --build-system native --product QuotaBar
```

Tests must use injected quota responses, not real credentials or live account requests.
Use the app's `--check` command only when you explicitly want to verify your own connection.

Keep the app native, lightweight, and clear about data freshness. Do not estimate account-wide token usage
from quota percentages or present local session statistics as account totals.

## Update-related changes

Run `python3 scripts/test-updates.py` in addition to the regular suite. It uses isolated synthetic apps and an ephemeral key; it never installs over QuotaBar or uses the publisher key. Do not add official-update opt-ins to development builds or commit signing secrets. Release procedures and manual key backup are documented in [Releasing](docs/RELEASING.md).

## Assets and license

The icon source is in `scripts/generate-icon.swift`. Regenerate the app icon and README image with:

```bash
swift scripts/generate-icon.swift
```

Contributions are distributed under the project's [MIT license](LICENSE).
