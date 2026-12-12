# Contributing to AI Usage

Thanks for helping maintain and improve **AI Usage**. This guide covers day-to-day development, running tests, regenerating documentation screenshots, and submitting clean changes.

## Prerequisites

- macOS 14.0+ (Sonoma or newer)
- Xcode Command Line Tools (`swift` 5.10+, `codesign`, `iconutil`)
- Optional local CLIs for live `--check` verification (`claude`, `codex`, `agy`)

## Development Workflow

```bash
# Clone the repo
git clone https://github.com/mattmatson/ai-usage.git
cd ai-usage

# Run the offline unit test suite
swift test

# Run a single test class or case
swift test --filter ProviderParsersTests
swift test --filter QuotaModelsTests/testExpectedRemainingFractionPaceMath

# Run live provider diagnostics without launching the menu bar UI
swift run AIUsage --check

# Build, ad-hoc sign, and install /Applications/AI Usage.app
./scripts/build-app.sh
open "/Applications/AI Usage.app"
```

## Module Layout

The package is intentionally split into three SwiftPM targets in `Package.swift`:

- **`AIUsageCore`** (`Sources/AIUsageCore/`) — models, preferences, account discovery, fetchers/parsers, status bar renderer, popover UI, and the documentation screenshot renderer. Put all testable logic here.
- **`AIUsage`** (`Sources/AIUsage/`) — thin AppKit `@main` executable (`AppMain.swift`) wiring `NSStatusItem`, `NSPopover`, right-click menus, and CLI flags (`--check`, `--render-screenshots`).
- **`AIUsageTests`** (`Tests/AIUsageTests/`) — offline `XCTest` unit tests importing `@testable import AIUsageCore`.

## Testing Guidelines

1. **Keep tests 100% offline and deterministic.** Never hit live APIs, read the real `~/.codex` / `~/.claude` / Keychain, or depend on the host timezone.
   - Pass a temporary `homeDirectory` to `AccountDiscovery.discoverAll(customAccounts:homeDirectory:)`.
   - Pass fixed `Date`, `Calendar`, and `TimeZone` values when testing reset formatting or pace math.
   - Use `URLProtocol` mocks (`MockURLProtocol`) when testing HTTP status handling in fetchers.
   - Use the `sourceExecutor` closure on `UsageService.fetchAccount` to test multi-source fallback behavior.
2. **Test new parsers with realistic JSON fixtures.** When adding or changing provider fields, add a fixture test in `Tests/AIUsageTests/ProviderParsersTests.swift`.
3. **Never commit real credentials, tokens, account IDs, or personal emails** in fixtures, screenshots, or docs. Use synthetic placeholders like `alex@example.com` and `alex@acme.dev`.

## Updating Documentation Screenshots

Whenever you change the popover or Settings UI, regenerate the sanitized Retina screenshots under `docs/images/`:

```bash
swift run AIUsage --render-screenshots docs/images
```

This renders the real SwiftUI/AppKit `PopoverView` into offscreen `NSWindow` bitmaps at `2x` scale using deterministic synthetic data (`DocScreenshotRenderer.swift`). Visually inspect the updated PNGs before committing.

## Code & UI Conventions

- **Concurrency**: keep UI state on `@MainActor` and keep parallel network/subprocess work `nonisolated` so neither the GUI `RunLoop` nor headless `--check` mode can deadlock.
- **Popover animations**: avoid `.animation(.repeatForever(...), value:)` inside `NSPopover` (it can animate layout frame origin). Use `TimelineView` + `.transaction { $0.animation = nil }` as in `SpinningRefreshIcon`.
- **Custom menus**: set `.menuStyle(.button)`, `.buttonStyle(.plain)`, and `.menuIndicator(.hidden)` on custom-labeled `Menu` controls so macOS doesn’t duplicate or reorder chevrons.
- **Zero compiler warnings**: make sure `swift test` and `./scripts/build-app.sh` both finish cleanly with zero warnings.

## Pull Request / Commit Checklist

- [ ] `swift test` passes with 0 failures and 0 compiler warnings
- [ ] `./scripts/build-app.sh` succeeds and `"/Applications/AI Usage.app/Contents/MacOS/AIUsage" --check` runs cleanly
- [ ] UI changes include refreshed screenshots via `swift run AIUsage --render-screenshots docs/images`
- [ ] `README.md` / `docs/` updated if settings, providers, or CLI flags changed
- [ ] No real tokens, personal emails, or build outputs (`.build/`, `dist/`) staged
