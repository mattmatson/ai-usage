# Developer Usage & Troubleshooting Guide

Practical commands for running, testing, debugging, and troubleshooting **AI Usage** locally.

## Running & Building

| Task | Command |
| --- | --- |
| Run all unit tests | `swift test` |
| Run a specific test suite | `swift test --filter AccountDiscoveryTests` |
| Run a specific test method | `swift test --filter FetcherBehaviorTests/testFetchAccountFallsBackWhenPrimarySourceFails` |
| Build debug binary | `swift build` |
| Build release `.app` & install to `/Applications` | `./scripts/build-app.sh` |
| Run live provider & subaccount diagnostics | `swift run AIUsage --check` (or `"/Applications/AI Usage.app/Contents/MacOS/AIUsage" --check`) |
| Regenerate docs screenshots | `swift run AIUsage --render-screenshots docs/images` |
| Launch installed app | `open "/Applications/AI Usage.app"` |
| Stop running app | `pkill -x AIUsage` |

## Managing Settings & State

### Inspect or Reset Preferences

Settings are stored in standard macOS `UserDefaults` under bundle ID `com.mattmatson.aiusage`:

```bash
# Inspect stored settings (enabled providers, selected subaccounts, refresh interval, etc.)
defaults read com.mattmatson.aiusage

# Reset all app preferences to defaults
defaults delete com.mattmatson.aiusage
```

### App-Managed Account Profiles

Accounts added via **Settings → Accounts → + Add → Sign in new account (Terminal)…** store their isolated CLI config directories under:

```text
~/Library/Application Support/AIUsage/profiles/<provider>/<uuid>/
```

Deleting a custom account in Settings removes its folder if (and only if) it lives inside that directory. System directories (`~/.claude`, `~/.codex`, CodexBar homes, and `~/.opencodex`) are never modified or deleted.

### Launch at Login (LaunchAgent)

Enabling **Launch at login** writes a user LaunchAgent plist at:

```text
~/Library/LaunchAgents/com.mattmatson.aiusage.plist
```

You can inspect or remove it manually at any time:

```bash
cat ~/Library/LaunchAgents/com.mattmatson.aiusage.plist
rm -f ~/Library/LaunchAgents/com.mattmatson.aiusage.plist
```

## Troubleshooting Providers

Start by running the CLI diagnostic check to see every discovered account, active selection (`*`), error message, and computed pace marker:

```bash
"/Applications/AI Usage.app/Contents/MacOS/AIUsage" --check
```

### Anthropic (Claude)

- **“Sign in with Claude Code (`claude`) to load limits.”**
  Run `claude` in your terminal and complete OAuth sign-in. Verify the Keychain item exists (metadata only, without printing secrets):
  ```bash
  security find-generic-password -s "Claude Code-credentials"
  ```
- **“Session expired. Re-run `claude` for this account.”**
  Launch `claude` (or `CLAUDE_CONFIG_DIR=<dir> claude` for an isolated profile) to refresh the OAuth token, then click Refresh.
- **Custom Claude profiles (`CLAUDE_CONFIG_DIR`)**: Claude Code stores Keychain tokens under `Claude Code-credentials-<first-8-hex-of-sha256(realPath)>` or `<dir>/.credentials.json`. Both are checked automatically.

### OpenAI (Codex)

- **Only one account appears when you have multiple workspaces**:
  Verify where your second workspace’s `auth.json` is stored. Auto-discovery reads:
  1. `~/.codex/auth.json`
  2. `~/Library/Application Support/CodexBar/managed-codex-accounts.json`
  3. Non-deleted entries in `~/.opencodex/codex-accounts.json`
  If another account lives elsewhere, link it via **Settings → Accounts → OpenAI → + Add → Link auth.json or folder…**.
- **Stale token on one copy of an account**:
  When multiple local files share the same ChatGPT `account_id`, `AccountDiscovery` ranks them by freshness (`exp`, `last_refresh`, file mtime) and automatically falls back to alternate copies if the primary returns an error or `401`.
- **Re-authenticating an isolated profile**:
  Run `CODEX_HOME=<profile-dir> codex login`, then click Refresh.

### Antigravity (Gemini)

- **“Could not find `agy` CLI.”**
  The app checks any custom path in Settings, `~/.local/bin/agy`, `/opt/homebrew/bin/agy`, `/usr/local/bin/agy`, `~/.homebrew/bin/agy`, and `PATH`. Set the full path under **Settings → General → Antigravity CLI path**.
- **Verify `agy` directly**:
  ```bash
  agy --version       # requires 1.5.22+
  agy usage --json
  ```
- **Adding a second Antigravity Google account**:
  Use **Settings → Accounts → Antigravity → + Add → Sign in new account (Terminal)…**, which runs `agy` with `HOME=<isolated-dir> AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1` so the new account writes an isolated file token instead of overwriting your default macOS Keychain login.

## Writing New Tests

Tests live under `Tests/AIUsageTests/`:

- `QuotaModelsTests.swift` — clamping, health levels, pace calculation, reset formatting, countdowns, menu bar metric selection, ISO-8601 parsing.
- `ProviderParsersTests.swift` — JSON response decoding for Claude, OpenAI, and Antigravity.
- `AccountDiscoveryTests.swift` — temporary directory fixtures for multi-account discovery, deduplication, freshness ranking, and custom accounts.
- `FetcherBehaviorTests.swift` — multi-source fallback order and HTTP error mapping via `MockURLProtocol`.

To add a new test file, place it in `Tests/AIUsageTests/`, import `@testable import AIUsageCore`, and run `swift test`.
