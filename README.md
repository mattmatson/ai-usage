# AI Usage

A lightweight native macOS menu bar app (SwiftUI + AppKit) for monitoring subscription quota limits across **Anthropic (Claude)**, **OpenAI (Codex / ChatGPT)**, and **Google Antigravity (Gemini)** — with per-provider multi-account support.

## Screenshots

<table>
  <tr>
    <td align="center">
      <img src="docs/images/popover-claude.png" alt="Claude usage popover (Light Mode)" width="340" /><br />
      <sub><strong>Claude</strong> — 5-hour session, weekly, and model-scoped limits with pace markers</sub>
    </td>
    <td align="center">
      <img src="docs/images/popover-openai-multiaccount.png" alt="OpenAI multi-account toggle" width="340" /><br />
      <sub><strong>OpenAI</strong> — per-provider subaccount switcher (Personal / Work) & reset credits</sub>
    </td>
  </tr>
  <tr>
    <td align="center">
      <img src="docs/images/popover-antigravity-dark.png" alt="Antigravity dark mode popover" width="340" /><br />
      <sub><strong>Antigravity (Gemini)</strong> — Dark Mode with Gemini + Claude &amp; GPT quota pools</sub>
    </td>
    <td align="center">
      <img src="docs/images/popover-settings.png" alt="Settings and Accounts pane" width="340" /><br />
      <sub><strong>Settings &amp; Accounts</strong> — manage subaccounts, menu bar layout, and Launch at Login</sub>
    </td>
  </tr>
</table>

## Features

- **Configurable menu bar icons** — choose which enabled providers appear in the macOS menu bar (e.g. pin **only Antigravity / Gemini** in the menu bar while keeping Claude and OpenAI accessible inside the popover), or use a **Single compact icon** pinned to a specific provider or lowest remaining quota.
- **Per-provider multi-account switching** — automatically discovers local accounts (including multiple OpenAI workspaces) and lets you toggle the active subaccount per provider from the popover, header menu, or right-click menu bar menu. Switching updates the menu bar percentage, status dot, tooltip, and quota cards immediately.
- **Pace-aware progress bars** — shows remaining quota percentages, local reset times (`Resets Today 18:42`, `Resets Dec 16, 05:54`), countdowns, and a vertical time-window pace marker showing expected remaining quota at steady usage.
- **Extra pools & reset credits** — displays model-scoped Claude windows (e.g. Fable), Antigravity’s secondary Claude & GPT pool, and OpenAI limit reset credits when available.
- **Native macOS UX** — `LSUIElement` menu bar app (no Dock icon), adapts to Light and Dark Mode, refreshes on wake from sleep, and supports optional **Launch at login** via a user LaunchAgent.

## Requirements

- macOS 14.0+ (Sonoma or newer)
- Swift 5.10+ / Xcode Command Line Tools (`swift`, `codesign`, `iconutil`)
- Signed-in local CLI(s) for whichever providers you enable:
  - **Claude**: `claude` (Claude Code OAuth credentials in macOS Keychain or `~/.claude/.credentials.json`)
  - **OpenAI**: `codex` (`~/.codex/auth.json`, CodexBar managed Codex homes, or OpenCodex accounts)
  - **Antigravity**: `agy` CLI (v1.5.22+ supporting `agy usage --json`)

## Build & Install

```bash
./scripts/build-app.sh
open "/Applications/AI Usage.app"
```

`scripts/build-app.sh` compiles the release binary with SwiftPM, generates `AppIcon.icns`, packages `dist/AI Usage.app`, ad-hoc signs the bundle, and installs it to `/Applications/AI Usage.app`.

## Testing & Diagnostics

Run the offline unit test suite (`XCTest`, zero network or real credential access):

```bash
swift test
```

Verify live fetching, account discovery, and pace calculations across your signed-in local accounts:

```bash
swift run AIUsage --check
# or against the installed app bundle:
"/Applications/AI Usage.app/Contents/MacOS/AIUsage" --check
```

Regenerate the documentation screenshots (rendered with sanitized demo data):

```bash
swift run AIUsage --render-screenshots docs/images
```

## Supported Providers & Account Discovery

All credentials stay local and are read strictly on demand when polling usage endpoints:

| Provider | Usage Source | Auto-Discovered Accounts |
| --- | --- | --- |
| **Anthropic (Claude)** | `claude` CLI `get_usage` (auto-refreshes OAuth tokens; falls back to `GET https://api.anthropic.com/api/oauth/usage`) | Default Claude Code Keychain item (`Claude Code-credentials` / `~/.claude/.credentials.json`) + sibling `~/.claude-*` config directories |
| **OpenAI (Codex)** | `GET https://chatgpt.com/backend-api/wham/usage` | `~/.codex/auth.json`, `~/Library/Application Support/CodexBar/managed-codex-accounts.json`, and active entries in `~/.opencodex/codex-accounts.json` (deduplicated by ChatGPT `account_id`, ranked by token freshness with automatic fallback) |
| **Antigravity (Gemini)** | `agy usage --json` | Default `agy` login + isolated T3 Antigravity profile directories containing `antigravity-acp/antigravity-oauth-token` |

### Adding Additional Subaccounts

Open the popover → **Settings** (gear icon) → **Accounts** → **+ Add** beside any provider:

- **Sign in new account (Terminal)…** — creates an isolated profile directory under `~/Library/Application Support/AIUsage/profiles/<provider>/<uuid>/` (`0700`) and opens Terminal with the isolated environment variable (`CLAUDE_CONFIG_DIR`, `CODEX_HOME`, or `HOME` + `AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1`).
- **Link existing folder / auth.json…** — points to an existing config directory or Codex `auth.json` without copying credentials.

Removing a custom account only deletes directories under `~/Library/Application Support/AIUsage/profiles/` and never modifies `~/.claude`, `~/.codex`, or third-party app directories.

## Project Structure

```text
.
├── Package.swift
├── CONTRIBUTING.md
├── Resources/
│   └── Info.plist
├── Sources/
│   ├── AIUsage/
│   │   └── AppMain.swift              # AppKit @main entry point, NSStatusItems, NSPopover, CLI flags
│   └── AIUsageCore/
│       ├── AccountDiscovery.swift     # Multi-account discovery, dedupe, Terminal sign-in launcher
│       ├── DocScreenshotRenderer.swift# Offscreen 2x Retina screenshot renderer with demo fixtures
│       ├── Models.swift               # Provider/account/window models, pace math, reset formatting
│       ├── PopoverView.swift          # SwiftUI popover UI, cards, subaccount toggle, inline Settings
│       ├── Preferences.swift          # UserDefaults settings + LaunchAgent manager
│       ├── StatusBarRenderer.swift    # Menu bar icon + tabular percentage + colored status dot
│       └── UsageService.swift         # Parallel async fetchers & JSON parsers for all 3 providers
├── Tests/AIUsageTests/
│   ├── AccountDiscoveryTests.swift    # Temp-dir discovery, dedupe, and freshness ranking tests
│   ├── FetcherBehaviorTests.swift     # Source fallback and HTTP error mapping tests
│   ├── PreferencesTests.swift         # Menu bar visibility filtering & preference persistence tests
│   ├── ProviderParsersTests.swift     # Claude, OpenAI, and Antigravity JSON parser tests
│   └── QuotaModelsTests.swift         # Pace math, reset formatting, health, and metric selection tests
├── docs/
│   ├── architecture.md                # Architecture & design notes
│   ├── development.md                 # Developer usage, resetting state, and troubleshooting
│   └── images/                        # Documentation screenshots
└── scripts/
    └── build-app.sh                   # Release build, icon generation, ad-hoc signing, /Applications install
```

## Documentation

- [CONTRIBUTING.md](CONTRIBUTING.md) — contributing workflow, testing guidelines, and PR checklist
- [docs/development.md](docs/development.md) — developer usage guide, state management, and provider troubleshooting
- [docs/architecture.md](docs/architecture.md) — internal architecture, concurrency model, and extending providers
