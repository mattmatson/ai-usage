import Foundation
import AppKit

public enum AccountDiscovery {
    public static func discoverAll(
        customAccounts: [CustomAccountRecord],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [SubscriptionProvider: [ProviderAccount]] {
        [
            .claude: discoverClaude(
                custom: customAccounts.filter { $0.provider == .claude },
                home: homeDirectory
            ),
            .openai: discoverOpenAI(
                custom: customAccounts.filter { $0.provider == .openai },
                home: homeDirectory
            ),
            .antigravity: discoverAntigravity(
                custom: customAccounts.filter { $0.provider == .antigravity },
                home: homeDirectory
            )
        ]
    }

    // MARK: - Claude Discovery

    private struct ClaudeConfigMetadata: Decodable {
        struct OAuthAccount: Decodable {
            let emailAddress: String?
            let displayName: String?
        }
        let oauthAccount: OAuthAccount?
    }

    static func readClaudeEmail(configJsonURL: URL) -> String? {
        guard let data = try? Data(contentsOf: configJsonURL),
              let cfg = try? JSONDecoder().decode(ClaudeConfigMetadata.self, from: data) else {
            return nil
        }
        return cfg.oauthAccount?.emailAddress ?? cfg.oauthAccount?.displayName
    }

    private static func discoverClaude(custom: [CustomAccountRecord], home: URL) -> [ProviderAccount] {
        let fm = FileManager.default
        var accounts: [ProviderAccount] = []
        var seenPaths: Set<String> = []

        let defaultEmail = readClaudeEmail(configJsonURL: home.appendingPathComponent(".claude.json"))
        accounts.append(ProviderAccount(
            id: "claude:default",
            provider: .claude,
            label: defaultEmail ?? "Default",
            email: defaultEmail,
            workspaceLabel: nil,
            primarySource: .claudeDefault,
            fallbackSources: [],
            isCustom: false
        ))
        seenPaths.insert(home.appendingPathComponent(".claude").standardizedFileURL.path)

        // Auto-discover any sibling ~/.claude-* profile directories
        if let entries = try? fm.contentsOfDirectory(at: home, includingPropertiesForKeys: [.isDirectoryKey]) {
            for url in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = url.lastPathComponent
                guard name.hasPrefix(".claude-"),
                      (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                    continue
                }
                let hasCreds = fm.fileExists(atPath: url.appendingPathComponent(".credentials.json").path)
                let hasCfg = fm.fileExists(atPath: url.appendingPathComponent(".claude.json").path)
                guard hasCreds || hasCfg else { continue }

                let stdPath = url.standardizedFileURL.path
                guard seenPaths.insert(stdPath).inserted else { continue }

                let suffix = String(name.dropFirst(".claude-".count))
                let email = readClaudeEmail(configJsonURL: url.appendingPathComponent(".claude.json"))
                accounts.append(ProviderAccount(
                    id: "claude:dir:\(stdPath)",
                    provider: .claude,
                    label: suffix.isEmpty ? (email ?? name) : suffix,
                    email: email,
                    workspaceLabel: suffix.isEmpty ? nil : suffix.capitalized,
                    primarySource: .claudeConfigDir(path: stdPath),
                    fallbackSources: [],
                    isCustom: false
                ))
            }
        }

        for record in custom {
            let email: String?
            if case .claudeConfigDir(let path) = record.source {
                let dir = URL(fileURLWithPath: path)
                email = readClaudeEmail(configJsonURL: dir.appendingPathComponent(".claude.json"))
            } else {
                email = nil
            }
            accounts.append(ProviderAccount(
                id: record.id,
                provider: .claude,
                label: record.label,
                email: email,
                workspaceLabel: record.label,
                primarySource: record.source,
                fallbackSources: [],
                isCustom: true
            ))
        }

        return accounts
    }

    // MARK: - OpenAI / Codex Discovery

    private struct CodexAuthPreview: Decodable {
        struct Tokens: Decodable {
            let accessToken: String?
            let idToken: String?
            let accountId: String?

            enum CodingKeys: String, CodingKey {
                case accessToken = "access_token"
                case idToken = "id_token"
                case accountId = "account_id"
            }
        }
        let tokens: Tokens?
        let lastRefresh: String?

        enum CodingKeys: String, CodingKey {
            case tokens
            case lastRefresh = "last_refresh"
        }
    }

    private struct CodexBarManagedAccountsFile: Decodable {
        struct Entry: Decodable {
            let id: String
            let email: String?
            let managedHomePath: String?
            let providerAccountID: String?
            let workspaceAccountID: String?
            let workspaceLabel: String?
            let updatedAt: Double?
        }
        let accounts: [Entry]
    }

    private struct CodexBarWorkspacesFile: Decodable {
        let labelsByWorkspaceAccountID: [String: String]?
    }

    private struct OpenCodexAccountEntry: Decodable {
        struct Credential: Decodable {
            let accessToken: String?
            let expiresAt: Double?
            let chatgptAccountId: String?
        }
        let credential: Credential?
        let deletedAt: Double?
        let lastCodexValidatedAt: Double?
    }

    private struct OpenAICandidate {
        let dedupeKey: String
        let source: AccountSource
        let email: String?
        let workspaceLabel: String?
        let freshnessScore: TimeInterval
        let isDefaultHome: Bool
    }

    private static func discoverOpenAI(custom: [CustomAccountRecord], home: URL) -> [ProviderAccount] {
        // Workspace labels dictionary from CodexBar if present (e.g. Personal, Broadwing)
        let workspacesURL = home.appendingPathComponent("Library/Application Support/CodexBar/codex-openai-workspaces.json")
        let workspaceLabels: [String: String] = {
            guard let data = try? Data(contentsOf: workspacesURL),
                  let parsed = try? JSONDecoder().decode(CodexBarWorkspacesFile.self, from: data) else {
                return [:]
            }
            return parsed.labelsByWorkspaceAccountID ?? [:]
        }()

        var candidates: [OpenAICandidate] = []

        // 1. Default ~/.codex/auth.json
        let defaultAuthURL = home.appendingPathComponent(".codex/auth.json")
        if let candidate = inspectCodexAuthFile(
            url: defaultAuthURL,
            emailHint: nil,
            workspaceHint: nil,
            accountIdHint: nil,
            workspaceLabels: workspaceLabels,
            isDefaultHome: true
        ) {
            candidates.append(candidate)
        }

        // 2. CodexBar managed Codex accounts
        let managedFileURL = home.appendingPathComponent("Library/Application Support/CodexBar/managed-codex-accounts.json")
        if let data = try? Data(contentsOf: managedFileURL),
           let managed = try? JSONDecoder().decode(CodexBarManagedAccountsFile.self, from: data) {
            for entry in managed.accounts {
                guard let managedPath = entry.managedHomePath, !managedPath.isEmpty else { continue }
                let authURL = URL(fileURLWithPath: managedPath).appendingPathComponent("auth.json")
                let acctHint = entry.providerAccountID ?? entry.workspaceAccountID
                if let candidate = inspectCodexAuthFile(
                    url: authURL,
                    emailHint: entry.email,
                    workspaceHint: entry.workspaceLabel,
                    accountIdHint: acctHint,
                    workspaceLabels: workspaceLabels,
                    isDefaultHome: false
                ) {
                    candidates.append(candidate)
                }
            }
        }

        // 3. OpenCodex codex-accounts.json (skip deleted entries)
        let openCodexURL = home.appendingPathComponent(".opencodex/codex-accounts.json")
        if let data = try? Data(contentsOf: openCodexURL),
           let map = try? JSONDecoder().decode([String: OpenCodexAccountEntry].self, from: data) {
            for (name, entry) in map.sorted(by: { $0.key < $1.key }) {
                guard entry.deletedAt == nil,
                      let cred = entry.credential,
                      let token = cred.accessToken, !token.isEmpty else {
                    continue
                }
                let claims = decodeJWTMetadata(token)
                let accountId = cred.chatgptAccountId ?? claims.accountId
                let dedupeKey = (accountId?.isEmpty == false) ? "acct:\(accountId!)" : "opencodex:\(name)"
                let wsLabel = accountId.flatMap { workspaceLabels[$0] } ?? name
                let expSec = cred.expiresAt.map { $0 > 10_000_000_000 ? $0 / 1000.0 : $0 } ?? claims.exp ?? 0
                let freshness = max(expSec, (entry.lastCodexValidatedAt ?? 0) / 1000.0)

                candidates.append(OpenAICandidate(
                    dedupeKey: dedupeKey,
                    source: .openCodexEntry(filePath: openCodexURL.path, entryName: name),
                    email: claims.email,
                    workspaceLabel: wsLabel,
                    freshnessScore: freshness,
                    isDefaultHome: false
                ))
            }
        }

        // Deduplicate auto-discovered accounts by account_id, preserving the freshest token first and others as fallback
        var grouped: [String: [OpenAICandidate]] = [:]
        for c in candidates {
            grouped[c.dedupeKey, default: []].append(c)
        }

        var accounts: [(isDefault: Bool, account: ProviderAccount)] = []
        for (key, group) in grouped {
            let sorted = group.sorted { lhs, rhs in
                if lhs.freshnessScore != rhs.freshnessScore {
                    return lhs.freshnessScore > rhs.freshnessScore
                }
                return lhs.isDefaultHome && !rhs.isDefaultHome
            }
            guard let best = sorted.first else { continue }
            let email = sorted.compactMap(\.email).first
            let workspaceLabel = sorted.compactMap(\.workspaceLabel).first { !$0.isEmpty }
            let hasDefault = sorted.contains(where: \.isDefaultHome)
            let displayLabel = email ?? workspaceLabel ?? "Default"
            let fallbacks = Array(sorted.dropFirst().map(\.source))

            let stableID: String
            if key.hasPrefix("acct:") {
                stableID = "openai:\(key.dropFirst("acct:".count))"
            } else {
                stableID = "openai:\(key)"
            }

            accounts.append((
                isDefault: hasDefault,
                account: ProviderAccount(
                    id: stableID,
                    provider: .openai,
                    label: displayLabel,
                    email: email,
                    workspaceLabel: workspaceLabel,
                    primarySource: best.source,
                    fallbackSources: fallbacks,
                    isCustom: false
                )
            ))
        }

        // Sort deterministically: default ~/.codex account first, then alphabetical by chip label
        var result = accounts
            .sorted { lhs, rhs in
                if lhs.isDefault != rhs.isDefault {
                    return lhs.isDefault
                }
                return lhs.account.chipLabel.localizedCaseInsensitiveCompare(rhs.account.chipLabel) == .orderedAscending
            }
            .map(\.account)

        // Ensure at least a placeholder default entry if no local OpenAI login exists yet
        if result.isEmpty && custom.isEmpty {
            result.append(ProviderAccount(
                id: "openai:default",
                provider: .openai,
                label: "Default",
                email: nil,
                workspaceLabel: nil,
                primarySource: .codexAuthFile(path: defaultAuthURL.path, accountIdHint: nil),
                fallbackSources: [],
                isCustom: false
            ))
        }

        // Append user-added custom accounts
        for record in custom {
            let email: String?
            if case .codexAuthFile(let path, _) = record.source {
                email = inspectCodexAuthFile(
                    url: URL(fileURLWithPath: path),
                    emailHint: nil,
                    workspaceHint: record.label,
                    accountIdHint: nil,
                    workspaceLabels: workspaceLabels,
                    isDefaultHome: false
                )?.email
            } else {
                email = nil
            }
            result.append(ProviderAccount(
                id: record.id,
                provider: .openai,
                label: record.label,
                email: email,
                workspaceLabel: record.label,
                primarySource: record.source,
                fallbackSources: [],
                isCustom: true
            ))
        }

        return result
    }

    private static func inspectCodexAuthFile(
        url: URL,
        emailHint: String?,
        workspaceHint: String?,
        accountIdHint: String?,
        workspaceLabels: [String: String],
        isDefaultHome: Bool
    ) -> OpenAICandidate? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let parsed = try? JSONDecoder().decode(CodexAuthPreview.self, from: data),
              let token = parsed.tokens?.accessToken, !token.isEmpty else {
            return nil
        }

        let accessClaims = decodeJWTMetadata(token)
        let idClaims = parsed.tokens?.idToken.map(decodeJWTMetadata)
        let accountId = parsed.tokens?.accountId ?? accountIdHint ?? accessClaims.accountId ?? idClaims?.accountId
        let email = emailHint ?? idClaims?.email ?? accessClaims.email
        let wsLabel = workspaceHint ?? accountId.flatMap { workspaceLabels[$0] }
        let dedupeKey = (accountId?.isEmpty == false) ? "acct:\(accountId!)" : "file:\(url.standardizedFileURL.path)"

        let mtime = (try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let lastRefresh = ISO8601DateParser.parse(parsed.lastRefresh)?.timeIntervalSince1970 ?? 0
        let jwtExp = accessClaims.exp ?? 0
        let freshness = max(jwtExp, max(lastRefresh, mtime))

        return OpenAICandidate(
            dedupeKey: dedupeKey,
            source: .codexAuthFile(path: url.standardizedFileURL.path, accountIdHint: accountId),
            email: email,
            workspaceLabel: wsLabel,
            freshnessScore: freshness,
            isDefaultHome: isDefaultHome
        )
    }

    private struct JWTMetadata {
        let email: String?
        let accountId: String?
        let exp: TimeInterval?
    }

    /// Reads non-secret display metadata (`email`, `chatgpt_account_id`, `exp`) from a JWT payload strictly in memory.
    private static func decodeJWTMetadata(_ jwt: String) -> JWTMetadata {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return JWTMetadata(email: nil, accountId: nil, exp: nil) }
        var base64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: base64),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return JWTMetadata(email: nil, accountId: nil, exp: nil)
        }

        let exp = json["exp"] as? TimeInterval
        let profile = json["https://api.openai.com/profile"] as? [String: Any]
        let auth = json["https://api.openai.com/auth"] as? [String: Any]
        let email = (json["email"] as? String) ?? (profile?["email"] as? String)
        let accountId = auth?["chatgpt_account_id"] as? String
        return JWTMetadata(email: email, accountId: accountId, exp: exp)
    }

    // MARK: - Antigravity Discovery

    private static func discoverAntigravity(custom: [CustomAccountRecord], home: URL) -> [ProviderAccount] {
        let fm = FileManager.default
        var accounts: [ProviderAccount] = []

        accounts.append(ProviderAccount(
            id: "antigravity:default",
            provider: .antigravity,
            label: "Default",
            email: readLatestAntigravityEmail(in: home.appendingPathComponent(".t3/userdata/providers/antigravity")),
            workspaceLabel: nil,
            primarySource: .antigravityDefault,
            fallbackSources: [],
            isCustom: false
        ))

        // Auto-discover isolated T3 Antigravity profiles that hold a dedicated file OAuth token
        let t3Root = home.appendingPathComponent(".t3/userdata/providers/antigravity")
        if let entries = try? fm.contentsOfDirectory(at: t3Root, includingPropertiesForKeys: [.isDirectoryKey]) {
            for (idx, dir) in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).enumerated() {
                let tokenFile = dir.appendingPathComponent("antigravity-acp/antigravity-oauth-token")
                guard fm.fileExists(atPath: tokenFile.path) else { continue }
                let stdPath = dir.standardizedFileURL.path
                let email = readLatestAntigravityEmail(in: dir)
                let label = email ?? "T3 Profile \(idx + 1)"
                accounts.append(ProviderAccount(
                    id: "antigravity:dir:\(stdPath)",
                    provider: .antigravity,
                    label: label,
                    email: email,
                    workspaceLabel: email ?? "Profile \(idx + 1)",
                    primarySource: .antigravityHomeDir(path: stdPath),
                    fallbackSources: [],
                    isCustom: false
                ))
            }
        }

        for record in custom {
            accounts.append(ProviderAccount(
                id: record.id,
                provider: .antigravity,
                label: record.label,
                email: nil,
                workspaceLabel: record.label,
                primarySource: record.source,
                fallbackSources: [],
                isCustom: true
            ))
        }

        return accounts
    }

    private static func readLatestAntigravityEmail(in directory: URL) -> String? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        var logFiles: [(URL, Date)] = []
        while let url = enumerator.nextObject() as? URL {
            let name = url.lastPathComponent
            if (name.hasPrefix("acp-server-") || name.hasPrefix("acp-login-")) && name.hasSuffix(".log") {
                let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                logFiles.append((url, mtime))
            } else if name == "brain" || name == "conversations" || name == "cache" || name == "annotations" {
                enumerator.skipDescendants()
            }
        }

        for (url, _) in logFiles.sorted(by: { $0.1 > $1.1 }).prefix(3) {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n").reversed() {
                if let range = line.range(of: "authenticated successfully as ") {
                    let email = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if email.contains("@") {
                        return email
                    }
                }
            }
        }
        return nil
    }

    // MARK: - Interactive Terminal Login for New Isolated Profiles

    @MainActor
    public static func launchInteractiveSignIn(
        provider: SubscriptionProvider,
        profileDir: URL,
        customAgyPath: String
    ) {
        let escapedDir = shellEscape(profileDir.path)
        let command: String
        switch provider {
        case .claude:
            let bin = resolveBinary(named: "claude", extra: [
                "\(FileManager.default.homeDirectoryForCurrentUser.path)/.local/share/pi-node/current/bin/claude",
                "\(FileManager.default.homeDirectoryForCurrentUser.path)/.local/bin/claude",
                "\(FileManager.default.homeDirectoryForCurrentUser.path)/.homebrew/bin/claude",
                "/opt/homebrew/bin/claude",
                "/usr/local/bin/claude"
            ]) ?? "claude"
            command = "echo 'Sign in to Claude for AI Usage, then return and click Refresh.'; CLAUDE_CONFIG_DIR=\(escapedDir) \(shellEscape(bin))"

        case .openai:
            let bin = resolveBinary(named: "codex", extra: [
                "\(FileManager.default.homeDirectoryForCurrentUser.path)/.homebrew/bin/codex",
                "/opt/homebrew/bin/codex",
                "/usr/local/bin/codex",
                "\(FileManager.default.homeDirectoryForCurrentUser.path)/.local/bin/codex"
            ]) ?? "codex"
            command = "echo 'Sign in to OpenAI/Codex for AI Usage, then return and click Refresh.'; CODEX_HOME=\(escapedDir) \(shellEscape(bin)) login"

        case .antigravity:
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let extra = customAgyPath.isEmpty ? [] : [(customAgyPath as NSString).expandingTildeInPath]
            let bin = resolveBinary(named: "agy", extra: extra + [
                "\(home)/.local/bin/agy",
                "/opt/homebrew/bin/agy",
                "/usr/local/bin/agy",
                "\(home)/.homebrew/bin/agy"
            ]) ?? "agy"
            command = "echo 'Sign in to Google Antigravity for AI Usage, then return and click Refresh.'; HOME=\(escapedDir) AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1 \(shellEscape(bin))"
        }

        let appleScriptEscaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        tell application "Terminal"
            activate
            do script "\(appleScriptEscaped)"
        end tell
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]
        try? proc.run()
    }

    static func resolveBinary(named name: String, extra: [String]) -> String? {
        let fm = FileManager.default
        for path in extra where !path.isEmpty && fm.isExecutableFile(atPath: path) {
            return path
        }
        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for dir in envPath.split(separator: ":") {
                let candidate = "\(dir)/\(name)"
                if fm.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    private static func shellEscape(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}
