import AppKit
import SwiftUI

@MainActor
public enum DocScreenshotRenderer {
    public static func renderAll(to outputDirectory: URL) throws {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let fixedNow = ISO8601DateParser.parse("2026-12-12T14:30:00Z") ?? Date()
        let demo = makeDemoFixture(now: fixedNow)

        // 1. Claude (Light mode, with simulated menu bar)
        try renderPopoverShot(
            service: demo.service,
            preferences: demo.preferences,
            selection: .claude,
            activeOpenAIID: demo.openaiPersonalID,
            showingSettings: false,
            darkMode: false,
            highlightProvider: .claude,
            fixedNow: fixedNow,
            outputURL: outputDirectory.appendingPathComponent("popover-claude.png")
        )

        // 2. OpenAI multi-account toggle (Light mode, Work subaccount selected)
        try renderPopoverShot(
            service: demo.service,
            preferences: demo.preferences,
            selection: .openai,
            activeOpenAIID: demo.openaiWorkID,
            showingSettings: false,
            darkMode: false,
            highlightProvider: .openai,
            fixedNow: fixedNow,
            outputURL: outputDirectory.appendingPathComponent("popover-openai-multiaccount.png")
        )

        // 3. Antigravity / Gemini (Dark mode)
        try renderPopoverShot(
            service: demo.service,
            preferences: demo.preferences,
            selection: .antigravity,
            activeOpenAIID: demo.openaiPersonalID,
            showingSettings: false,
            darkMode: true,
            highlightProvider: .antigravity,
            fixedNow: fixedNow,
            outputURL: outputDirectory.appendingPathComponent("popover-antigravity-dark.png")
        )

        // 4. Settings & Accounts view (Light mode)
        try renderPopoverShot(
            service: demo.service,
            preferences: demo.preferences,
            selection: .openai,
            activeOpenAIID: demo.openaiWorkID,
            showingSettings: true,
            darkMode: false,
            highlightProvider: .openai,
            fixedNow: fixedNow,
            outputURL: outputDirectory.appendingPathComponent("popover-settings.png")
        )
    }

    private struct DemoFixture {
        let preferences: Preferences
        let service: UsageService
        let openaiPersonalID: String
        let openaiWorkID: String
    }

    private static func makeDemoFixture(now: Date) -> DemoFixture {
        let suiteName = "com.aiusage.docs-screenshot-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let prefs = Preferences(defaults: defaults, manageLaunchAgent: false)
        prefs.claudeEnabled = true
        prefs.openaiEnabled = true
        prefs.antigravityEnabled = true
        prefs.menuBarLayout = .separate
        prefs.menuBarMetric = .lowest
        prefs.showProviderGlyph = true
        prefs.launchAtLogin = true

        let claudeID = "demo:claude:default"
        let openaiPersonalID = "demo:openai:personal"
        let openaiWorkID = "demo:openai:work"
        let antigravityID = "demo:antigravity:default"

        let claudeAccount = ProviderAccount(
            id: claudeID,
            provider: .claude,
            label: "alex@example.com",
            email: "alex@example.com",
            workspaceLabel: nil,
            primarySource: .claudeDefault,
            fallbackSources: [],
            isCustom: false
        )
        let openaiPersonal = ProviderAccount(
            id: openaiPersonalID,
            provider: .openai,
            label: "alex@example.com",
            email: "alex@example.com",
            workspaceLabel: "Personal",
            primarySource: .codexAuthFile(path: "~/.codex/auth.json", accountIdHint: nil),
            fallbackSources: [],
            isCustom: false
        )
        let openaiWork = ProviderAccount(
            id: openaiWorkID,
            provider: .openai,
            label: "alex@acme.dev",
            email: "alex@acme.dev",
            workspaceLabel: "Work",
            primarySource: .codexAuthFile(path: "~/Library/Application Support/CodexBar/managed-codex-homes/work/auth.json", accountIdHint: nil),
            fallbackSources: [],
            isCustom: false
        )
        let antigravityAccount = ProviderAccount(
            id: antigravityID,
            provider: .antigravity,
            label: "Default",
            email: "alex@example.com",
            workspaceLabel: nil,
            primarySource: .antigravityDefault,
            fallbackSources: [],
            isCustom: false
        )

        let accounts: [SubscriptionProvider: [ProviderAccount]] = [
            .claude: [claudeAccount],
            .openai: [openaiPersonal, openaiWork],
            .antigravity: [antigravityAccount]
        ]

        let snapshots: [String: AccountSnapshot] = [
            claudeID: AccountSnapshot(
                accountID: claudeID,
                provider: .claude,
                accountLabel: "alex@example.com",
                planLabel: "Claude Max",
                windows: [
                    QuotaWindow(
                        id: "demo-claude-5h",
                        title: "Session Usage",
                        subtitle: "5-hour rolling window",
                        badge: nil,
                        windowKind: .fiveHour,
                        windowDurationSeconds: 5 * 3600,
                        remainingFraction: 0.90,
                        resetDate: now.addingTimeInterval(3.2 * 3600),
                        isSecondaryPool: false
                    ),
                    QuotaWindow(
                        id: "demo-claude-weekly",
                        title: "All models",
                        subtitle: nil,
                        badge: "Weekly",
                        windowKind: .weekly,
                        windowDurationSeconds: 7 * 86400,
                        remainingFraction: 0.86,
                        resetDate: now.addingTimeInterval(3.6 * 86400),
                        isSecondaryPool: false
                    ),
                    QuotaWindow(
                        id: "demo-claude-fable",
                        title: "Fable",
                        subtitle: nil,
                        badge: "Weekly",
                        windowKind: .weekly,
                        windowDurationSeconds: 7 * 86400,
                        remainingFraction: 0.99,
                        resetDate: now.addingTimeInterval(3.6 * 86400),
                        isSecondaryPool: true
                    )
                ],
                resetCreditsAvailable: nil,
                fetchedAt: now,
                errorMessage: nil
            ),
            openaiPersonalID: AccountSnapshot(
                accountID: openaiPersonalID,
                provider: .openai,
                accountLabel: "alex@example.com",
                planLabel: "Pro Lite",
                windows: [
                    QuotaWindow(
                        id: "demo-openai-personal-weekly",
                        title: "All models",
                        subtitle: nil,
                        badge: "Weekly",
                        windowKind: .weekly,
                        windowDurationSeconds: 7 * 86400,
                        remainingFraction: 0.99,
                        resetDate: now.addingTimeInterval(5.5 * 86400),
                        isSecondaryPool: false
                    )
                ],
                resetCreditsAvailable: 2,
                fetchedAt: now,
                errorMessage: nil
            ),
            openaiWorkID: AccountSnapshot(
                accountID: openaiWorkID,
                provider: .openai,
                accountLabel: "alex@acme.dev",
                planLabel: "Business Pro Lite",
                windows: [
                    QuotaWindow(
                        id: "demo-openai-work-5h",
                        title: "Session Usage",
                        subtitle: "5-hour rolling window",
                        badge: nil,
                        windowKind: .fiveHour,
                        windowDurationSeconds: 5 * 3600,
                        remainingFraction: 0.84,
                        resetDate: now.addingTimeInterval(2.1 * 3600),
                        isSecondaryPool: false
                    ),
                    QuotaWindow(
                        id: "demo-openai-work-weekly",
                        title: "All models",
                        subtitle: nil,
                        badge: "Weekly",
                        windowKind: .weekly,
                        windowDurationSeconds: 7 * 86400,
                        remainingFraction: 0.92,
                        resetDate: now.addingTimeInterval(4.8 * 86400),
                        isSecondaryPool: false
                    )
                ],
                resetCreditsAvailable: 2,
                fetchedAt: now,
                errorMessage: nil
            ),
            antigravityID: AccountSnapshot(
                accountID: antigravityID,
                provider: .antigravity,
                accountLabel: "alex@example.com",
                planLabel: "Google Antigravity",
                windows: [
                    QuotaWindow(
                        id: "demo-agy-5h",
                        title: "Session Usage",
                        subtitle: "5-hour rolling window",
                        badge: nil,
                        windowKind: .fiveHour,
                        windowDurationSeconds: 5 * 3600,
                        remainingFraction: 0.91,
                        resetDate: now.addingTimeInterval(1.8 * 3600),
                        isSecondaryPool: false
                    ),
                    QuotaWindow(
                        id: "demo-agy-weekly",
                        title: "Gemini Models",
                        subtitle: nil,
                        badge: "Weekly",
                        windowKind: .weekly,
                        windowDurationSeconds: 7 * 86400,
                        remainingFraction: 0.96,
                        resetDate: now.addingTimeInterval(6.1 * 86400),
                        isSecondaryPool: false
                    ),
                    QuotaWindow(
                        id: "demo-agy-3p-5h",
                        title: "Claude & GPT",
                        subtitle: nil,
                        badge: "5-hour",
                        windowKind: .fiveHour,
                        windowDurationSeconds: 5 * 3600,
                        remainingFraction: 1.0,
                        resetDate: nil,
                        isSecondaryPool: true
                    ),
                    QuotaWindow(
                        id: "demo-agy-3p-weekly",
                        title: "Claude & GPT",
                        subtitle: nil,
                        badge: "Weekly",
                        windowKind: .weekly,
                        windowDurationSeconds: 7 * 86400,
                        remainingFraction: 1.0,
                        resetDate: nil,
                        isSecondaryPool: true
                    )
                ],
                resetCreditsAvailable: nil,
                fetchedAt: now,
                errorMessage: nil
            )
        ]

        prefs.selectAccount(claudeID, for: .claude)
        prefs.selectAccount(openaiPersonalID, for: .openai)
        prefs.selectAccount(antigravityID, for: .antigravity)

        let service = UsageService(
            preferences: prefs,
            previewAccounts: accounts,
            previewSnapshots: snapshots,
            lastUpdated: now
        )

        return DemoFixture(
            preferences: prefs,
            service: service,
            openaiPersonalID: openaiPersonalID,
            openaiWorkID: openaiWorkID
        )
    }

    private static func renderPopoverShot(
        service: UsageService,
        preferences: Preferences,
        selection: PopoverSelection,
        activeOpenAIID: String,
        showingSettings: Bool,
        darkMode: Bool,
        highlightProvider: SubscriptionProvider,
        fixedNow: Date,
        outputURL: URL
    ) throws {
        preferences.selectedPopoverView = selection
        preferences.selectAccount(activeOpenAIID, for: .openai)

        let stage = ScreenshotStageView(
            service: service,
            preferences: preferences,
            showingSettings: showingSettings,
            darkMode: darkMode,
            highlightProvider: highlightProvider,
            fixedNow: fixedNow
        )

        let appearance = NSAppearance(named: darkMode ? .darkAqua : .aqua)
        let hostingView = NSHostingView(rootView: stage)
        hostingView.appearance = appearance

        let fittingSize = hostingView.fittingSize
        let size = NSSize(width: ceil(fittingSize.width), height: ceil(fittingSize.height))
        hostingView.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = appearance
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = hostingView
        window.orderBack(nil)

        // Allow SwiftUI + AppKit controls (Menu, ScrollView, Switch, Picker) to complete layout.
        hostingView.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        hostingView.layoutSubtreeIfNeeded()

        let scale = 2
        let pixelWidth = Int(size.width) * scale
        let pixelHeight = Int(size.height) * scale
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            window.orderOut(nil)
            throw NSError(domain: "DocScreenshotRenderer", code: -1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap for \(outputURL.lastPathComponent)"])
        }
        bitmap.size = size
        hostingView.cacheDisplay(in: hostingView.bounds, to: bitmap)
        window.orderOut(nil)

        guard let pngData = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "DocScreenshotRenderer", code: -2, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG for \(outputURL.lastPathComponent)"])
        }
        try pngData.write(to: outputURL, options: .atomic)
    }
}

private struct ScreenshotStageView: View {
    @ObservedObject var service: UsageService
    @ObservedObject var preferences: Preferences
    let showingSettings: Bool
    let darkMode: Bool
    let highlightProvider: SubscriptionProvider
    let fixedNow: Date

    private var popoverBackground: Color {
        darkMode
            ? Color(red: 0.145, green: 0.15, blue: 0.165)
            : Color(red: 0.955, green: 0.958, blue: 0.968)
    }

    private var backdropGradient: LinearGradient {
        if darkMode {
            return LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.10, blue: 0.16),
                    Color(red: 0.13, green: 0.12, blue: 0.21)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else {
            return LinearGradient(
                colors: [
                    Color(red: 0.87, green: 0.91, blue: 0.96),
                    Color(red: 0.93, green: 0.91, blue: 0.96)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Simulated macOS menu bar strip
            HStack(spacing: 6) {
                Spacer()
                ForEach(SubscriptionProvider.allCases) { provider in
                    let win = service.activeSnapshot(for: provider)?.menuBarWindow(for: preferences.menuBarMetric)
                    let pct = win.map { "\($0.remainingPercent)%" } ?? "—"
                    let dotColor = win?.healthLevel.paceMarkerColor ?? .secondary
                    let isHighlighted = provider == highlightProvider

                    HStack(spacing: 4) {
                        Image(systemName: provider.symbolName)
                            .font(.system(size: 11.5, weight: .medium))
                        Text(pct)
                            .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                        Circle()
                            .fill(dotColor)
                            .frame(width: 5.5, height: 5.5)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(isHighlighted ? Color.white.opacity(0.22) : Color.clear)
                    )
                }
                Spacer().frame(width: 14)
            }
            .frame(height: 30)
            .background(Color.black.opacity(0.84))

            // Popover framed over a soft desktop backdrop
            ZStack(alignment: .top) {
                backdropGradient

                VStack(spacing: 0) {
                    PopoverArrowShape()
                        .fill(popoverBackground)
                        .frame(width: 22, height: 10)
                        .shadow(color: .black.opacity(darkMode ? 0.35 : 0.08), radius: 2, y: -1)

                    PopoverView(
                        usageService: service,
                        preferences: preferences,
                        initialShowingSettings: showingSettings,
                        fixedNow: fixedNow,
                        onLinkExistingAccount: { _ in },
                        onQuit: {}
                    )
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(popoverBackground)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                darkMode ? Color.white.opacity(0.14) : Color.black.opacity(0.10),
                                lineWidth: 0.75
                            )
                    )
                    .shadow(color: .black.opacity(darkMode ? 0.55 : 0.22), radius: 22, y: 10)
                }
                .padding(.top, 2)
                .padding(.bottom, 24)
                .padding(.horizontal, 24)
            }
        }
        .frame(width: 392)
        .fixedSize(horizontal: false, vertical: true)
        .environment(\.colorScheme, darkMode ? .dark : .light)
    }
}

private struct PopoverArrowShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.midX, y: rect.minY),
            control: CGPoint(x: rect.midX - 4, y: rect.maxY)
        )
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.maxY),
            control: CGPoint(x: rect.midX + 4, y: rect.maxY)
        )
        path.closeSubpath()
        return path
    }
}
