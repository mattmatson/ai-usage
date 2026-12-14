import SwiftUI
import AppKit
import UniformTypeIdentifiers

public struct PopoverView: View {
    @ObservedObject var usageService: UsageService
    @ObservedObject var preferences: Preferences
    let onLinkExistingAccount: (SubscriptionProvider) -> Void
    let onQuit: () -> Void
    let fixedNow: Date?

    @State private var showingSettings: Bool

    public init(
        usageService: UsageService,
        preferences: Preferences,
        initialShowingSettings: Bool = false,
        fixedNow: Date? = nil,
        onLinkExistingAccount: @escaping (SubscriptionProvider) -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.usageService = usageService
        self.preferences = preferences
        self._showingSettings = State(initialValue: initialShowingSettings)
        self.fixedNow = fixedNow
        self.onLinkExistingAccount = onLinkExistingAccount
        self.onQuit = onQuit
    }

    public var body: some View {
        VStack(spacing: 0) {
            if showingSettings {
                SettingsPaneView(
                    usageService: usageService,
                    preferences: preferences,
                    onLinkExistingAccount: onLinkExistingAccount,
                    onBack: { showingSettings = false },
                    onQuit: onQuit
                )
            } else {
                MainUsagePaneView(
                    usageService: usageService,
                    preferences: preferences,
                    fixedNow: fixedNow,
                    onOpenSettings: { showingSettings = true }
                )
            }
        }
        .frame(width: 344)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Main Usage View

private struct MainUsagePaneView: View {
    @ObservedObject var usageService: UsageService
    @ObservedObject var preferences: Preferences
    let fixedNow: Date?
    let onOpenSettings: () -> Void

    @State private var now: Date = Date()
    private let clockTimer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    private var effectiveNow: Date {
        fixedNow ?? now
    }

    private var activeProvider: SubscriptionProvider? {
        preferences.selectedPopoverView.provider
    }

    private var activeAccount: ProviderAccount? {
        activeProvider.flatMap { usageService.activeAccount(for: $0) }
    }

    private var activeSnapshot: AccountSnapshot? {
        activeProvider.flatMap { usageService.activeSnapshot(for: $0) }
    }

    private var headerTitle: String {
        preferences.selectedPopoverView.label
    }

    private var statusSummary: (color: Color, text: String, tooltip: String) {
        if preferences.selectedPopoverView == .all {
            let enabled = preferences.enabledProviders
            let snaps = enabled.compactMap { usageService.activeSnapshot(for: $0) }
            if snaps.isEmpty {
                let txt = usageService.isRefreshing ? "Fetching limits…" : "Loading…"
                return (.secondary, txt, txt)
            }
            let failed = snaps.filter { !$0.isOperational }
            if failed.isEmpty {
                return (QuotaHealthLevel.healthy.swiftUIColor, "All Systems Operational", "All active subscriptions operational")
            } else if failed.count == snaps.count {
                return (QuotaHealthLevel.critical.swiftUIColor, "Unable to load limits", "Unable to load subscription limits")
            } else {
                let names = failed.map { $0.provider.displayName }.joined(separator: ", ")
                return (QuotaHealthLevel.warning.swiftUIColor, "Issue with \(names)", "Issue loading \(names)")
            }
        }

        guard let snap = activeSnapshot else {
            let txt = usageService.isRefreshing ? "Fetching limits…" : "Loading…"
            return (.secondary, txt, txt)
        }
        if let err = snap.errorMessage, snap.windows.isEmpty {
            return (QuotaHealthLevel.critical.swiftUIColor, err, err)
        }

        let emailOrLabel = snap.accountLabel ?? activeAccount?.email
        let plan = snap.planLabel
        let parts = [emailOrLabel, plan]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.caseInsensitiveCompare("Default") != .orderedSame }

        if !parts.isEmpty {
            let joined = parts.joined(separator: " · ")
            return (QuotaHealthLevel.healthy.swiftUIColor, joined, joined)
        }
        return (QuotaHealthLevel.healthy.swiftUIColor, "All Systems Operational", "All Systems Operational")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Top header (matching `m2 ⌄` + status dot + refresh & gear buttons)
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Menu {
                        ForEach(preferences.enabledProviders) { provider in
                            let subaccounts = usageService.accounts(for: provider)
                            if subaccounts.count > 1 {
                                Menu {
                                    ForEach(subaccounts) { account in
                                        let isSelected = usageService.activeAccount(for: provider)?.id == account.id
                                        let pct = usageService.snapshot(forAccountID: account.id)?
                                            .menuBarWindow(for: preferences.menuBarMetric)
                                            .map { " (\($0.remainingPercent)%)" } ?? ""
                                        Button {
                                            preferences.selectedPopoverView = PopoverSelection(provider: provider)
                                            preferences.selectAccount(account.id, for: provider)
                                        } label: {
                                            if isSelected {
                                                Label("\(account.chipLabel)\(pct)", systemImage: "checkmark")
                                            } else {
                                                Text("\(account.chipLabel)\(pct)")
                                            }
                                        }
                                    }
                                } label: {
                                    Label(provider.displayName, systemImage: provider.symbolName)
                                }
                            } else {
                                Button {
                                    preferences.selectedPopoverView = PopoverSelection(provider: provider)
                                } label: {
                                    Label(provider.displayName, systemImage: provider.symbolName)
                                }
                            }
                        }
                        Divider()
                        Button {
                            preferences.selectedPopoverView = .all
                        } label: {
                            Label("All Subscriptions", systemImage: "square.grid.2x2")
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(headerTitle)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.primary)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()

                    HStack(spacing: 5) {
                        Circle()
                            .fill(statusSummary.color)
                            .frame(width: 7, height: 7)
                        Text(statusSummary.text)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(statusSummary.tooltip)
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    Button {
                        usageService.refresh(force: true)
                    } label: {
                        SpinningRefreshIcon(isSpinning: usageService.isRefreshing)
                    }
                    .buttonStyle(.plain)
                    .help("Refresh all accounts")

                    Button(action: onOpenSettings) {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Settings & Accounts")
                }
            }

            // Three main provider categories
            if preferences.enabledProviders.count > 1 {
                ProviderPillBar(
                    providers: preferences.enabledProviders,
                    selection: $preferences.selectedPopoverView,
                    usageService: usageService,
                    metricMode: preferences.menuBarMetric
                )
            }

            Divider()
                .opacity(0.45)

            // Cards body
            if preferences.selectedPopoverView == .all {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 12) {
                        ForEach(preferences.enabledProviders) { provider in
                            ProviderSectionView(
                                provider: provider,
                                accounts: usageService.accounts(for: provider),
                                activeAccount: usageService.activeAccount(for: provider),
                                usageService: usageService,
                                metricMode: preferences.menuBarMetric,
                                showProviderHeader: true,
                                now: effectiveNow,
                                onSelectAccount: { id in
                                    preferences.selectAccount(id, for: provider)
                                }
                            )
                        }
                    }
                }
                .frame(maxHeight: 470)
            } else if let provider = activeProvider {
                ProviderSectionView(
                    provider: provider,
                    accounts: usageService.accounts(for: provider),
                    activeAccount: usageService.activeAccount(for: provider),
                    usageService: usageService,
                    metricMode: preferences.menuBarMetric,
                    showProviderHeader: false,
                    now: effectiveNow,
                    onSelectAccount: { id in
                        preferences.selectAccount(id, for: provider)
                    }
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .onReceive(clockTimer) { tick in
            now = tick
        }
    }
}

// MARK: - Provider Category Pill Switcher (Claude / OpenAI / Gemini)

private struct ProviderPillBar: View {
    let providers: [SubscriptionProvider]
    @Binding var selection: PopoverSelection
    @ObservedObject var usageService: UsageService
    let metricMode: MenuBarMetricMode

    var body: some View {
        HStack(spacing: 6) {
            ForEach(providers) { provider in
                let isSelected = selection.provider == provider
                let snap = usageService.activeSnapshot(for: provider)
                let win = snap?.menuBarWindow(for: metricMode)
                let dotColor: Color = {
                    if let win { return win.healthLevel.paceMarkerColor }
                    if snap?.errorMessage != nil { return QuotaHealthLevel.critical.paceMarkerColor }
                    return .secondary.opacity(0.5)
                }()

                Button {
                    selection = PopoverSelection(provider: provider)
                } label: {
                    HStack(spacing: 3.5) {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 5.5, height: 5.5)
                        Text(provider.shortTabLabel)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        if let win {
                            Text("\(win.remainingPercent)%")
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .padding(.horizontal, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSelected ? Color.primary.opacity(0.11) : Color.primary.opacity(0.035))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                isSelected ? Color.primary.opacity(0.16) : Color.primary.opacity(0.05),
                                lineWidth: 0.75
                            )
                    )
                    .foregroundStyle(isSelected ? .primary : .secondary)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Subaccount Toggle Strip (shown inside a provider when 2+ subaccounts exist)

private struct SubaccountSwitcherBar: View {
    let accounts: [ProviderAccount]
    let activeAccountID: String?
    @ObservedObject var usageService: UsageService
    let metricMode: MenuBarMetricMode
    let onSelect: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if accounts.count <= 3 {
                HStack(spacing: 4) {
                    ForEach(accounts) { account in
                        subaccountButton(account, equalWidth: true)
                    }
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(accounts) { account in
                            subaccountButton(account, equalWidth: false)
                        }
                    }
                }
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055))
        )
    }

    private func subaccountButton(_ account: ProviderAccount, equalWidth: Bool) -> some View {
        let isSelected = account.id == activeAccountID
        let snap = usageService.snapshot(forAccountID: account.id)
        let win = snap?.menuBarWindow(for: metricMode)
        let tooltip = [account.chipLabel, account.detailLabel, snap?.planLabel]
            .compactMap { $0 }
            .joined(separator: " · ")

        return Button {
            onSelect(account.id)
        } label: {
            HStack(spacing: 4) {
                Text(account.chipLabel)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let win {
                    Text("\(win.remainingPercent)%")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(isSelected ? Color.white.opacity(0.9) : .secondary)
                } else if snap?.errorMessage != nil {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(isSelected ? .white : QuotaHealthLevel.warning.swiftUIColor)
                }
            }
            .frame(maxWidth: equalWidth ? .infinity : nil)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .fill(isSelected ? Color.accentColor : Color.clear)
            )
            .foregroundStyle(isSelected ? Color.white : Color.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }
}

// MARK: - Provider Section & Cards

private struct ProviderSectionView: View {
    let provider: SubscriptionProvider
    let accounts: [ProviderAccount]
    let activeAccount: ProviderAccount?
    @ObservedObject var usageService: UsageService
    let metricMode: MenuBarMetricMode
    let showProviderHeader: Bool
    let now: Date
    let onSelectAccount: (String) -> Void

    private var snapshot: AccountSnapshot? {
        activeAccount.flatMap { usageService.snapshot(forAccountID: $0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if showProviderHeader {
                HStack(spacing: 5) {
                    Image(systemName: provider.symbolName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(provider.displayName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)

                    if let plan = snapshot?.planLabel, !plan.isEmpty, plan != provider.displayName {
                        Text("· \(plan)")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }

                    Spacer()

                    if accounts.count > 1, let active = activeAccount {
                        Menu {
                            ForEach(accounts) { account in
                                let pct = usageService.snapshot(forAccountID: account.id)?
                                    .menuBarWindow(for: metricMode)
                                    .map { " (\($0.remainingPercent)%)" } ?? ""
                                Button {
                                    onSelectAccount(account.id)
                                } label: {
                                    if account.id == active.id {
                                        Label("\(account.chipLabel)\(pct)", systemImage: "checkmark")
                                    } else {
                                        Text("\(account.chipLabel)\(pct)")
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(active.chipLabel)
                                    .font(.system(size: 10.5, weight: .medium))
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 8.5, weight: .semibold))
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill(Color.primary.opacity(0.07))
                            )
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .fixedSize()
                    }
                }
                .padding(.horizontal, 2)
            } else if accounts.count > 1 {
                SubaccountSwitcherBar(
                    accounts: accounts,
                    activeAccountID: activeAccount?.id,
                    usageService: usageService,
                    metricMode: metricMode,
                    onSelect: onSelectAccount
                )
            }

            if let snapshot {
                if let error = snapshot.errorMessage, snapshot.windows.isEmpty {
                    let retryNote = snapshot.formattedRetryAfter(at: now).map { " Will retry automatically at \($0)." } ?? ""
                    ErrorCardView(message: "\(error)\(retryNote)")
                } else {
                    ForEach(snapshot.primaryWindows) { window in
                        QuotaCardView(window: window, now: now, compact: false)
                    }

                    if !snapshot.secondaryWindows.isEmpty {
                        ForEach(snapshot.secondaryWindows) { window in
                            QuotaCardView(window: window, now: now, compact: true)
                        }
                    }

                    if let credits = snapshot.resetCreditsAvailable, credits > 0 {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.counterclockwise.circle")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            Text("Limit reset credits")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(credits) available")
                                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.primary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.primary.opacity(0.035))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75)
                        )
                    }

                    if let staleNotice = snapshot.staleNotice {
                        let age = snapshot.formattedStaleAge(at: now)
                        let retryText = snapshot.formattedRetryAfter(at: now).map { " · retrying at \($0)" } ?? ""
                        let shortReason = staleNotice.localizedCaseInsensitiveContains("rate limited") ? "Rate limited" : staleNotice
                        HStack(spacing: 5) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            Text("\(shortReason) · cached \(age)\(retryText)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary.opacity(0.035))
                        )
                    }
                }
            } else {
                LoadingCardView(providerName: activeAccount?.chipLabel ?? provider.displayName)
            }
        }
    }
}

private struct QuotaCardView: View {
    let window: QuotaWindow
    let now: Date
    let compact: Bool

    @Environment(\.colorScheme) private var colorScheme

    private var cardBackground: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.055)
            : Color.white.opacity(0.72)
    }

    private var cardBorder: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.10)
            : Color.black.opacity(0.08)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 7 : 9) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(window.title)
                            .font(.system(size: compact ? 13 : 14, weight: .semibold))
                            .foregroundStyle(.primary)

                        if let badge = window.badge {
                            Text(badge)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule()
                                        .fill(Color.primary.opacity(0.08))
                                )
                        }
                    }

                    if let subtitle = window.subtitle {
                        Text(subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 8)

                Text("\(window.remainingPercent)%")
                    .font(.system(size: compact ? 14 : 15.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(window.healthLevel.swiftUIColor)
            }

            QuotaProgressBar(
                remainingFraction: window.clampedFraction,
                expectedFraction: window.expectedRemainingFraction(at: now),
                health: window.healthLevel
            )

            HStack(alignment: .firstTextBaseline) {
                Text(window.formattedResetText(at: now))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                Spacer()

                if let countdown = window.formattedCountdown(at: now) {
                    Text(countdown)
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, compact ? 9 : 11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(cardBorder, lineWidth: 0.75)
        )
    }
}

private struct QuotaProgressBar: View {
    let remainingFraction: Double
    let expectedFraction: Double?
    let health: QuotaHealthLevel

    var body: some View {
        GeometryReader { geo in
            let totalWidth = max(1, geo.size.width)
            let fillWidth = max(0, min(totalWidth, totalWidth * remainingFraction))

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.11))
                    .frame(height: 6)

                if fillWidth > 0 {
                    Capsule()
                        .fill(health.swiftUIColor)
                        .frame(width: max(6, fillWidth), height: 6)
                }

                if let expected = expectedFraction {
                    let tickX = max(1.5, min(totalWidth - 1.5, totalWidth * expected))
                    Capsule()
                        .fill(health.paceMarkerColor)
                        .frame(width: 3, height: 12)
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5)
                        )
                        .offset(x: tickX - 1.5)
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: 13)
    }
}

private struct ErrorCardView: View {
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13))
                .foregroundStyle(QuotaHealthLevel.warning.swiftUIColor)
                .padding(.top, 1)
            Text(message)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.orange.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.22), lineWidth: 0.75)
        )
    }
}

private struct LoadingCardView: View {
    let providerName: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Loading \(providerName) limits…")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }
}

// MARK: - Inline Settings & Accounts View

private struct SettingsPaneView: View {
    @ObservedObject var usageService: UsageService
    @ObservedObject var preferences: Preferences
    let onLinkExistingAccount: (SubscriptionProvider) -> Void
    let onBack: () -> Void
    let onQuit: () -> Void

    @State private var addingProvider: SubscriptionProvider?
    @State private var newAccountLabel: String = ""
    @State private var statusBanner: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(action: onBack) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Back")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)

                Spacer()

                Text("Settings")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }

            Divider().opacity(0.45)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    // Accounts section
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Accounts")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)

                        ForEach(SubscriptionProvider.allCases) { provider in
                            providerAccountsBlock(provider)
                        }

                        if let statusBanner {
                            Text(statusBanner)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Divider().opacity(0.35)

                    // Subscriptions visibility
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Subscriptions")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)

                        settingsToggleRow(
                            "Anthropic (Claude)",
                            isOn: $preferences.claudeEnabled,
                            disabled: preferences.claudeEnabled && !preferences.openaiEnabled && !preferences.antigravityEnabled
                        )

                        settingsToggleRow(
                            "OpenAI (Codex)",
                            isOn: $preferences.openaiEnabled,
                            disabled: preferences.openaiEnabled && !preferences.claudeEnabled && !preferences.antigravityEnabled
                        )

                        settingsToggleRow(
                            "Antigravity (Gemini)",
                            isOn: $preferences.antigravityEnabled,
                            disabled: preferences.antigravityEnabled && !preferences.claudeEnabled && !preferences.openaiEnabled
                        )
                    }

                    Divider().opacity(0.35)

                    // Menu bar customization
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Menu Bar")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)

                        Picker("Layout", selection: $preferences.menuBarLayout) {
                            ForEach(MenuBarLayoutMode.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .pickerStyle(.menu)
                        .font(.system(size: 12))

                        if preferences.menuBarLayout == .separate {
                            let visibleCount = preferences.menuBarProviders.count
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Show in menu bar")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)

                                if preferences.claudeEnabled {
                                    settingsToggleRow(
                                        "Claude",
                                        isOn: $preferences.claudeInMenuBar,
                                        disabled: preferences.claudeInMenuBar && visibleCount <= 1
                                    )
                                }
                                if preferences.openaiEnabled {
                                    settingsToggleRow(
                                        "OpenAI",
                                        isOn: $preferences.openaiInMenuBar,
                                        disabled: preferences.openaiInMenuBar && visibleCount <= 1
                                    )
                                }
                                if preferences.antigravityEnabled {
                                    settingsToggleRow(
                                        "Antigravity (Gemini)",
                                        isOn: $preferences.antigravityInMenuBar,
                                        disabled: preferences.antigravityInMenuBar && visibleCount <= 1
                                    )
                                }
                            }
                            .padding(.vertical, 2)
                        } else {
                            Picker("Display", selection: $preferences.mergedMenuBarSource) {
                                Text(MergedMenuBarSource.lowest.label).tag(MergedMenuBarSource.lowest)
                                if preferences.claudeEnabled {
                                    Text(MergedMenuBarSource.claude.label).tag(MergedMenuBarSource.claude)
                                }
                                if preferences.openaiEnabled {
                                    Text(MergedMenuBarSource.openai.label).tag(MergedMenuBarSource.openai)
                                }
                                if preferences.antigravityEnabled {
                                    Text(MergedMenuBarSource.antigravity.label).tag(MergedMenuBarSource.antigravity)
                                }
                            }
                            .pickerStyle(.menu)
                            .font(.system(size: 12))
                        }

                        Picker("Metric", selection: $preferences.menuBarMetric) {
                            ForEach(MenuBarMetricMode.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .pickerStyle(.menu)
                        .font(.system(size: 12))

                        settingsToggleRow("Show provider icon", isOn: $preferences.showProviderGlyph, disabled: false)
                    }

                    Divider().opacity(0.35)

                    // General
                    VStack(alignment: .leading, spacing: 8) {
                        Text("General")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)

                        Picker("Refresh every", selection: $preferences.refreshIntervalSeconds) {
                            Text("1 minute").tag(60)
                            Text("2 minutes").tag(120)
                            Text("5 minutes").tag(300)
                            Text("10 minutes").tag(600)
                        }
                        .pickerStyle(.menu)
                        .font(.system(size: 12))

                        settingsToggleRow("Launch at login", isOn: $preferences.launchAtLogin, disabled: false)

                        VStack(alignment: .leading, spacing: 3) {
                            Text("Antigravity CLI path (optional)")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            TextField("~/.local/bin/agy", text: $preferences.customAgyPath)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5))
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: 440)

            Divider().opacity(0.35)

            HStack {
                Spacer()
                Button(role: .destructive, action: onQuit) {
                    Text("Quit AI Usage")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
    }

    private func settingsToggleRow(_ title: String, isOn: Binding<Bool>, disabled: Bool) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(disabled)
        }
    }

    private func providerAccountsBlock(_ provider: SubscriptionProvider) -> some View {
        let accounts = usageService.accounts(for: provider)
        let activeID = usageService.activeAccount(for: provider)?.id

        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(provider.displayName, systemImage: provider.symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)

                Spacer()

                Menu {
                    Button {
                        addingProvider = provider
                        newAccountLabel = ""
                        statusBanner = nil
                    } label: {
                        Label("Sign in new account (Terminal)…", systemImage: "terminal")
                    }

                    Button {
                        onLinkExistingAccount(provider)
                    } label: {
                        Label(
                            provider == .openai ? "Link auth.json or folder…" : "Link profile folder…",
                            systemImage: "folder"
                        )
                    }
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .semibold))
                        Text("Add")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(Color.accentColor)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
            }

            if addingProvider == provider {
                HStack(spacing: 6) {
                    TextField("Label (e.g. Work)", text: $newAccountLabel)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5))
                        .onSubmit {
                            startManagedSignIn(for: provider)
                        }
                    Button("Sign in") {
                        startManagedSignIn(for: provider)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    Button {
                        addingProvider = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }

            ForEach(accounts) { account in
                let isSelected = account.id == activeID
                let pct = usageService.snapshot(forAccountID: account.id)?
                    .menuBarWindow(for: preferences.menuBarMetric)
                    .map { "\($0.remainingPercent)%" }

                HStack(spacing: 7) {
                    Button {
                        preferences.selectAccount(account.id, for: provider)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 12.5))
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.6))

                            VStack(alignment: .leading, spacing: 1) {
                                Text(account.chipLabel)
                                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(account.detailLabel ?? account.primarySource.shortOriginDescription)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }

                            Spacer(minLength: 4)

                            if let pct {
                                Text(pct)
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if account.isCustom {
                        Button {
                            preferences.removeCustomAccount(id: account.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Remove custom account")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(isSelected ? 0.065 : 0.03))
                )
            }
        }
    }

    private func startManagedSignIn(for provider: SubscriptionProvider) {
        let trimmed = newAccountLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = trimmed.isEmpty ? "Account \(usageService.accounts(for: provider).count + 1)" : trimmed

        do {
            let dir = try Preferences.createManagedProfileDirectory(for: provider)
            let source: AccountSource
            switch provider {
            case .claude:
                source = .claudeConfigDir(path: dir.path)
            case .openai:
                source = .codexAuthFile(path: dir.appendingPathComponent("auth.json").path, accountIdHint: nil)
            case .antigravity:
                source = .antigravityHomeDir(path: dir.path)
            }
            let record = CustomAccountRecord(
                id: "custom:\(provider.rawValue):\(UUID().uuidString.lowercased())",
                provider: provider,
                label: label,
                source: source,
                isAppManagedProfile: true
            )
            preferences.addCustomAccount(record)
            addingProvider = nil
            newAccountLabel = ""
            statusBanner = "Opened Terminal for \"\(label)\". Complete sign-in, then click Refresh."
            AccountDiscovery.launchInteractiveSignIn(
                provider: provider,
                profileDir: dir,
                customAgyPath: preferences.customAgyPath
            )
        } catch {
            statusBanner = "Could not create profile folder: \(error.localizedDescription)"
        }
    }
}

private struct SpinningRefreshIcon: View {
    let isSpinning: Bool
    @State private var spinStart: Date?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isSpinning)) { context in
            let degrees: Double = {
                guard isSpinning else { return 0 }
                let start = spinStart ?? context.date
                let elapsed = max(0, context.date.timeIntervalSince(start))
                return (elapsed / 0.9 * 360.0).truncatingRemainder(dividingBy: 360.0)
            }()
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(degrees))
        }
        .frame(width: 24, height: 24)
        .contentShape(Rectangle())
        .transaction { $0.animation = nil }
        .onChange(of: isSpinning) { _, spinning in
            spinStart = spinning ? Date() : nil
        }
        .onAppear {
            spinStart = isSpinning ? Date() : nil
        }
    }
}
