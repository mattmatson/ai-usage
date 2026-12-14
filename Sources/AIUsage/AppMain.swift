import AppKit
import SwiftUI
import Combine
import UniformTypeIdentifiers
import AIUsageCore

@main
final class AIUsageApp {
    static func main() {
        if let idx = CommandLine.arguments.firstIndex(of: "--render-screenshots") {
            let outputPath = (idx + 1 < CommandLine.arguments.count)
                ? CommandLine.arguments[idx + 1]
                : "docs/images"
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            do {
                try MainActor.assumeIsolated {
                    try DocScreenshotRenderer.renderAll(to: URL(fileURLWithPath: outputPath, isDirectory: true))
                }
                print("Rendered screenshots to \(outputPath)")
            } catch {
                fputs("Screenshot render failed: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
            return
        }

        if CommandLine.arguments.contains("--check") {
            let sem = DispatchSemaphore(value: 0)
            Task.detached {
                let discovered = AccountDiscovery.discoverAll(customAccounts: [])
                let allAccounts = SubscriptionProvider.allCases.flatMap { discovered[$0] ?? [] }
                let results = await UsageService.fetchAll(accounts: allAccounts, customAgyPath: "")

                for provider in SubscriptionProvider.allCases {
                    let accounts = discovered[provider] ?? []
                    print("=== \(provider.displayName) (\(accounts.count) account\(accounts.count == 1 ? "" : "s")) ===")
                    for (idx, account) in accounts.enumerated() {
                        let marker = idx == 0 ? "*" : " "
                        let snap = results[account.id]
                        let emailPart = (snap?.accountLabel ?? account.email).map { " <\($0)>" } ?? ""
                        let status = snap?.errorMessage ?? "OK (\(snap?.planLabel ?? provider.displayName))"
                        print(" \(marker) \(account.chipLabel)\(emailPart) — \(status)")
                        if let snap {
                            for w in snap.windows {
                                let pace = w.expectedRemainingFraction().map { String(format: "pace=%.0f%%", $0 * 100) } ?? "pace=n/a"
                                print("     - \(w.title)\(w.badge.map { " [\($0)]" } ?? ""): \(w.remainingPercent)% left | \(w.formattedResetText()) | \(pace)")
                            }
                            if let credits = snap.resetCreditsAvailable {
                                print("     - Limit reset credits: \(credits) available")
                            }
                        }
                    }
                }
                sem.signal()
            }
            sem.wait()
            return
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let preferences = Preferences.shared
    private lazy var usageService = UsageService(preferences: preferences)

    private var providerStatusItems: [SubscriptionProvider: NSStatusItem] = [:]
    private var mergedStatusItem: NSStatusItem?

    private let popover = NSPopover()
    private var hostingController: NSHostingController<PopoverView>?
    private var lastAnchorButton: NSStatusBarButton?
    private var eventMonitor: Any?
    private var cancellables: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        configurePopover()
        rebuildStatusItems()
        observeState()
        updateAllStatusButtons()
    }

    private func configurePopover() {
        let rootView = PopoverView(
            usageService: usageService,
            preferences: preferences,
            onLinkExistingAccount: { [weak self] provider in
                self?.presentLinkExistingPanel(for: provider)
            },
            onQuit: { NSApp.terminate(nil) }
        )
        let controller = NSHostingController(rootView: rootView)
        controller.sizingOptions = .preferredContentSize
        hostingController = controller

        popover.contentViewController = controller
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
    }

    private func observeState() {
        Publishers.CombineLatest(
            usageService.$snapshotsByAccountID,
            usageService.$accountsByProvider
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _ in
            self?.updateAllStatusButtons()
        }
        .store(in: &cancellables)

        Publishers.CombineLatest4(
            preferences.$claudeEnabled,
            preferences.$openaiEnabled,
            preferences.$antigravityEnabled,
            preferences.$menuBarLayout
        )
        .dropFirst()
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _, _ in
            guard let self else { return }
            self.ensureValidPopoverSelection()
            self.rebuildStatusItems()
            self.usageService.refresh(force: true)
        }
        .store(in: &cancellables)

        Publishers.CombineLatest3(
            preferences.$claudeInMenuBar,
            preferences.$openaiInMenuBar,
            preferences.$antigravityInMenuBar
        )
        .dropFirst()
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _ in
            self?.rebuildStatusItems()
        }
        .store(in: &cancellables)

        Publishers.CombineLatest4(
            preferences.$menuBarMetric,
            preferences.$showProviderGlyph,
            preferences.$selectedAccountIDs,
            preferences.$mergedMenuBarSource
        )
        .dropFirst()
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _, _ in
            self?.updateAllStatusButtons()
        }
        .store(in: &cancellables)
    }

    private func ensureValidPopoverSelection() {
        if let selected = preferences.selectedPopoverView.provider,
           !preferences.isEnabled(selected),
           let first = preferences.enabledProviders.first {
            preferences.selectedPopoverView = PopoverSelection(provider: first)
        }
        if let pinned = preferences.mergedMenuBarSource.provider,
           !preferences.isEnabled(pinned) {
            preferences.mergedMenuBarSource = .lowest
        }
        if !preferences.enabledProviders.contains(where: { preferences.isShownInMenuBar($0) }),
           let first = preferences.enabledProviders.first {
            switch first {
            case .claude: preferences.claudeInMenuBar = true
            case .openai: preferences.openaiInMenuBar = true
            case .antigravity: preferences.antigravityInMenuBar = true
            }
        }
    }

    private func rebuildStatusItems() {
        let wasShown = popover.isShown
        if wasShown {
            popover.performClose(nil)
        }

        for (_, item) in providerStatusItems {
            NSStatusBar.system.removeStatusItem(item)
        }
        providerStatusItems.removeAll()

        if let merged = mergedStatusItem {
            NSStatusBar.system.removeStatusItem(merged)
            mergedStatusItem = nil
        }

        switch preferences.menuBarLayout {
        case .separate:
            // Create in reverse order so left-to-right matches Claude, OpenAI, Antigravity
            for provider in preferences.menuBarProviders.reversed() {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                item.autosaveName = "AIUsage.\(provider.rawValue)"
                if let button = item.button {
                    button.target = self
                    button.action = #selector(handleStatusItemClick(_:))
                    button.sendAction(on: [.leftMouseUp, .rightMouseUp])
                    button.identifier = NSUserInterfaceItemIdentifier(provider.rawValue)
                }
                providerStatusItems[provider] = item
            }
        case .merged:
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.autosaveName = "AIUsage.merged"
            if let button = item.button {
                button.target = self
                button.action = #selector(handleStatusItemClick(_:))
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
                button.identifier = NSUserInterfaceItemIdentifier("merged")
            }
            mergedStatusItem = item
        }

        updateAllStatusButtons()

        if wasShown,
           let newAnchor = mergedStatusItem?.button
               ?? preferences.selectedPopoverView.provider.flatMap({ providerStatusItems[$0]?.button })
               ?? preferences.menuBarProviders.first.flatMap({ providerStatusItems[$0]?.button })
               ?? providerStatusItems.values.first?.button {
            DispatchQueue.main.async { [weak self] in
                self?.openPopover(from: newAnchor)
            }
        }
    }

    private func updateAllStatusButtons() {
        let metricMode = preferences.menuBarMetric
        let showGlyph = preferences.showProviderGlyph

        switch preferences.menuBarLayout {
        case .separate:
            for (provider, item) in providerStatusItems {
                guard let button = item.button else { continue }
                let account = usageService.activeAccount(for: provider)
                let snap = usageService.activeSnapshot(for: provider)
                let win = snap?.menuBarWindow(for: metricMode)
                let accountSuffix = (usageService.accounts(for: provider).count > 1)
                    ? account.map { " (\($0.chipLabel))" } ?? ""
                    : ""

                let percentText: String
                let health: QuotaHealthLevel
                let tooltip: String

                if let win {
                    percentText = "\(win.remainingPercent)%"
                    health = win.healthLevel
                    if let snap, snap.staleNotice != nil {
                        let age = snap.formattedStaleAge()
                        tooltip = "\(provider.displayName)\(accountSuffix): \(win.title) \(win.remainingPercent)% left (cached \(age))"
                    } else {
                        tooltip = "\(provider.displayName)\(accountSuffix): \(win.title) \(win.remainingPercent)% left"
                    }
                } else if let err = snap?.errorMessage {
                    percentText = "!"
                    health = .critical
                    tooltip = "\(provider.displayName)\(accountSuffix): \(err)"
                } else {
                    percentText = "…"
                    health = .unknown
                    tooltip = "\(provider.displayName)\(accountSuffix): Loading…"
                }

                StatusBarRenderer.configure(
                    button: button,
                    provider: provider,
                    percentText: percentText,
                    health: health,
                    showGlyph: showGlyph,
                    tooltip: tooltip
                )
            }

        case .merged:
            guard let button = mergedStatusItem?.button else { return }
            let enabled = preferences.enabledProviders
            let candidates: [(SubscriptionProvider, ProviderAccount?, QuotaWindow)] = enabled.compactMap { provider in
                guard let win = usageService.activeSnapshot(for: provider)?.menuBarWindow(for: metricMode) else {
                    return nil
                }
                return (provider, usageService.activeAccount(for: provider), win)
            }

            let summaryLines = candidates.map { provider, account, win in
                let sub = (usageService.accounts(for: provider).count > 1) ? account.map { " (\($0.chipLabel))" } ?? "" : ""
                return "\(provider.displayName)\(sub): \(win.remainingPercent)%"
            }.joined(separator: " · ")

            if let pinnedProvider = preferences.mergedMenuBarSource.provider,
               preferences.isEnabled(pinnedProvider) {
                let snap = usageService.activeSnapshot(for: pinnedProvider)
                if let win = snap?.menuBarWindow(for: metricMode) {
                    StatusBarRenderer.configure(
                        button: button,
                        provider: pinnedProvider,
                        percentText: "\(win.remainingPercent)%",
                        health: win.healthLevel,
                        showGlyph: showGlyph,
                        tooltip: summaryLines.isEmpty ? "\(pinnedProvider.displayName): \(win.remainingPercent)%" : summaryLines
                    )
                } else if let err = snap?.errorMessage {
                    StatusBarRenderer.configure(
                        button: button,
                        provider: pinnedProvider,
                        percentText: "!",
                        health: .critical,
                        showGlyph: showGlyph,
                        tooltip: "\(pinnedProvider.displayName): \(err)"
                    )
                } else {
                    StatusBarRenderer.configure(
                        button: button,
                        provider: pinnedProvider,
                        percentText: "…",
                        health: .unknown,
                        showGlyph: showGlyph,
                        tooltip: "\(pinnedProvider.displayName): Loading…"
                    )
                }
            } else if let lowest = candidates.min(by: { $0.2.clampedFraction < $1.2.clampedFraction }) {
                StatusBarRenderer.configure(
                    button: button,
                    provider: nil,
                    percentText: "\(lowest.2.remainingPercent)%",
                    health: lowest.2.healthLevel,
                    showGlyph: showGlyph,
                    tooltip: summaryLines
                )
            } else {
                StatusBarRenderer.configure(
                    button: button,
                    provider: nil,
                    percentText: "…",
                    health: .unknown,
                    showGlyph: showGlyph,
                    tooltip: "AI Usage: Loading…"
                )
            }
        }
    }

    private func presentLinkExistingPanel(for provider: SubscriptionProvider) {
        popover.performClose(nil)

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = (provider == .openai)
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        if provider == .openai {
            panel.allowedContentTypes = [.json, .folder]
            panel.message = "Select a Codex auth.json file or CODEX_HOME directory."
        } else if provider == .claude {
            panel.message = "Select a Claude Code config directory (CLAUDE_CONFIG_DIR)."
        } else {
            panel.message = "Select an Antigravity HOME or profile folder containing antigravity-oauth-token."
        }
        panel.prompt = "Link Account"

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else {
            if let anchor = lastAnchorButton { openPopover(from: anchor) }
            return
        }

        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        let source: AccountSource
        let defaultLabel: String

        switch provider {
        case .claude:
            source = .claudeConfigDir(path: url.path)
            defaultLabel = url.lastPathComponent.replacingOccurrences(of: ".claude-", with: "")
        case .openai:
            let authURL = isDir ? url.appendingPathComponent("auth.json") : url
            source = .codexAuthFile(path: authURL.path, accountIdHint: nil)
            defaultLabel = isDir ? url.lastPathComponent : url.deletingLastPathComponent().lastPathComponent
        case .antigravity:
            source = .antigravityHomeDir(path: url.path)
            defaultLabel = url.lastPathComponent
        }

        let alert = NSAlert()
        alert.messageText = "Name this \(provider.displayName) account"
        alert.informativeText = "Shown in the subaccount toggle inside \(provider.displayName)."
        alert.addButton(withTitle: "Add Account")
        alert.addButton(withTitle: "Cancel")

        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        input.stringValue = defaultLabel.isEmpty ? "Account" : defaultLabel
        alert.accessoryView = input

        if alert.runModal() == .alertFirstButtonReturn {
            let chosen = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let record = CustomAccountRecord(
                id: "custom:\(provider.rawValue):\(UUID().uuidString.lowercased())",
                provider: provider,
                label: chosen.isEmpty ? "Account" : chosen,
                source: source,
                isAppManagedProfile: false
            )
            preferences.addCustomAccount(record)
        }

        if let anchor = lastAnchorButton {
            openPopover(from: anchor)
        }
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        let clickedProvider = sender.identifier.flatMap { SubscriptionProvider(rawValue: $0.rawValue) }

        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            showContextMenu(from: sender, provider: clickedProvider)
            return
        }

        if popover.isShown {
            if let clickedProvider, preferences.selectedPopoverView.provider != clickedProvider {
                preferences.selectedPopoverView = PopoverSelection(provider: clickedProvider)
                popover.performClose(nil)
                openPopover(from: sender)
                return
            }
            popover.performClose(nil)
        } else {
            if let clickedProvider {
                preferences.selectedPopoverView = PopoverSelection(provider: clickedProvider)
            }
            openPopover(from: sender)
        }
    }

    private func openPopover(from button: NSStatusBarButton) {
        lastAnchorButton = button
        usageService.refresh(force: false)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        startOutsideClickMonitor()
    }

    private func showContextMenu(from button: NSStatusBarButton, provider: SubscriptionProvider?) {
        let menu = NSMenu()

        // Quick subaccount switch directly from the provider icon's right-click menu
        if let provider {
            let accounts = usageService.accounts(for: provider)
            if accounts.count > 1 {
                let activeID = usageService.activeAccount(for: provider)?.id
                let header = NSMenuItem(title: "\(provider.displayName) Account", action: nil, keyEquivalent: "")
                header.isEnabled = false
                menu.addItem(header)

                for account in accounts {
                    let pct = usageService.snapshot(forAccountID: account.id)?
                        .menuBarWindow(for: preferences.menuBarMetric)
                        .map { " — \($0.remainingPercent)%" } ?? ""
                    let item = NSMenuItem(
                        title: "\(account.chipLabel)\(pct)",
                        action: #selector(menuSelectAccount(_:)),
                        keyEquivalent: ""
                    )
                    item.target = self
                    item.state = (account.id == activeID) ? .on : .off
                    item.representedObject = [provider.rawValue, account.id]
                    menu.addItem(item)
                }
                menu.addItem(.separator())
            }
        }

        let refreshItem = NSMenuItem(title: "Refresh Now", action: #selector(menuRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let allItem = NSMenuItem(title: "Show All Subscriptions", action: #selector(menuShowAll), keyEquivalent: "")
        allItem.target = self
        menu.addItem(allItem)

        menu.addItem(.separator())

        let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(menuToggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = preferences.launchAtLogin ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit AI Usage", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        let statusItem = provider.flatMap { providerStatusItems[$0] } ?? mergedStatusItem
        statusItem?.menu = menu
        button.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func menuSelectAccount(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String],
              pair.count == 2,
              let provider = SubscriptionProvider(rawValue: pair[0]) else {
            return
        }
        preferences.selectAccount(pair[1], for: provider)
    }

    @objc private func menuRefresh() {
        usageService.refresh(force: true)
    }

    @objc private func menuShowAll() {
        preferences.selectedPopoverView = .all
        if let button = mergedStatusItem?.button ?? providerStatusItems.values.first?.button {
            openPopover(from: button)
        }
    }

    @objc private func menuToggleLaunchAtLogin() {
        preferences.launchAtLogin.toggle()
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }

    private func startOutsideClickMonitor() {
        stopOutsideClickMonitor()
        eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.popover.isShown else { return }
                self.popover.performClose(nil)
            }
        }
    }

    private func stopOutsideClickMonitor() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }

    func popoverDidClose(_ notification: Notification) {
        stopOutsideClickMonitor()
    }
}
