import Foundation
import SwiftUI
import AppKit

public enum SubscriptionProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case claude
    case openai
    case antigravity

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .openai: return "OpenAI"
        case .antigravity: return "Antigravity"
        }
    }

    public var shortTabLabel: String {
        switch self {
        case .claude: return "Claude"
        case .openai: return "OpenAI"
        case .antigravity: return "Gemini"
        }
    }

    public var symbolName: String {
        switch self {
        case .claude: return "sun.max.fill"
        case .openai: return "circle.hexagongrid.fill"
        case .antigravity: return "sparkle"
        }
    }
}

public enum AccountSource: Codable, Hashable, Sendable {
    case claudeDefault
    case claudeConfigDir(path: String)
    case codexAuthFile(path: String, accountIdHint: String?)
    case openCodexEntry(filePath: String, entryName: String)
    case antigravityDefault
    case antigravityHomeDir(path: String)

    public var provider: SubscriptionProvider {
        switch self {
        case .claudeDefault, .claudeConfigDir:
            return .claude
        case .codexAuthFile, .openCodexEntry:
            return .openai
        case .antigravityDefault, .antigravityHomeDir:
            return .antigravity
        }
    }

    public var shortOriginDescription: String {
        switch self {
        case .claudeDefault:
            return "Default Claude Code login"
        case .claudeConfigDir(let path):
            return Self.abbreviateHome(path)
        case .codexAuthFile(let path, _):
            if path.contains("CodexBar/managed-codex-homes") {
                return "CodexBar managed account"
            }
            return Self.abbreviateHome(path)
        case .openCodexEntry(_, let name):
            return "OpenCodex (\(name))"
        case .antigravityDefault:
            return "Default Antigravity login"
        case .antigravityHomeDir(let path):
            return Self.abbreviateHome(path)
        }
    }

    private static func abbreviateHome(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

public struct CustomAccountRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let provider: SubscriptionProvider
    public var label: String
    public let source: AccountSource
    /// True when the profile directory was created inside ~/Library/Application Support/AIUsage/profiles.
    public let isAppManagedProfile: Bool

    public init(
        id: String,
        provider: SubscriptionProvider,
        label: String,
        source: AccountSource,
        isAppManagedProfile: Bool
    ) {
        self.id = id
        self.provider = provider
        self.label = label
        self.source = source
        self.isAppManagedProfile = isAppManagedProfile
    }
}

public struct ProviderAccount: Identifiable, Hashable, Sendable {
    public let id: String
    public let provider: SubscriptionProvider
    public let label: String
    public let email: String?
    public let workspaceLabel: String?
    public let primarySource: AccountSource
    public let fallbackSources: [AccountSource]
    public let isCustom: Bool

    public init(
        id: String,
        provider: SubscriptionProvider,
        label: String,
        email: String?,
        workspaceLabel: String?,
        primarySource: AccountSource,
        fallbackSources: [AccountSource],
        isCustom: Bool
    ) {
        self.id = id
        self.provider = provider
        self.label = label
        self.email = email
        self.workspaceLabel = workspaceLabel
        self.primarySource = primarySource
        self.fallbackSources = fallbackSources
        self.isCustom = isCustom
    }

    public var allSources: [AccountSource] {
        [primarySource] + fallbackSources
    }

    /// Concise label shown inside the segmented subaccount toggle.
    public var chipLabel: String {
        if let workspaceLabel, !workspaceLabel.isEmpty {
            return workspaceLabel
        }
        if !label.isEmpty {
            return label
        }
        if let email, !email.isEmpty {
            return email
        }
        return "Default"
    }

    /// Secondary descriptive identifier (prefers full email when distinct from chipLabel).
    public var detailLabel: String? {
        if let email, !email.isEmpty, email.caseInsensitiveCompare(chipLabel) != .orderedSame {
            return email
        }
        if let workspaceLabel, !workspaceLabel.isEmpty, workspaceLabel.caseInsensitiveCompare(label) != .orderedSame {
            return workspaceLabel
        }
        return nil
    }
}

public enum QuotaWindowKind: String, Codable, Sendable, Equatable {
    case fiveHour
    case weekly
    case other

    public var defaultDurationSeconds: TimeInterval? {
        switch self {
        case .fiveHour: return 5 * 3600
        case .weekly: return 7 * 86400
        case .other: return nil
        }
    }

    public var sortOrder: Int {
        switch self {
        case .fiveHour: return 0
        case .weekly: return 1
        case .other: return 2
        }
    }
}

public enum QuotaHealthLevel: Sendable, Equatable {
    case healthy
    case warning
    case critical
    case unknown

    public var swiftUIColor: Color {
        switch self {
        case .healthy:
            return Color(red: 0.20, green: 0.52, blue: 0.25)
        case .warning:
            return Color(red: 0.84, green: 0.50, blue: 0.06)
        case .critical:
            return Color(red: 0.80, green: 0.21, blue: 0.19)
        case .unknown:
            return .secondary
        }
    }

    public var paceMarkerColor: Color {
        switch self {
        case .healthy:
            return Color(red: 0.24, green: 0.78, blue: 0.35)
        case .warning:
            return Color(red: 0.96, green: 0.68, blue: 0.14)
        case .critical:
            return Color(red: 0.95, green: 0.30, blue: 0.28)
        case .unknown:
            return .secondary
        }
    }

    public var nsDotColor: NSColor {
        switch self {
        case .healthy:
            return NSColor(calibratedRed: 0.20, green: 0.78, blue: 0.35, alpha: 1.0)
        case .warning:
            return NSColor(calibratedRed: 0.96, green: 0.65, blue: 0.14, alpha: 1.0)
        case .critical:
            return NSColor(calibratedRed: 0.95, green: 0.26, blue: 0.21, alpha: 1.0)
        case .unknown:
            return NSColor.secondaryLabelColor
        }
    }
}

public struct QuotaWindow: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let badge: String?
    public let windowKind: QuotaWindowKind
    public let windowDurationSeconds: TimeInterval?
    /// Remaining quota fraction in 0...1 (1.0 = 100% remaining).
    public let remainingFraction: Double
    public let resetDate: Date?
    /// True if this is a secondary/extra model-scoped or alternate pool bucket (e.g. Claude Fable, Antigravity 3P).
    public let isSecondaryPool: Bool

    public init(
        id: String,
        title: String,
        subtitle: String?,
        badge: String?,
        windowKind: QuotaWindowKind,
        windowDurationSeconds: TimeInterval?,
        remainingFraction: Double,
        resetDate: Date?,
        isSecondaryPool: Bool
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.badge = badge
        self.windowKind = windowKind
        self.windowDurationSeconds = windowDurationSeconds
        self.remainingFraction = remainingFraction
        self.resetDate = resetDate
        self.isSecondaryPool = isSecondaryPool
    }

    public var clampedFraction: Double {
        min(max(remainingFraction, 0), 1)
    }

    public var remainingPercent: Int {
        Int((clampedFraction * 100).rounded())
    }

    public var healthLevel: QuotaHealthLevel {
        if remainingPercent <= 15 {
            return .critical
        } else if remainingPercent <= 40 {
            return .warning
        } else {
            return .healthy
        }
    }

    /// Fraction of the time window still remaining (0...1 from left edge), matching the pace tick mark.
    public func expectedRemainingFraction(at now: Date = Date()) -> Double? {
        guard let resetDate else { return nil }
        let duration = windowDurationSeconds ?? windowKind.defaultDurationSeconds
        guard let duration, duration > 0 else { return nil }

        let remaining = resetDate.timeIntervalSince(now)
        if remaining <= 0 { return 0 }
        if remaining >= duration { return 1 }
        return remaining / duration
    }

    public func formattedResetText(at now: Date = Date(), calendar: Calendar = .current, timeZone: TimeZone = .current) -> String {
        guard let resetDate else {
            return remainingPercent >= 100 ? "Full quota available" : "Reset time unavailable"
        }
        if resetDate <= now {
            return "Resets soon"
        }

        var cal = calendar
        cal.timeZone = timeZone
        let timeFormatter = DateFormatter()
        timeFormatter.locale = Locale(identifier: "en_US_POSIX")
        timeFormatter.timeZone = timeZone
        timeFormatter.dateFormat = "HH:mm"

        if cal.isDate(resetDate, inSameDayAs: now) {
            return "Resets Today \(timeFormatter.string(from: resetDate))"
        }
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: now),
           cal.isDate(resetDate, inSameDayAs: tomorrow) {
            return "Resets Tomorrow \(timeFormatter.string(from: resetDate))"
        }

        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.timeZone = timeZone
        dateFormatter.dateFormat = "MMM d, HH:mm"
        return "Resets \(dateFormatter.string(from: resetDate))"
    }

    public func formattedCountdown(at now: Date = Date()) -> String? {
        guard let resetDate else { return nil }
        let seconds = Int(resetDate.timeIntervalSince(now))
        guard seconds > 0 else { return nil }

        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        let minutes = (seconds % 3600) / 60

        if days > 0 {
            return "\(days)d \(hours)h"
        } else if hours > 0 {
            return "\(hours)h \(minutes)m"
        } else {
            return "\(max(1, minutes))m"
        }
    }
}

public struct AccountSnapshot: Codable, Sendable, Equatable {
    public let accountID: String
    public let provider: SubscriptionProvider
    public let accountLabel: String?
    public let planLabel: String?
    public let windows: [QuotaWindow]
    public let resetCreditsAvailable: Int?
    public let fetchedAt: Date
    public let errorMessage: String?
    public let isTransientError: Bool
    public let retryAfter: Date?
    public let staleNotice: String?

    public init(
        accountID: String,
        provider: SubscriptionProvider,
        accountLabel: String?,
        planLabel: String?,
        windows: [QuotaWindow],
        resetCreditsAvailable: Int?,
        fetchedAt: Date,
        errorMessage: String?,
        isTransientError: Bool = false,
        retryAfter: Date? = nil,
        staleNotice: String? = nil
    ) {
        self.accountID = accountID
        self.provider = provider
        self.accountLabel = accountLabel
        self.planLabel = planLabel
        self.windows = windows
        self.resetCreditsAvailable = resetCreditsAvailable
        self.fetchedAt = fetchedAt
        self.errorMessage = errorMessage
        self.isTransientError = isTransientError
        self.retryAfter = retryAfter
        self.staleNotice = staleNotice
    }

    public var isOperational: Bool {
        errorMessage == nil && !windows.isEmpty
    }

    /// Preserves the last known good quota windows during transient failures (e.g. HTTP 429 or timeouts)
    /// while attaching a non-destructive stale notice and retry deadline.
    public func preservingPrevious(_ previous: AccountSnapshot?) -> AccountSnapshot {
        if isOperational {
            return self
        }
        guard isTransientError, let prev = previous, !prev.windows.isEmpty else {
            return self
        }
        return AccountSnapshot(
            accountID: prev.accountID,
            provider: prev.provider,
            accountLabel: prev.accountLabel ?? accountLabel,
            planLabel: prev.planLabel ?? planLabel,
            windows: prev.windows,
            resetCreditsAvailable: prev.resetCreditsAvailable,
            fetchedAt: prev.fetchedAt,
            errorMessage: nil,
            isTransientError: true,
            retryAfter: retryAfter,
            staleNotice: errorMessage ?? "Temporary refresh error"
        )
    }

    public func formattedStaleAge(at now: Date = Date()) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince(fetchedAt)))
        if elapsed < 60 { return "just now" }
        let minutes = elapsed / 60
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        let remMinutes = minutes % 60
        if hours < 24 {
            return remMinutes > 0 ? "\(hours)h \(remMinutes)m ago" : "\(hours)h ago"
        }
        return "\(hours / 24)d ago"
    }

    public func formattedRetryAfter(at now: Date = Date(), timeZone: TimeZone = .current) -> String? {
        guard let retryAfter, retryAfter > now else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: retryAfter)
    }

    public var primaryWindows: [QuotaWindow] {
        windows.filter { !$0.isSecondaryPool }
    }

    public var secondaryWindows: [QuotaWindow] {
        windows.filter { $0.isSecondaryPool }
    }

    public func menuBarWindow(for mode: MenuBarMetricMode) -> QuotaWindow? {
        let candidates = primaryWindows.isEmpty ? windows : primaryWindows
        guard !candidates.isEmpty else { return nil }

        switch mode {
        case .lowest:
            return candidates.min(by: { $0.clampedFraction < $1.clampedFraction })
        case .fiveHour:
            return candidates.first(where: { $0.windowKind == .fiveHour })
                ?? candidates.first(where: { $0.windowKind == .weekly })
                ?? candidates.first
        case .weekly:
            return candidates.first(where: { $0.windowKind == .weekly })
                ?? candidates.first(where: { $0.windowKind == .fiveHour })
                ?? candidates.first
        }
    }
}

public enum ISO8601DateParser {
    private static let withFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let standard: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    public static func parse(_ string: String?) -> Date? {
        guard let raw = string?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return withFractional.date(from: raw) ?? standard.date(from: raw)
    }
}
