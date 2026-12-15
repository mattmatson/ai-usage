import Foundation
import Combine
import AppKit
import CryptoKit

@MainActor
public final class UsageService: ObservableObject {
    @Published public private(set) var accountsByProvider: [SubscriptionProvider: [ProviderAccount]] = [:]
    @Published public private(set) var snapshotsByAccountID: [String: AccountSnapshot] = [:]
    @Published public private(set) var isRefreshing: Bool = false
    @Published public private(set) var lastUpdated: Date?

    private let preferences: Preferences
    private var timer: Timer?
    private var recoveryTimer: Timer?
    private var cancellables: Set<AnyCancellable> = []
    private var wakeObserver: NSObjectProtocol?
    private var refreshTask: Task<Void, Never>?

    private var rateLimitUntil: [String: Date] = [:]
    private var consecutiveRateLimits: [String: Int] = [:]
    private var lastSuccessAt: [String: Date] = [:]

    /// Anthropic's /api/oauth/usage has a strict per-account rate limit shared with Claude Code and T3 Code.
    private static let claudeMinPassiveInterval: TimeInterval = 300
    private static let defaultMinPopoverInterval: TimeInterval = 60

    public init(preferences: Preferences) {
        self.preferences = preferences
        let cached = SnapshotDiskCache.load()
        self.snapshotsByAccountID = cached
        for (id, snap) in cached where snap.isOperational {
            self.lastSuccessAt[id] = snap.fetchedAt
        }
        reloadAccounts()
        setupObservers()
        restartTimer()
        refresh(force: true)
    }

    /// Deterministic offline initializer for previews, tests, and documentation screenshot rendering.
    public init(
        preferences: Preferences,
        previewAccounts: [SubscriptionProvider: [ProviderAccount]],
        previewSnapshots: [String: AccountSnapshot],
        lastUpdated: Date = Date()
    ) {
        self.preferences = preferences
        self.accountsByProvider = previewAccounts
        self.snapshotsByAccountID = previewSnapshots
        self.lastUpdated = lastUpdated
        self.isRefreshing = false
    }

    deinit {
        timer?.invalidate()
        recoveryTimer?.invalidate()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    public func accounts(for provider: SubscriptionProvider) -> [ProviderAccount] {
        accountsByProvider[provider] ?? []
    }

    public func activeAccount(for provider: SubscriptionProvider) -> ProviderAccount? {
        let list = accounts(for: provider)
        guard !list.isEmpty else { return nil }
        if let savedID = preferences.selectedAccountID(for: provider),
           let match = list.first(where: { $0.id == savedID }) {
            return match
        }
        return list.first
    }

    public func snapshot(forAccountID id: String) -> AccountSnapshot? {
        snapshotsByAccountID[id]
    }

    public func activeSnapshot(for provider: SubscriptionProvider) -> AccountSnapshot? {
        guard let account = activeAccount(for: provider) else { return nil }
        return snapshotsByAccountID[account.id]
    }

    public func reloadAccounts() {
        let discovered = AccountDiscovery.discoverAll(customAccounts: preferences.customAccounts)
        accountsByProvider = discovered

        for provider in SubscriptionProvider.allCases {
            let list = discovered[provider] ?? []
            if let current = preferences.selectedAccountID(for: provider),
               list.contains(where: { $0.id == current }) {
                continue
            }
            if let first = list.first {
                preferences.selectAccount(first.id, for: provider)
            }
        }
    }

    public func refresh(force: Bool = true, isBackgroundTimer: Bool = false) {
        // Avoid cancelling an in-flight request when passively opening the popover or on timer ticks.
        if !force && isRefreshing {
            return
        }

        let now = Date()
        reloadAccounts()

        let enabledSet = Set(preferences.enabledProviders)
        let allEnabledAccounts = SubscriptionProvider.allCases
            .filter { enabledSet.contains($0) }
            .flatMap { accountsByProvider[$0] ?? [] }

        let accountsToFetch = allEnabledAccounts.filter { account in
            // Never re-hit an endpoint while inside an active HTTP 429 cooldown window.
            if let blockedUntil = rateLimitUntil[account.id], blockedUntil > now {
                return false
            }
            if force {
                return true
            }
            guard let lastSuccess = lastSuccessAt[account.id] else {
                return true
            }
            let elapsed = now.timeIntervalSince(lastSuccess)
            if account.provider == .claude {
                let minInterval = max(Self.claudeMinPassiveInterval, TimeInterval(preferences.refreshIntervalSeconds))
                return elapsed >= minInterval
            }
            let minInterval = isBackgroundTimer
                ? TimeInterval(max(30, preferences.refreshIntervalSeconds))
                : Self.defaultMinPopoverInterval
            return elapsed >= minInterval
        }

        guard !accountsToFetch.isEmpty else {
            scheduleRecoveryTimerIfNeeded(now: now)
            return
        }

        refreshTask?.cancel()
        let customAgyPath = preferences.customAgyPath

        isRefreshing = true
        refreshTask = Task { [weak self] in
            let results = await Self.fetchAll(accounts: accountsToFetch, customAgyPath: customAgyPath)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                let completedAt = Date()
                for (accountID, rawSnap) in results {
                    var adjustedSnap = rawSnap
                    if rawSnap.isOperational {
                        self.consecutiveRateLimits[accountID] = 0
                        self.rateLimitUntil[accountID] = nil
                        self.lastSuccessAt[accountID] = completedAt
                    } else if rawSnap.retryAfter != nil {
                        let count = (self.consecutiveRateLimits[accountID] ?? 0) + 1
                        self.consecutiveRateLimits[accountID] = count
                        let backoffSeconds = Self.rateLimitBackoffSeconds(
                            retryAfterDate: rawSnap.retryAfter,
                            consecutiveCount: count,
                            now: completedAt
                        )
                        let until = completedAt.addingTimeInterval(backoffSeconds)
                        self.rateLimitUntil[accountID] = until
                        adjustedSnap = AccountSnapshot(
                            accountID: rawSnap.accountID,
                            provider: rawSnap.provider,
                            accountLabel: rawSnap.accountLabel,
                            planLabel: rawSnap.planLabel,
                            windows: rawSnap.windows,
                            resetCreditsAvailable: rawSnap.resetCreditsAvailable,
                            fetchedAt: rawSnap.fetchedAt,
                            errorMessage: rawSnap.errorMessage,
                            isTransientError: true,
                            retryAfter: until,
                            staleNotice: rawSnap.staleNotice
                        )
                    }

                    let merged = adjustedSnap.preservingPrevious(self.snapshotsByAccountID[accountID])
                    self.snapshotsByAccountID[accountID] = merged
                }

                SnapshotDiskCache.save(self.snapshotsByAccountID)
                self.lastUpdated = completedAt
                self.isRefreshing = false
                self.scheduleRecoveryTimerIfNeeded(now: completedAt)
            }
        }
    }

    nonisolated static func rateLimitBackoffSeconds(
        retryAfterDate: Date?,
        consecutiveCount: Int,
        now: Date
    ) -> TimeInterval {
        let exponential = min(600.0, 120.0 * pow(2.0, Double(max(0, consecutiveCount - 1))))
        if let retryAfterDate {
            let serverDelay = retryAfterDate.timeIntervalSince(now)
            if serverDelay > 1 {
                return min(3600.0, max(serverDelay, 30.0))
            }
        }
        return exponential
    }

    private func scheduleRecoveryTimerIfNeeded(now: Date) {
        recoveryTimer?.invalidate()
        recoveryTimer = nil

        let upcoming = rateLimitUntil.values.filter { $0 > now }.min()
        guard let nextRetry = upcoming else { return }

        let delay = max(5.0, nextRetry.timeIntervalSince(now) + 2.0)
        recoveryTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh(force: false, isBackgroundTimer: true)
            }
        }
        if let recoveryTimer {
            RunLoop.main.add(recoveryTimer, forMode: .common)
        }
    }

    private func setupObservers() {
        preferences.$refreshIntervalSeconds
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.restartTimer()
            }
            .store(in: &cancellables)

        preferences.$customAgyPath
            .dropFirst()
            .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.refresh(force: true)
            }
            .store(in: &cancellables)

        preferences.$customAccounts
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refresh(force: true)
            }
            .store(in: &cancellables)

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                self?.refresh(force: false, isBackgroundTimer: true)
            }
        }
    }

    private func restartTimer() {
        timer?.invalidate()
        let interval = TimeInterval(max(30, preferences.refreshIntervalSeconds))
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh(force: false, isBackgroundTimer: true)
            }
        }
        if let timer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    public nonisolated static func fetchAll(
        accounts: [ProviderAccount],
        customAgyPath: String
    ) async -> [String: AccountSnapshot] {
        await withTaskGroup(of: (String, AccountSnapshot).self) { group in
            for account in accounts {
                group.addTask {
                    let snap = await fetchAccount(account, customAgyPath: customAgyPath)
                    return (account.id, snap)
                }
            }

            var out: [String: AccountSnapshot] = [:]
            for await (id, snap) in group {
                out[id] = snap
            }
            return out
        }
    }

    nonisolated static func fetchAccount(
        _ account: ProviderAccount,
        customAgyPath: String,
        sourceExecutor: (@Sendable (AccountSource, ProviderAccount, String) async -> AccountSnapshot)? = nil
    ) async -> AccountSnapshot {
        let execute = sourceExecutor ?? { source, account, customAgyPath in
            switch source {
            case .claudeDefault:
                return await ClaudeFetcher.fetch(account: account, configDir: nil)
            case .claudeConfigDir(let path):
                return await ClaudeFetcher.fetch(account: account, configDir: path)
            case .codexAuthFile(let path, let accountIdHint):
                return await OpenAIFetcher.fetchFromAuthFile(account: account, path: path, accountIdHint: accountIdHint)
            case .openCodexEntry(let filePath, let entryName):
                return await OpenAIFetcher.fetchFromOpenCodex(account: account, filePath: filePath, entryName: entryName)
            case .antigravityDefault:
                return await AntigravityFetcher.fetch(account: account, profileOrHomeDir: nil, customAgyPath: customAgyPath)
            case .antigravityHomeDir(let path):
                return await AntigravityFetcher.fetch(account: account, profileOrHomeDir: path, customAgyPath: customAgyPath)
            }
        }

        var lastSnapshot: AccountSnapshot?
        for source in account.allSources {
            let snap = await execute(source, account, customAgyPath)
            if snap.isOperational {
                return snap
            }
            lastSnapshot = snap
        }
        return lastSnapshot ?? AccountSnapshot(
            accountID: account.id,
            provider: account.provider,
            accountLabel: account.email ?? account.label,
            planLabel: account.provider.displayName,
            windows: [],
            resetCreditsAvailable: nil,
            fetchedAt: Date(),
            errorMessage: "No credential source configured."
        )
    }
}

// MARK: - Subprocess Helper

private enum ProcessRunner {
    struct Output {
        let stdout: Data
        let stderr: Data
        let exitCode: Int32
    }

    static func run(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        stdinData: Data? = nil,
        currentDirectoryURL: URL? = nil,
        timeoutSeconds: TimeInterval = 15
    ) async throws -> Output {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                if let environment {
                    process.environment = environment
                }
                if let currentDirectoryURL {
                    process.currentDirectoryURL = currentDirectoryURL
                }

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                let stdinPipe: Pipe? = stdinData != nil ? Pipe() : nil
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe
                process.standardInput = stdinPipe ?? FileHandle.nullDevice

                let lock = NSLock()
                var resumed = false
                func finish(_ result: Result<Output, Error>) {
                    lock.lock()
                    defer { lock.unlock() }
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(with: result)
                }

                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                timer.schedule(deadline: .now() + timeoutSeconds)
                timer.setEventHandler {
                    if process.isRunning {
                        process.terminate()
                    }
                    finish(.failure(NSError(
                        domain: "AIUsage.ProcessRunner",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: "Timed out running \(URL(fileURLWithPath: executable).lastPathComponent)."]
                    )))
                }
                timer.resume()

                do {
                    try process.run()
                } catch {
                    timer.cancel()
                    finish(.failure(error))
                    return
                }

                if let stdinPipe, let stdinData {
                    DispatchQueue.global(qos: .userInitiated).async {
                        try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinData)
                        try? stdinPipe.fileHandleForWriting.close()
                    }
                }

                // Read stdout and stderr concurrently to avoid pipe-buffer stalls.
                let group = DispatchGroup()
                var outData = Data()
                var errData = Data()

                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }

                group.wait()
                process.waitUntilExit()
                timer.cancel()

                finish(.success(Output(stdout: outData, stderr: errData, exitCode: process.terminationStatus)))
            }
        }
    }
}

// MARK: - Anthropic / Claude Fetcher

enum ClaudeFetcher {
    private struct ClaudeUsageAPIResponse: Decodable {
        struct Bucket: Decodable {
            let utilization: Double?
            let utilizationPrecise: Double?
            let resetsAt: String?

            enum CodingKeys: String, CodingKey {
                case utilization
                case utilizationPrecise = "utilization_precise"
                case resetsAt = "resets_at"
            }

            var effectiveUsedPercent: Double? {
                utilizationPrecise ?? utilization
            }
        }

        struct ScopedLimit: Decodable {
            struct Scope: Decodable {
                struct Model: Decodable {
                    let displayName: String?
                    enum CodingKeys: String, CodingKey {
                        case displayName = "display_name"
                    }
                }
                let model: Model?
            }

            let kind: String?
            let percent: Double?
            let percentPrecise: Double?
            let resetsAt: String?
            let scope: Scope?

            enum CodingKeys: String, CodingKey {
                case kind
                case percent
                case percentPrecise = "percent_precise"
                case resetsAt = "resets_at"
                case scope
            }
        }

        struct ModelScopedItem: Decodable {
            let displayName: String?
            let utilization: Double?
            let utilizationPrecise: Double?
            let resetsAt: String?

            enum CodingKeys: String, CodingKey {
                case displayName = "display_name"
                case utilization
                case utilizationPrecise = "utilization_precise"
                case resetsAt = "resets_at"
            }
        }

        let fiveHour: Bucket?
        let sevenDay: Bucket?
        let limits: [ScopedLimit]?
        let modelScoped: [ModelScopedItem]?

        enum CodingKeys: String, CodingKey {
            case fiveHour = "five_hour"
            case sevenDay = "seven_day"
            case limits
            case modelScoped = "model_scoped"
        }
    }

    private struct CLIControlEnvelope: Decodable {
        struct ResponseWrapper: Decodable {
            struct UsagePayload: Decodable {
                let subscriptionType: String?
                let rateLimitsAvailable: Bool?
                let rateLimits: ClaudeUsageAPIResponse?

                enum CodingKeys: String, CodingKey {
                    case subscriptionType = "subscription_type"
                    case rateLimitsAvailable = "rate_limits_available"
                    case rateLimits = "rate_limits"
                }
            }

            let subtype: String?
            let requestId: String?
            let response: UsagePayload?

            enum CodingKeys: String, CodingKey {
                case subtype
                case requestId = "request_id"
                case response
            }
        }

        let type: String?
        let response: ResponseWrapper?
    }

    private struct ClaudeCredentialsPayload: Decodable {
        struct OAuth: Decodable {
            let accessToken: String?
            let subscriptionType: String?
            let expiresAt: Double?
        }
        let claudeAiOauth: OAuth?
        let accessToken: String?
    }

    private static func resolveClaudeBinary() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return AccountDiscovery.resolveBinary(named: "claude", extra: [
            "\(home)/.local/share/pi-node/current/bin/claude",
            "\(home)/.local/bin/claude",
            "\(home)/.claude/local/claude",
            "\(home)/.homebrew/bin/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude"
        ])
    }

    static func fetch(
        account: ProviderAccount,
        configDir: String?,
        session: URLSession = .shared
    ) async -> AccountSnapshot {
        let now = Date()
        let configURL: URL = {
            if let configDir {
                return URL(fileURLWithPath: configDir).appendingPathComponent(".claude.json")
            }
            return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")
        }()
        let accountEmail = AccountDiscovery.readClaudeEmail(configJsonURL: configURL) ?? account.email

        // 1. Prefer official Claude CLI `get_usage` control request: automatically refreshes expired
        // OAuth tokens in Keychain and avoids direct /api/oauth/usage 429 rate-limit loops.
        if let cliSnap = await fetchViaCLI(account: account, configDir: configDir, accountEmail: accountEmail, now: now),
           cliSnap.isOperational {
            return cliSnap
        }

        // 2. Fallback to direct OAuth endpoint when Claude CLI is unavailable.
        do {
            let (token, subscriptionType, isExpired) = try await loadCredentials(configDir: configDir, now: now)
            if isExpired {
                return AccountSnapshot(
                    accountID: account.id,
                    provider: .claude,
                    accountLabel: accountEmail ?? account.label,
                    planLabel: "Claude",
                    windows: [],
                    resetCreditsAvailable: nil,
                    fetchedAt: now,
                    errorMessage: "Claude OAuth token expired. Run `claude` to refresh sign-in.",
                    isTransientError: false
                )
            }
            return await fetchWithToken(
                account: account,
                token: token,
                accountEmail: accountEmail,
                subscriptionType: subscriptionType,
                session: session,
                now: now
            )
        } catch {
            return AccountSnapshot(
                accountID: account.id,
                provider: .claude,
                accountLabel: accountEmail ?? account.label,
                planLabel: "Claude",
                windows: [],
                resetCreditsAvailable: nil,
                fetchedAt: now,
                errorMessage: error.localizedDescription
            )
        }
    }

    private static func fetchViaCLI(
        account: ProviderAccount,
        configDir: String?,
        accountEmail: String?,
        now: Date
    ) async -> AccountSnapshot? {
        guard let claudePath = resolveClaudeBinary() else {
            return nil
        }

        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extraPaths = [
            "\(home)/.local/share/pi-node/current/bin",
            "\(home)/.local/bin",
            "\(home)/.homebrew/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin"
        ]
        let currentPath = env["PATH"] ?? ""
        env["PATH"] = (extraPaths + [currentPath]).filter { !$0.isEmpty }.joined(separator: ":")
        if let configDir {
            env["CLAUDE_CONFIG_DIR"] = (configDir as NSString).expandingTildeInPath
        }

        let stdinLines = [
            "{\"type\":\"control_request\",\"request_id\":\"1\",\"request\":{\"subtype\":\"initialize\"}}",
            "{\"type\":\"control_request\",\"request_id\":\"2\",\"request\":{\"subtype\":\"get_usage\",\"skip_behaviors\":true}}"
        ].joined(separator: "\n") + "\n"

        guard let output = try? await ProcessRunner.run(
            executable: claudePath,
            arguments: [
                "--input-format", "stream-json",
                "--output-format", "stream-json",
                "--verbose",
                "--no-session-persistence",
                "--setting-sources", "user"
            ],
            environment: env,
            stdinData: Data(stdinLines.utf8),
            currentDirectoryURL: FileManager.default.temporaryDirectory,
            timeoutSeconds: 15
        ), output.exitCode == 0 else {
            return nil
        }

        return parseCLIStreamOutput(
            output.stdout,
            account: account,
            accountEmail: accountEmail,
            now: now
        )
    }

    static func parseCLIStreamOutput(
        _ data: Data,
        account: ProviderAccount,
        accountEmail: String?,
        now: Date = Date()
    ) -> AccountSnapshot? {
        let text = String(decoding: data, as: UTF8.self)
        for line in text.split(whereSeparator: \.isNewline) {
            guard let lineData = String(line).data(using: .utf8),
                  let envelope = try? JSONDecoder().decode(CLIControlEnvelope.self, from: lineData),
                  envelope.type == "control_response",
                  let wrapper = envelope.response,
                  wrapper.requestId == "2",
                  wrapper.subtype == "success",
                  let payload = wrapper.response,
                  payload.rateLimitsAvailable == true,
                  let rateLimits = payload.rateLimits else {
                continue
            }
            return buildSnapshot(
                from: rateLimits,
                account: account,
                accountEmail: accountEmail,
                subscriptionType: payload.subscriptionType,
                now: now
            )
        }
        return nil
    }

    static func fetchWithToken(
        account: ProviderAccount,
        token: String,
        accountEmail: String?,
        subscriptionType: String?,
        session: URLSession = .shared,
        now: Date = Date()
    ) async -> AccountSnapshot {
        do {
            var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
            request.httpMethod = "GET"
            request.timeoutInterval = 12
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
            request.setValue("claude-code/2.1.346", forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return AccountSnapshot(
                    accountID: account.id,
                    provider: .claude,
                    accountLabel: accountEmail ?? account.label,
                    planLabel: "Claude",
                    windows: [],
                    resetCreditsAvailable: nil,
                    fetchedAt: now,
                    errorMessage: "Invalid HTTP response.",
                    isTransientError: true
                )
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return AccountSnapshot(
                    accountID: account.id,
                    provider: .claude,
                    accountLabel: accountEmail ?? account.label,
                    planLabel: "Claude",
                    windows: [],
                    resetCreditsAvailable: nil,
                    fetchedAt: now,
                    errorMessage: "Session expired. Re-run `claude` for this account.",
                    isTransientError: false
                )
            }
            if http.statusCode == 429 {
                let retryDate = RateLimitParser.parseRetryAfter(from: http, now: now) ?? now.addingTimeInterval(120)
                return AccountSnapshot(
                    accountID: account.id,
                    provider: .claude,
                    accountLabel: accountEmail ?? account.label,
                    planLabel: "Claude",
                    windows: [],
                    resetCreditsAvailable: nil,
                    fetchedAt: now,
                    errorMessage: "Rate limited by Anthropic (HTTP 429).",
                    isTransientError: true,
                    retryAfter: retryDate
                )
            }
            guard (200..<300).contains(http.statusCode) else {
                return AccountSnapshot(
                    accountID: account.id,
                    provider: .claude,
                    accountLabel: accountEmail ?? account.label,
                    planLabel: "Claude",
                    windows: [],
                    resetCreditsAvailable: nil,
                    fetchedAt: now,
                    errorMessage: "Anthropic API returned HTTP \(http.statusCode).",
                    isTransientError: http.statusCode >= 500
                )
            }

            return try parseUsageJSON(
                data,
                account: account,
                accountEmail: accountEmail,
                subscriptionType: subscriptionType,
                now: now
            )
        } catch {
            return AccountSnapshot(
                accountID: account.id,
                provider: .claude,
                accountLabel: accountEmail ?? account.label,
                planLabel: "Claude",
                windows: [],
                resetCreditsAvailable: nil,
                fetchedAt: now,
                errorMessage: error.localizedDescription,
                isTransientError: error is URLError
            )
        }
    }

    static func parseUsageJSON(
        _ data: Data,
        account: ProviderAccount,
        accountEmail: String?,
        subscriptionType: String?,
        now: Date = Date()
    ) throws -> AccountSnapshot {
        let decoded = try JSONDecoder().decode(ClaudeUsageAPIResponse.self, from: data)
        return buildSnapshot(
            from: decoded,
            account: account,
            accountEmail: accountEmail,
            subscriptionType: subscriptionType,
            now: now
        )
    }

    private static func buildSnapshot(
        from decoded: ClaudeUsageAPIResponse,
        account: ProviderAccount,
        accountEmail: String?,
        subscriptionType: String?,
        now: Date
    ) -> AccountSnapshot {
        var windows: [QuotaWindow] = []

        if let fiveHour = decoded.fiveHour, let used = fiveHour.effectiveUsedPercent {
            windows.append(QuotaWindow(
                id: "\(account.id)-5h",
                title: "Session Usage",
                subtitle: "5-hour rolling window",
                badge: nil,
                windowKind: .fiveHour,
                windowDurationSeconds: 5 * 3600,
                remainingFraction: max(0, min(1, (100.0 - used) / 100.0)),
                resetDate: ISO8601DateParser.parse(fiveHour.resetsAt),
                isSecondaryPool: false
            ))
        }

        if let sevenDay = decoded.sevenDay, let used = sevenDay.effectiveUsedPercent {
            windows.append(QuotaWindow(
                id: "\(account.id)-weekly",
                title: "All models",
                subtitle: nil,
                badge: "Weekly",
                windowKind: .weekly,
                windowDurationSeconds: 7 * 86400,
                remainingFraction: max(0, min(1, (100.0 - used) / 100.0)),
                resetDate: ISO8601DateParser.parse(sevenDay.resetsAt),
                isSecondaryPool: false
            ))
        }

        var addedScopedNames: Set<String> = []
        if let scopedLimits = decoded.limits {
            for item in scopedLimits where item.kind == "weekly_scoped" {
                guard let modelName = item.scope?.model?.displayName,
                      let used = item.percentPrecise ?? item.percent else { continue }
                let key = modelName.lowercased()
                guard addedScopedNames.insert(key).inserted else { continue }
                windows.append(QuotaWindow(
                    id: "\(account.id)-scoped-\(key)",
                    title: modelName,
                    subtitle: nil,
                    badge: "Weekly",
                    windowKind: .weekly,
                    windowDurationSeconds: 7 * 86400,
                    remainingFraction: max(0, min(1, (100.0 - used) / 100.0)),
                    resetDate: ISO8601DateParser.parse(item.resetsAt),
                    isSecondaryPool: true
                ))
            }
        }

        if let modelScoped = decoded.modelScoped {
            for item in modelScoped {
                guard let modelName = item.displayName,
                      let used = item.utilizationPrecise ?? item.utilization else { continue }
                let key = modelName.lowercased()
                guard addedScopedNames.insert(key).inserted else { continue }
                windows.append(QuotaWindow(
                    id: "\(account.id)-scoped-\(key)",
                    title: modelName,
                    subtitle: nil,
                    badge: "Weekly",
                    windowKind: .weekly,
                    windowDurationSeconds: 7 * 86400,
                    remainingFraction: max(0, min(1, (100.0 - used) / 100.0)),
                    resetDate: ISO8601DateParser.parse(item.resetsAt),
                    isSecondaryPool: true
                ))
            }
        }

        let planLabel: String? = subscriptionType.map { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return "Claude" }
            return "Claude \(trimmed.prefix(1).uppercased())\(trimmed.dropFirst())"
        }

        return AccountSnapshot(
            accountID: account.id,
            provider: .claude,
            accountLabel: accountEmail ?? account.label,
            planLabel: planLabel ?? "Claude",
            windows: windows,
            resetCreditsAvailable: nil,
            fetchedAt: now,
            errorMessage: windows.isEmpty ? "No usage windows returned." : nil
        )
    }

    private static func loadCredentials(configDir: String?, now: Date) async throws -> (String, String?, Bool) {
        let serviceNames: [String]
        let fileURL: URL

        if let configDir {
            let expanded = (configDir as NSString).expandingTildeInPath
            let resolved = URL(fileURLWithPath: expanded).resolvingSymlinksInPath().path
            let hashSuffix = sha256Prefix8(resolved)
            let expandedHashSuffix = sha256Prefix8(expanded)
            serviceNames = Array(Set([
                "Claude Code-credentials-\(hashSuffix)",
                "Claude Code-credentials-\(expandedHashSuffix)"
            ]))
            fileURL = URL(fileURLWithPath: expanded).appendingPathComponent(".credentials.json")
        } else {
            serviceNames = ["Claude Code-credentials"]
            fileURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/.credentials.json")
        }

        // 1. Keychain via /usr/bin/security (avoids ACL prompts for ad-hoc signed apps)
        for service in serviceNames {
            if let output = try? await ProcessRunner.run(
                executable: "/usr/bin/security",
                arguments: ["find-generic-password", "-s", service, "-w"],
                timeoutSeconds: 6
            ), output.exitCode == 0 {
                let raw = String(decoding: output.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if let parsed = parseCredentials(raw.data(using: .utf8), now: now) {
                    return parsed
                }
            }
        }

        // 2. Credentials file fallback
        if let parsed = parseCredentials(try? Data(contentsOf: fileURL), now: now) {
            return parsed
        }

        let hint = configDir == nil
            ? "Sign in with Claude Code (`claude`) to load limits."
            : "Finish signing in via Claude Code for this profile, then refresh."
        throw NSError(domain: "ClaudeFetcher", code: -2, userInfo: [NSLocalizedDescriptionKey: hint])
    }

    private static func parseCredentials(_ data: Data?, now: Date) -> (String, String?, Bool)? {
        guard let data,
              let payload = try? JSONDecoder().decode(ClaudeCredentialsPayload.self, from: data),
              let token = payload.claudeAiOauth?.accessToken ?? payload.accessToken,
              !token.isEmpty else {
            return nil
        }
        let isExpired: Bool
        if let rawExp = payload.claudeAiOauth?.expiresAt, rawExp > 0 {
            let expSec = rawExp > 10_000_000_000 ? rawExp / 1000.0 : rawExp
            isExpired = Date(timeIntervalSince1970: expSec) <= now
        } else {
            isExpired = false
        }
        return (token, payload.claudeAiOauth?.subscriptionType, isExpired)
    }

    private static func sha256Prefix8(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.prefix(4).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - OpenAI / Codex Fetcher

enum OpenAIFetcher {
    private struct CodexAuthFile: Decodable {
        struct Tokens: Decodable {
            let accessToken: String?
            let accountId: String?

            enum CodingKeys: String, CodingKey {
                case accessToken = "access_token"
                case accountId = "account_id"
            }
        }
        let tokens: Tokens?
    }

    private struct OpenCodexEntry: Decodable {
        struct Credential: Decodable {
            let accessToken: String?
            let chatgptAccountId: String?
        }
        let credential: Credential?
        let deletedAt: Double?
    }

    private struct WhamUsageResponse: Decodable {
        struct RateLimit: Decodable {
            let primaryWindow: Window?
            let secondaryWindow: Window?

            enum CodingKeys: String, CodingKey {
                case primaryWindow = "primary_window"
                case secondaryWindow = "secondary_window"
            }
        }

        struct Window: Decodable {
            let usedPercent: Double?
            let limitWindowSeconds: TimeInterval?
            let resetAfterSeconds: TimeInterval?
            let resetAt: TimeInterval?

            enum CodingKeys: String, CodingKey {
                case usedPercent = "used_percent"
                case limitWindowSeconds = "limit_window_seconds"
                case resetAfterSeconds = "reset_after_seconds"
                case resetAt = "reset_at"
            }
        }

        struct ResetCredits: Decodable {
            let availableCount: Int?
            enum CodingKeys: String, CodingKey {
                case availableCount = "available_count"
            }
        }

        let email: String?
        let planType: String?
        let rateLimit: RateLimit?
        let resetCredits: ResetCredits?

        enum CodingKeys: String, CodingKey {
            case email
            case planType = "plan_type"
            case rateLimit = "rate_limit"
            case resetCredits = "rate_limit_reset_credits"
        }
    }

    static func fetchFromAuthFile(account: ProviderAccount, path: String, accountIdHint: String?) async -> AccountSnapshot {
        let expanded = (path as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        guard let data = try? Data(contentsOf: url),
              let auth = try? JSONDecoder().decode(CodexAuthFile.self, from: data),
              let token = auth.tokens?.accessToken, !token.isEmpty else {
            return AccountSnapshot(
                accountID: account.id,
                provider: .openai,
                accountLabel: account.email ?? account.label,
                planLabel: "OpenAI",
                windows: [],
                resetCreditsAvailable: nil,
                fetchedAt: Date(),
                errorMessage: "Sign in with Codex CLI (`codex login`) for this account, then refresh."
            )
        }
        return await fetchWithToken(account: account, token: token, chatgptAccountId: auth.tokens?.accountId ?? accountIdHint)
    }

    static func fetchFromOpenCodex(account: ProviderAccount, filePath: String, entryName: String) async -> AccountSnapshot {
        let url = URL(fileURLWithPath: filePath)
        guard let data = try? Data(contentsOf: url),
              let map = try? JSONDecoder().decode([String: OpenCodexEntry].self, from: data),
              let entry = map[entryName],
              entry.deletedAt == nil,
              let token = entry.credential?.accessToken, !token.isEmpty else {
            return AccountSnapshot(
                accountID: account.id,
                provider: .openai,
                accountLabel: account.email ?? account.label,
                planLabel: "OpenAI",
                windows: [],
                resetCreditsAvailable: nil,
                fetchedAt: Date(),
                errorMessage: "OpenCodex credential for \(entryName) is unavailable."
            )
        }
        return await fetchWithToken(account: account, token: token, chatgptAccountId: entry.credential?.chatgptAccountId)
    }

    static func fetchWithToken(
        account: ProviderAccount,
        token: String,
        chatgptAccountId: String?,
        session: URLSession = .shared,
        now: Date = Date()
    ) async -> AccountSnapshot {
        do {
            var request = URLRequest(url: URL(string: "https://chatgpt.com/backend-api/wham/usage")!)
            request.httpMethod = "GET"
            request.timeoutInterval = 12
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let chatgptAccountId, !chatgptAccountId.isEmpty {
                request.setValue(chatgptAccountId, forHTTPHeaderField: "ChatGPT-Account-Id")
            }
            request.setValue("codex-cli", forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return AccountSnapshot(
                    accountID: account.id,
                    provider: .openai,
                    accountLabel: account.email ?? account.label,
                    planLabel: "OpenAI",
                    windows: [],
                    resetCreditsAvailable: nil,
                    fetchedAt: now,
                    errorMessage: "Invalid HTTP response.",
                    isTransientError: true
                )
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return AccountSnapshot(
                    accountID: account.id,
                    provider: .openai,
                    accountLabel: account.email ?? account.label,
                    planLabel: "OpenAI",
                    windows: [],
                    resetCreditsAvailable: nil,
                    fetchedAt: now,
                    errorMessage: "OpenAI session expired. Re-authenticate this account.",
                    isTransientError: false
                )
            }
            if http.statusCode == 429 {
                let retryDate = RateLimitParser.parseRetryAfter(from: http, now: now) ?? now.addingTimeInterval(120)
                return AccountSnapshot(
                    accountID: account.id,
                    provider: .openai,
                    accountLabel: account.email ?? account.label,
                    planLabel: "OpenAI",
                    windows: [],
                    resetCreditsAvailable: nil,
                    fetchedAt: now,
                    errorMessage: "Rate limited by OpenAI (HTTP 429).",
                    isTransientError: true,
                    retryAfter: retryDate
                )
            }
            guard (200..<300).contains(http.statusCode) else {
                return AccountSnapshot(
                    accountID: account.id,
                    provider: .openai,
                    accountLabel: account.email ?? account.label,
                    planLabel: "OpenAI",
                    windows: [],
                    resetCreditsAvailable: nil,
                    fetchedAt: now,
                    errorMessage: "OpenAI API returned HTTP \(http.statusCode).",
                    isTransientError: http.statusCode >= 500
                )
            }

            return try parseUsageJSON(data, account: account, now: now)
        } catch {
            return AccountSnapshot(
                accountID: account.id,
                provider: .openai,
                accountLabel: account.email ?? account.label,
                planLabel: "OpenAI",
                windows: [],
                resetCreditsAvailable: nil,
                fetchedAt: now,
                errorMessage: error.localizedDescription,
                isTransientError: error is URLError
            )
        }
    }

    static func parseUsageJSON(
        _ data: Data,
        account: ProviderAccount,
        now: Date = Date()
    ) throws -> AccountSnapshot {
        let decoded = try JSONDecoder().decode(WhamUsageResponse.self, from: data)
        var windows: [QuotaWindow] = []

        let rawWindows = [
            ("primary", decoded.rateLimit?.primaryWindow),
            ("secondary", decoded.rateLimit?.secondaryWindow)
        ]

        for (slot, maybeWin) in rawWindows {
            guard let win = maybeWin, let used = win.usedPercent else { continue }
            let duration = win.limitWindowSeconds
            let kind: QuotaWindowKind
            let title: String
            let subtitle: String?
            let badge: String?

            if let duration, duration <= 21600 {
                kind = .fiveHour
                title = "Session Usage"
                let hours = max(1, Int((duration / 3600).rounded()))
                subtitle = "\(hours)-hour rolling window"
                badge = nil
            } else if let duration, duration >= 500000 {
                kind = .weekly
                title = "All models"
                subtitle = nil
                badge = "Weekly"
            } else {
                kind = .other
                title = "Usage Limit"
                subtitle = nil
                badge = nil
            }

            let resetDate: Date?
            if let resetAt = win.resetAt, resetAt > 0 {
                resetDate = Date(timeIntervalSince1970: resetAt)
            } else if let resetAfter = win.resetAfterSeconds, resetAfter > 0 {
                resetDate = now.addingTimeInterval(resetAfter)
            } else {
                resetDate = nil
            }

            windows.append(QuotaWindow(
                id: "\(account.id)-\(slot)-\(kind.rawValue)",
                title: title,
                subtitle: subtitle,
                badge: badge,
                windowKind: kind,
                windowDurationSeconds: duration,
                remainingFraction: max(0, min(1, (100.0 - used) / 100.0)),
                resetDate: resetDate,
                isSecondaryPool: false
            ))
        }

        windows.sort { $0.windowKind.sortOrder < $1.windowKind.sortOrder }

        let credits = decoded.resetCredits?.availableCount

        return AccountSnapshot(
            accountID: account.id,
            provider: .openai,
            accountLabel: decoded.email ?? account.email ?? account.label,
            planLabel: formatPlanType(decoded.planType),
            windows: windows,
            resetCreditsAvailable: (credits ?? 0) > 0 ? credits : nil,
            fetchedAt: now,
            errorMessage: windows.isEmpty ? "No usage windows returned." : nil
        )
    }

    static func formatPlanType(_ raw: String?) -> String {
        guard let raw = raw?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return "OpenAI"
        }
        switch raw {
        case "prolite": return "Pro Lite"
        case "self_serve_business_prolite": return "Business Pro Lite"
        case "pro": return "ChatGPT Pro"
        case "plus": return "ChatGPT Plus"
        case "team": return "ChatGPT Team"
        case "enterprise": return "ChatGPT Enterprise"
        default: return raw.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

// MARK: - Antigravity / Gemini Fetcher

enum AntigravityFetcher {
    private struct AgyUsageResponse: Decodable {
        struct Command: Decodable {
            struct DataPayload: Decodable {
                struct Group: Decodable {
                    struct Bucket: Decodable {
                        let id: String
                        let name: String?
                        let description: String?
                        let window: String?
                        let remainingFraction: Double?
                        let resetTime: String?

                        enum CodingKeys: String, CodingKey {
                            case id
                            case name
                            case description
                            case window
                            case remainingFraction = "remaining_fraction"
                            case resetTime = "reset_time"
                        }
                    }

                    let name: String?
                    let description: String?
                    let buckets: [Bucket]?
                }

                let groups: [Group]
            }

            let name: String
            let data: DataPayload?
        }

        let status: String
        let command: Command?
    }

    static func resolveAgyBinary(customPath: String) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let trimmed = customPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let extra = trimmed.isEmpty ? [] : [(trimmed as NSString).expandingTildeInPath]
        return AccountDiscovery.resolveBinary(named: "agy", extra: extra + [
            "\(home)/.local/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            "\(home)/.homebrew/bin/agy"
        ])
    }

    static func fetch(
        account: ProviderAccount,
        profileOrHomeDir: String?,
        customAgyPath: String
    ) async -> AccountSnapshot {
        let now = Date()
        let fm = FileManager.default
        var tempHomeToCleanup: URL?
        defer {
            if let tempHomeToCleanup {
                try? fm.removeItem(at: tempHomeToCleanup)
            }
        }

        do {
            guard let agyPath = resolveAgyBinary(customPath: customAgyPath) else {
                throw NSError(
                    domain: "AntigravityFetcher",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "Could not find `agy` CLI. Set its path in Settings."]
                )
            }

            var env = ProcessInfo.processInfo.environment
            env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
            let home = fm.homeDirectoryForCurrentUser.path
            let extraPaths = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
            let currentPath = env["PATH"] ?? ""
            env["PATH"] = (extraPaths + [currentPath]).filter { !$0.isEmpty }.joined(separator: ":")

            if let profileOrHomeDir {
                let expanded = (profileOrHomeDir as NSString).expandingTildeInPath
                let baseURL = URL(fileURLWithPath: expanded)
                let cliToken = baseURL.appendingPathComponent(".gemini/antigravity-cli/antigravity-oauth-token")
                let acpToken = baseURL.appendingPathComponent("antigravity-acp/antigravity-oauth-token")
                let directToken = baseURL.appendingPathComponent("antigravity-oauth-token")

                if fm.fileExists(atPath: cliToken.path) {
                    env["HOME"] = expanded
                    env["AGY_CLI_FORCE_FILE_TOKEN_STORAGE"] = "1"
                } else if let sourceToken = [acpToken, directToken].first(where: { fm.fileExists(atPath: $0.path) }) {
                    let tempHome = fm.temporaryDirectory.appendingPathComponent("aiusage-agy-\(UUID().uuidString)", isDirectory: true)
                    let targetDir = tempHome.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
                    let targetToken = targetDir.appendingPathComponent("antigravity-oauth-token")
                    try fm.createDirectory(at: targetDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    try fm.copyItem(at: sourceToken, to: targetToken)
                    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetToken.path)
                    tempHomeToCleanup = tempHome
                    env["HOME"] = tempHome.path
                    env["AGY_CLI_FORCE_FILE_TOKEN_STORAGE"] = "1"
                } else {
                    throw NSError(
                        domain: "AntigravityFetcher",
                        code: -2,
                        userInfo: [NSLocalizedDescriptionKey: "Finish signing in with Google for this Antigravity profile, then refresh."]
                    )
                }
            }

            let output = try await ProcessRunner.run(
                executable: agyPath,
                arguments: ["usage", "--json"],
                environment: env,
                timeoutSeconds: 15
            )

            guard output.exitCode == 0 else {
                let errText = String(decoding: output.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let msg = errText.localizedCaseInsensitiveContains("sign in")
                    ? "Sign in with Google (`agy`) to view Antigravity limits."
                    : (errText.isEmpty ? "agy usage exited with code \(output.exitCode)." : errText)
                throw NSError(domain: "AntigravityFetcher", code: Int(output.exitCode), userInfo: [NSLocalizedDescriptionKey: msg])
            }

            return try parseUsageJSON(output.stdout, account: account, now: now)
        } catch {
            let nsErr = error as NSError
            let isSignInError = error.localizedDescription.localizedCaseInsensitiveContains("sign in") || nsErr.code == -2
            return AccountSnapshot(
                accountID: account.id,
                provider: .antigravity,
                accountLabel: account.email ?? account.label,
                planLabel: "Google Antigravity",
                windows: [],
                resetCreditsAvailable: nil,
                fetchedAt: now,
                errorMessage: error.localizedDescription,
                isTransientError: !isSignInError
            )
        }
    }

    static func parseUsageJSON(
        _ data: Data,
        account: ProviderAccount,
        now: Date = Date()
    ) throws -> AccountSnapshot {
        let decoded = try JSONDecoder().decode(AgyUsageResponse.self, from: data)
        guard decoded.status.uppercased() == "SUCCESS", let groups = decoded.command?.data?.groups else {
            throw NSError(domain: "AntigravityFetcher", code: -3, userInfo: [NSLocalizedDescriptionKey: "Antigravity returned status \(decoded.status)."])
        }

        var primary: [QuotaWindow] = []
        var secondary: [QuotaWindow] = []

        for (index, group) in groups.enumerated() {
            let groupName = group.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Antigravity"
            let isGeminiGroup = groupName.localizedCaseInsensitiveContains("gemini") || index == 0
            let shortGroupName = groupName.localizedCaseInsensitiveContains("claude") ? "Claude & GPT" : groupName

            let parsedBuckets: [QuotaWindow] = (group.buckets ?? []).compactMap { bucket in
                guard let remaining = bucket.remainingFraction, remaining.isFinite else { return nil }
                let kind: QuotaWindowKind
                switch bucket.window?.lowercased() {
                case "5h": kind = .fiveHour
                case "weekly": kind = .weekly
                default: kind = .other
                }

                let title: String
                let subtitle: String?
                let badge: String?

                if isGeminiGroup {
                    switch kind {
                    case .fiveHour:
                        title = "Session Usage"
                        subtitle = "5-hour rolling window"
                        badge = nil
                    case .weekly:
                        title = "Gemini Models"
                        subtitle = nil
                        badge = "Weekly"
                    case .other:
                        title = bucket.name ?? groupName
                        subtitle = nil
                        badge = nil
                    }
                } else {
                    title = shortGroupName
                    subtitle = nil
                    badge = kind == .fiveHour ? "5-hour" : (kind == .weekly ? "Weekly" : nil)
                }

                return QuotaWindow(
                    id: "\(account.id)-\(bucket.id)",
                    title: title,
                    subtitle: subtitle,
                    badge: badge,
                    windowKind: kind,
                    windowDurationSeconds: kind.defaultDurationSeconds,
                    remainingFraction: max(0, min(1, remaining)),
                    resetDate: ISO8601DateParser.parse(bucket.resetTime),
                    isSecondaryPool: !isGeminiGroup
                )
            }.sorted { $0.windowKind.sortOrder < $1.windowKind.sortOrder }

            if isGeminiGroup {
                primary.append(contentsOf: parsedBuckets)
            } else {
                secondary.append(contentsOf: parsedBuckets)
            }
        }

        let windows = primary + secondary

        return AccountSnapshot(
            accountID: account.id,
            provider: .antigravity,
            accountLabel: account.email ?? account.label,
            planLabel: "Google Antigravity",
            windows: windows,
            resetCreditsAvailable: nil,
            fetchedAt: now,
            errorMessage: windows.isEmpty ? "No quota buckets returned." : nil
        )
    }
}

// MARK: - Rate-Limit Header Parser & Non-Secret Snapshot Disk Cache

enum RateLimitParser {
    private static let httpDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()

    static func parseRetryAfter(from response: HTTPURLResponse, now: Date = Date()) -> Date? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        if let seconds = Double(raw), seconds.isFinite, seconds > 0 {
            return now.addingTimeInterval(min(seconds, 3600))
        }
        if let date = httpDateFormatter.date(from: raw), date > now {
            return date
        }
        return nil
    }
}

enum SnapshotDiskCache {
    private static let maxAgeSeconds: TimeInterval = 24 * 3600

    static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/AIUsage/snapshots.json")
    }

    static func load(from url: URL = defaultURL, now: Date = Date()) -> [String: AccountSnapshot] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: AccountSnapshot].self, from: data) else {
            return [:]
        }
        var valid: [String: AccountSnapshot] = [:]
        for (id, snap) in decoded {
            guard !snap.windows.isEmpty,
                  now.timeIntervalSince(snap.fetchedAt) <= maxAgeSeconds else {
                continue
            }
            valid[id] = AccountSnapshot(
                accountID: snap.accountID,
                provider: snap.provider,
                accountLabel: snap.accountLabel,
                planLabel: snap.planLabel,
                windows: snap.windows,
                resetCreditsAvailable: snap.resetCreditsAvailable,
                fetchedAt: snap.fetchedAt,
                errorMessage: nil
            )
        }
        return valid
    }

    static func save(_ snapshots: [String: AccountSnapshot], to url: URL = defaultURL) {
        var merged = load(from: url)
        for (id, snap) in snapshots {
            guard !snap.windows.isEmpty else { continue }
            merged[id] = AccountSnapshot(
                accountID: snap.accountID,
                provider: snap.provider,
                accountLabel: snap.accountLabel,
                planLabel: snap.planLabel,
                windows: snap.windows,
                resetCreditsAvailable: snap.resetCreditsAvailable,
                fetchedAt: snap.fetchedAt,
                errorMessage: nil
            )
        }
        guard !merged.isEmpty else { return }
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(merged)
            try data.write(to: url, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            // Best-effort cache; ignore disk write errors.
        }
    }
}
