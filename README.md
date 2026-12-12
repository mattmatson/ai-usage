# AI Usage

A lightweight native macOS menu bar app (SwiftUI + AppKit) for monitoring subscription quota limits across **Anthropic (Claude)**, **OpenAI (Codex / ChatGPT)**, and **Google Antigravity (Gemini)** — with per-provider multi-account support.

## Features

- **Three provider categories** — **Claude**, **OpenAI**, and **Antigravity (Gemini)** — displayed either as separate menu bar icons (`88% •`) or a single compact merged icon.
- **Per-provider multi-account switching** — automatically discovers local accounts (including multiple OpenAI workspaces) and lets you toggle the active subaccount per provider from the popover, header menu, or right-click menu bar menu. Switching updates the menu bar percentage, status dot, tooltip, and quota cards immediately.
- **Pace-aware progress bars** — shows remaining quota percentages, local reset times (`Resets Today 22:49`, `Resets Dec 15, 11:59`), countdowns, and a vertical time-window pace marker showing expected remaining quota at steady usage.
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

### CLI Diagnostics

Verify live fetching, account discovery, and pace calculations across all detected accounts without opening the GUI:

```bash
"/Applications/AI Usage.app/Contents/MacOS/AIUsage" --check
```

## Supported Providers & Account Discovery

All credentials stay local and are read strictly on demand when polling usage endpoints:

| Provider | Usage Source | Auto-Discovered Accounts |
| --- | --- | --- |
| **Anthropic (Claude)** | `GET https://api.anthropic.com/api/oauth/usage` | Default Claude Code Keychain item (`Claude Code-credentials` / `~/.claude/.credentials.json`) + sibling `~/.claude-*` config directories |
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
├── Resources/
│   └── Info.plist
├── Sources/AIUsage/
│   ├── AccountDiscovery.swift   # Multi-account discovery, dedupe, Terminal sign-in launcher
│   ├── AppMain.swift            # NSApplication entry point, NSStatusItems, NSPopover, --check CLI
│   ├── Models.swift             # Provider/account/window models, pace math, reset formatting
│   ├── PopoverView.swift        # SwiftUI popover UI, cards, subaccount toggle, inline Settings
│   ├── Preferences.swift        # UserDefaults settings + LaunchAgent manager
│   ├── StatusBarRenderer.swift  # Menu bar icon + tabular percentage + colored status dot
│   └── UsageService.swift       # Parallel async fetchers for Claude, OpenAI, and Antigravity
├── docs/
│   └── architecture.md          # Design notes, concurrency model, and maintenance guide
└── scripts/
    └── build-app.sh             # Release build, icon generation, ad-hoc signing, /Applications install
```

See [docs/architecture.md](docs/architecture.md) for implementation details and extension notes.
