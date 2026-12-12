# Architecture & Maintenance Notes

## Overview

**AI Usage** is a pure Swift (`SwiftPM`) macOS menu bar application with zero external package dependencies. Core logic and views live in the `AIUsageCore` library target so everything can be unit-tested offline via `swift test`, while the thin `AIUsage` executable target wires up AppKit (`NSStatusItem`, `NSPopover`, `NSMenu`, `NSOpenPanel`) and CLI flags (`--check`, `--render-screenshots`).

```text
AIUsage (executable: AppMain / AppDelegate)
  └── AIUsageCore (library target, tested by AIUsageTests)
        ├── Preferences (@MainActor, UserDefaults + LaunchAgent plist)
        ├── UsageService (@MainActor state + nonisolated TaskGroup fetchers & parsers)
        │     └── AccountDiscovery (local account enumeration, dedupe & freshness ranking)
        ├── StatusBarRenderer (template glyph + attributed % + non-template dot)
        ├── PopoverView (SwiftUI cards, subaccount switcher, inline Settings)
        └── DocScreenshotRenderer (offscreen NSWindow 2x Retina screenshot generator)
```

## Key Design Decisions

### 1. Concurrency & `--check` Mode
- `UsageService` is `@MainActor` for published SwiftUI state (`accountsByProvider`, `snapshotsByAccountID`, `isRefreshing`, `lastUpdated`), while `UsageService.fetchAll(accounts:customAgyPath:)` is `nonisolated static` so parallel network/CLI fetches run entirely off the main actor.
- `AIUsageApp.main()` checks for `--check` and runs `UsageService.fetchAll` inside `Task.detached` before waiting on a semaphore, avoiding `@MainActor` deadlocks when running headlessly without an AppKit `RunLoop`.
- `ProcessRunner` drains `stdout` and `stderr` concurrently on separate dispatch queues with a bounded timeout timer so subprocesses cannot stall on full pipe buffers.

### 2. Credential Handling & Privacy
- **No tokens are persisted or logged by the app.** Tokens are read on demand in memory for each poll.
- **Claude Keychain access**: invokes `/usr/bin/security find-generic-password -s "<service>" -w` instead of `SecItemCopyMatching`. Because `/usr/bin/security` is already on Claude Code’s Keychain ACL, ad-hoc signed builds avoid repeated macOS Keychain password prompts. For custom `CLAUDE_CONFIG_DIR` directories, the fetcher checks both the standard hashed Keychain service (`Claude Code-credentials-<sha256-prefix-8>`) and `<dir>/.credentials.json`.
- **OpenAI deduplication & fallback**: `AccountDiscovery` inspects `~/.codex/auth.json`, CodexBar’s `managed-codex-accounts.json`, and non-deleted entries in `~/.opencodex/codex-accounts.json`. Entries sharing a ChatGPT `account_id` are merged into one `ProviderAccount`, ordered by freshness (JWT `exp` / `last_refresh` / file `mtime`). Non-winning copies are kept in `fallbackSources` and automatically tried if the primary token returns an error or `401`.
- **Isolated Antigravity profiles**: when a profile stores `antigravity-acp/antigravity-oauth-token` instead of `.gemini/antigravity-cli/antigravity-oauth-token`, `AntigravityFetcher` stages a temporary `0700` home directory with a `0600` token copy for `agy usage --json` and deletes it via `defer` immediately upon exit.

### 3. Menu Bar & Popover UI Details
- **Colored status dots in the menu bar**: `StatusBarRenderer` uses a template SF Symbol for the leading provider glyph (adapting automatically to light/dark menu bars), an `NSAttributedString` for tabular digits, and a non-template `NSImage` inside an `NSTextAttachment` so the green/amber/red status dot retains its color instead of being tinted monochrome.
- **Refresh button animation**: `SpinningRefreshIcon` uses `TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isSpinning))` with `.transaction { $0.animation = nil }`. Avoid replacing this with `.animation(.repeatForever(...), value:)` — inside `NSPopover`, repeating implicit animations can capture layout geometry and loop the button’s position.
- **Menu indicators**: custom-labeled `Menu` controls set `.menuIndicator(.hidden)` so macOS does not draw a duplicate disclosure chevron next to custom SF Symbol chevrons.

### 4. Pace Calculation
For any `QuotaWindow` with a known `resetDate` and `windowDurationSeconds` (5 hours = `18,000s`, Weekly = `604,800s`):

```text
expectedRemainingFraction = clamp((resetDate - now) / windowDurationSeconds, 0, 1)
```

Both the filled remaining bar and the vertical pace tick mark measure from the left edge (`0%` → `100%`). When the fill bar extends past the tick mark, usage is slower than a steady pace across the window.

### 5. Packaging & Launch at Login
- `scripts/build-app.sh` builds in release mode, renders all macOS `.iconset` resolutions via an inline Swift/AppKit script, packs them with `iconutil`, ad-hoc signs with `codesign --force --deep --sign -`, and installs to `/Applications/AI Usage.app`.
- Launch at Login writes/removes `~/Library/LaunchAgents/com.mattmatson.aiusage.plist` (instead of `SMAppService`) so ad-hoc signed local builds start reliably at login without notarization.

## Adding a New Provider

1. Add a case to `SubscriptionProvider` (and `PopoverSelection`) in `Sources/AIUsageCore/Models.swift` and `Preferences.swift`, plus an enabled toggle in `Preferences`.
2. Add credential source variant(s) to `AccountSource` in `Models.swift` and discovery logic in `AccountDiscovery.swift`.
3. Implement a fetcher and pure `parseUsageJSON` helper in `UsageService.swift` returning `AccountSnapshot` with normalized `QuotaWindow` entries (`remainingFraction` in `0...1`).
4. Wire the new toggle in `SettingsPaneView` (`PopoverView.swift`), add offline unit tests in `Tests/AIUsageTests/`, and confirm live parsing via `swift run AIUsage --check`.
