import Foundation
import Combine

public enum MenuBarMetricMode: String, CaseIterable, Identifiable {
    case lowest = "lowest"
    case fiveHour = "5h"
    case weekly = "weekly"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .lowest: return "Lowest (5h / Weekly)"
        case .fiveHour: return "5-hour Session"
        case .weekly: return "Weekly"
        }
    }
}

public enum MenuBarLayoutMode: String, CaseIterable, Identifiable {
    case separate = "separate"
    case merged = "merged"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .separate: return "Separate icon per provider"
        case .merged: return "Single compact icon"
        }
    }
}

public enum PopoverSelection: String, CaseIterable, Identifiable {
    case claude
    case openai
    case antigravity
    case all

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .claude: return "Claude"
        case .openai: return "OpenAI"
        case .antigravity: return "Antigravity"
        case .all: return "All Subscriptions"
        }
    }

    public init(provider: SubscriptionProvider) {
        switch provider {
        case .claude: self = .claude
        case .openai: self = .openai
        case .antigravity: self = .antigravity
        }
    }

    public var provider: SubscriptionProvider? {
        switch self {
        case .claude: return .claude
        case .openai: return .openai
        case .antigravity: return .antigravity
        case .all: return nil
        }
    }
}

public enum MergedMenuBarSource: String, CaseIterable, Identifiable {
    case lowest = "lowest"
    case claude = "claude"
    case openai = "openai"
    case antigravity = "antigravity"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .lowest: return "Lowest across enabled"
        case .claude: return "Claude"
        case .openai: return "OpenAI"
        case .antigravity: return "Antigravity (Gemini)"
        }
    }

    public var provider: SubscriptionProvider? {
        switch self {
        case .lowest: return nil
        case .claude: return .claude
        case .openai: return .openai
        case .antigravity: return .antigravity
        }
    }
}

@MainActor
public final class Preferences: ObservableObject {
    public static let shared = Preferences()

    private enum Keys {
        static let enabledProviders = "enabledProviders"
        static let menuBarProviders = "menuBarProviders"
        static let mergedMenuBarSource = "mergedMenuBarSource"
        static let menuBarMetric = "menuBarMetric"
        static let menuBarLayout = "menuBarLayout"
        static let showProviderGlyph = "showProviderGlyph"
        static let refreshIntervalSeconds = "refreshIntervalSeconds"
        static let customAgyPath = "customAgyPath"
        static let selectedPopoverView = "selectedPopoverView"
        static let selectedAccountIDs = "selectedAccountIDs"
        static let customAccounts = "customAccounts"
    }

    private let defaults: UserDefaults
    private let manageLaunchAgent: Bool
    private static let launchAgentLabel = "com.mattmatson.aiusage"

    @Published public var claudeEnabled: Bool {
        didSet { saveEnabledProviders() }
    }
    @Published public var openaiEnabled: Bool {
        didSet { saveEnabledProviders() }
    }
    @Published public var antigravityEnabled: Bool {
        didSet { saveEnabledProviders() }
    }

    @Published public var claudeInMenuBar: Bool {
        didSet { saveMenuBarProviders() }
    }
    @Published public var openaiInMenuBar: Bool {
        didSet { saveMenuBarProviders() }
    }
    @Published public var antigravityInMenuBar: Bool {
        didSet { saveMenuBarProviders() }
    }

    @Published public var mergedMenuBarSource: MergedMenuBarSource {
        didSet { defaults.set(mergedMenuBarSource.rawValue, forKey: Keys.mergedMenuBarSource) }
    }

    @Published public var menuBarMetric: MenuBarMetricMode {
        didSet { defaults.set(menuBarMetric.rawValue, forKey: Keys.menuBarMetric) }
    }

    @Published public var menuBarLayout: MenuBarLayoutMode {
        didSet { defaults.set(menuBarLayout.rawValue, forKey: Keys.menuBarLayout) }
    }

    @Published public var showProviderGlyph: Bool {
        didSet { defaults.set(showProviderGlyph, forKey: Keys.showProviderGlyph) }
    }

    @Published public var refreshIntervalSeconds: Int {
        didSet { defaults.set(refreshIntervalSeconds, forKey: Keys.refreshIntervalSeconds) }
    }

    @Published public var customAgyPath: String {
        didSet { defaults.set(customAgyPath, forKey: Keys.customAgyPath) }
    }

    @Published public var selectedPopoverView: PopoverSelection {
        didSet { defaults.set(selectedPopoverView.rawValue, forKey: Keys.selectedPopoverView) }
    }

    /// Active subaccount ID selected for each provider category.
    @Published public var selectedAccountIDs: [String: String] {
        didSet { defaults.set(selectedAccountIDs, forKey: Keys.selectedAccountIDs) }
    }

    /// User-added custom subaccounts (isolated login profiles or linked directories/files).
    @Published public var customAccounts: [CustomAccountRecord] {
        didSet {
            if let data = try? JSONEncoder().encode(customAccounts) {
                defaults.set(data, forKey: Keys.customAccounts)
            }
        }
    }

    @Published public var launchAtLogin: Bool {
        didSet {
            if launchAtLogin != oldValue, manageLaunchAgent {
                setLaunchAgentEnabled(launchAtLogin)
            }
        }
    }

    public var enabledProviders: [SubscriptionProvider] {
        var result: [SubscriptionProvider] = []
        if claudeEnabled { result.append(.claude) }
        if openaiEnabled { result.append(.openai) }
        if antigravityEnabled { result.append(.antigravity) }
        return result.isEmpty ? SubscriptionProvider.allCases : result
    }

    public func isEnabled(_ provider: SubscriptionProvider) -> Bool {
        switch provider {
        case .claude: return claudeEnabled
        case .openai: return openaiEnabled
        case .antigravity: return antigravityEnabled
        }
    }

    public func isShownInMenuBar(_ provider: SubscriptionProvider) -> Bool {
        switch provider {
        case .claude: return claudeInMenuBar
        case .openai: return openaiInMenuBar
        case .antigravity: return antigravityInMenuBar
        }
    }

    /// Enabled providers currently pinned in the macOS menu bar (always at least one so the app stays reachable).
    public var menuBarProviders: [SubscriptionProvider] {
        let enabled = enabledProviders
        let pinned = enabled.filter { isShownInMenuBar($0) }
        if !pinned.isEmpty {
            return pinned
        }
        return enabled.first.map { [$0] } ?? [.antigravity]
    }

    public func selectedAccountID(for provider: SubscriptionProvider) -> String? {
        selectedAccountIDs[provider.rawValue]
    }

    public func selectAccount(_ accountID: String, for provider: SubscriptionProvider) {
        if selectedAccountIDs[provider.rawValue] != accountID {
            selectedAccountIDs[provider.rawValue] = accountID
        }
    }

    public func addCustomAccount(_ record: CustomAccountRecord) {
        customAccounts.append(record)
        selectAccount(record.id, for: record.provider)
    }

    public func removeCustomAccount(id: String) {
        guard let index = customAccounts.firstIndex(where: { $0.id == id }) else { return }
        let removed = customAccounts.remove(at: index)

        if removed.isAppManagedProfile {
            let managedRoot = Self.managedProfilesRoot.path
            let pathToDelete: String?
            switch removed.source {
            case .claudeConfigDir(let path), .antigravityHomeDir(let path):
                pathToDelete = path
            case .codexAuthFile(let path, _):
                pathToDelete = URL(fileURLWithPath: path).deletingLastPathComponent().path
            default:
                pathToDelete = nil
            }
            if let pathToDelete, pathToDelete.hasPrefix(managedRoot + "/") {
                try? FileManager.default.removeItem(atPath: pathToDelete)
            }
        }
    }

    public static var managedProfilesRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AIUsage/profiles", isDirectory: true)
    }

    public static func createManagedProfileDirectory(for provider: SubscriptionProvider) throws -> URL {
        let dir = managedProfilesRoot
            .appendingPathComponent(provider.rawValue, isDirectory: true)
            .appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return dir
    }

    public init(defaults: UserDefaults = .standard, manageLaunchAgent: Bool = true) {
        self.defaults = defaults
        self.manageLaunchAgent = manageLaunchAgent
        if let saved = defaults.stringArray(forKey: Keys.enabledProviders) {
            let set = Set(saved)
            self.claudeEnabled = set.contains(SubscriptionProvider.claude.rawValue)
            self.openaiEnabled = set.contains(SubscriptionProvider.openai.rawValue)
            self.antigravityEnabled = set.contains(SubscriptionProvider.antigravity.rawValue)
        } else {
            self.claudeEnabled = true
            self.openaiEnabled = true
            self.antigravityEnabled = true
        }

        if let savedMenuBar = defaults.stringArray(forKey: Keys.menuBarProviders) {
            let set = Set(savedMenuBar)
            self.claudeInMenuBar = set.contains(SubscriptionProvider.claude.rawValue)
            self.openaiInMenuBar = set.contains(SubscriptionProvider.openai.rawValue)
            self.antigravityInMenuBar = set.contains(SubscriptionProvider.antigravity.rawValue)
        } else {
            self.claudeInMenuBar = true
            self.openaiInMenuBar = true
            self.antigravityInMenuBar = true
        }

        if let rawSource = defaults.string(forKey: Keys.mergedMenuBarSource),
           let source = MergedMenuBarSource(rawValue: rawSource) {
            self.mergedMenuBarSource = source
        } else {
            self.mergedMenuBarSource = .lowest
        }

        if let raw = defaults.string(forKey: Keys.menuBarMetric),
           let mode = MenuBarMetricMode(rawValue: raw) {
            self.menuBarMetric = mode
        } else {
            self.menuBarMetric = .lowest
        }

        if let raw = defaults.string(forKey: Keys.menuBarLayout),
           let mode = MenuBarLayoutMode(rawValue: raw) {
            self.menuBarLayout = mode
        } else {
            self.menuBarLayout = .separate
        }

        if defaults.object(forKey: Keys.showProviderGlyph) == nil {
            self.showProviderGlyph = true
        } else {
            self.showProviderGlyph = defaults.bool(forKey: Keys.showProviderGlyph)
        }

        let interval = defaults.integer(forKey: Keys.refreshIntervalSeconds)
        self.refreshIntervalSeconds = interval > 0 ? interval : 120

        self.customAgyPath = defaults.string(forKey: Keys.customAgyPath) ?? ""

        if let raw = defaults.string(forKey: Keys.selectedPopoverView),
           let sel = PopoverSelection(rawValue: raw) {
            self.selectedPopoverView = sel
        } else {
            self.selectedPopoverView = .antigravity
        }

        self.selectedAccountIDs = defaults.dictionary(forKey: Keys.selectedAccountIDs) as? [String: String] ?? [:]

        if let data = defaults.data(forKey: Keys.customAccounts),
           let decoded = try? JSONDecoder().decode([CustomAccountRecord].self, from: data) {
            self.customAccounts = decoded
        } else {
            self.customAccounts = []
        }

        self.launchAtLogin = FileManager.default.fileExists(atPath: Self.launchAgentURL.path)
    }

    private func saveEnabledProviders() {
        var list: [String] = []
        if claudeEnabled { list.append(SubscriptionProvider.claude.rawValue) }
        if openaiEnabled { list.append(SubscriptionProvider.openai.rawValue) }
        if antigravityEnabled { list.append(SubscriptionProvider.antigravity.rawValue) }
        defaults.set(list, forKey: Keys.enabledProviders)
    }

    private func saveMenuBarProviders() {
        var list: [String] = []
        if claudeInMenuBar { list.append(SubscriptionProvider.claude.rawValue) }
        if openaiInMenuBar { list.append(SubscriptionProvider.openai.rawValue) }
        if antigravityInMenuBar { list.append(SubscriptionProvider.antigravity.rawValue) }
        defaults.set(list, forKey: Keys.menuBarProviders)
    }

    static var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }

    private func setLaunchAgentEnabled(_ enabled: Bool) {
        let plistURL = Self.launchAgentURL
        if !enabled {
            try? FileManager.default.removeItem(at: plistURL)
            return
        }

        let executablePath: String
        if Bundle.main.bundlePath.hasSuffix(".app"), let exec = Bundle.main.executablePath {
            executablePath = exec
        } else {
            executablePath = "/Applications/AI Usage.app/Contents/MacOS/AIUsage"
        }

        let plist: [String: Any] = [
            "Label": Self.launchAgentLabel,
            "ProgramArguments": [executablePath],
            "RunAtLoad": true,
            "KeepAlive": false
        ]

        do {
            try FileManager.default.createDirectory(
                at: plistURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: plistURL, options: .atomic)
        } catch {
            DispatchQueue.main.async { [weak self] in
                self?.launchAtLogin = false
            }
        }
    }
}
