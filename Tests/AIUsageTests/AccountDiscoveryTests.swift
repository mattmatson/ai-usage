import XCTest
@testable import AIUsageCore

final class AccountDiscoveryTests: XCTestCase {
    private var tempHome: URL!

    override func setUpWithError() throws {
        tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("aiusage-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempHome {
            try? FileManager.default.removeItem(at: tempHome)
        }
    }

    func testOpenAIDiscoveryDeduplicatesByAccountIDAndRanksByFreshness() throws {
        let fm = FileManager.default

        // 1. Default ~/.codex/auth.json for Personal account (fresher exp = 2_000_000_000)
        let personalJWT = makeFakeJWT(email: "alex@example.com", accountId: "acct-personal", exp: 2_000_000_000)
        let defaultAuthURL = tempHome.appendingPathComponent(".codex/auth.json")
        try writeJSON([
            "tokens": [
                "access_token": personalJWT,
                "account_id": "acct-personal"
            ],
            "last_refresh": "2026-12-10T10:00:00Z"
        ], to: defaultAuthURL)

        // 2. CodexBar managed homes: stale copy of Personal + fresher copy of Work
        let stalePersonalJWT = makeFakeJWT(email: "alex@example.com", accountId: "acct-personal", exp: 1_900_000_000)
        let stalePersonalHome = tempHome.appendingPathComponent("Library/Application Support/CodexBar/managed-codex-homes/personal")
        try writeJSON([
            "tokens": [
                "access_token": stalePersonalJWT,
                "account_id": "acct-personal"
            ]
        ], to: stalePersonalHome.appendingPathComponent("auth.json"))

        let workManagedJWT = makeFakeJWT(email: "alex@acme.dev", accountId: "acct-work", exp: 1_950_000_000)
        let workHome = tempHome.appendingPathComponent("Library/Application Support/CodexBar/managed-codex-homes/work")
        try writeJSON([
            "tokens": [
                "access_token": workManagedJWT,
                "account_id": "acct-work"
            ]
        ], to: workHome.appendingPathComponent("auth.json"))

        try writeJSON([
            "accounts": [
                [
                    "id": "id-personal",
                    "email": "alex@example.com",
                    "managedHomePath": stalePersonalHome.path,
                    "providerAccountID": "acct-personal",
                    "workspaceLabel": "Personal"
                ],
                [
                    "id": "id-work",
                    "email": "alex@acme.dev",
                    "managedHomePath": workHome.path,
                    "providerAccountID": "acct-work",
                    "workspaceLabel": "Acme"
                ]
            ]
        ], to: tempHome.appendingPathComponent("Library/Application Support/CodexBar/managed-codex-accounts.json"))

        // 3. OpenCodex codex-accounts.json: even fresher Work token + a deleted account that must be ignored
        let workOpenCodexJWT = makeFakeJWT(email: "alex@acme.dev", accountId: "acct-work", exp: 2_100_000_000)
        let openCodexURL = tempHome.appendingPathComponent(".opencodex/codex-accounts.json")
        try writeJSON([
            "Acme": [
                "credential": [
                    "accessToken": workOpenCodexJWT,
                    "expiresAt": 2_100_000_000_000,
                    "chatgptAccountId": "acct-work"
                ]
            ],
            "OldDeleted": [
                "credential": [
                    "accessToken": makeFakeJWT(email: "old@example.com", accountId: "acct-old", exp: 2_200_000_000),
                    "chatgptAccountId": "acct-old"
                ],
                "deletedAt": 1_793_000_000_000
            ]
        ], to: openCodexURL)

        let discovered = AccountDiscovery.discoverAll(customAccounts: [], homeDirectory: tempHome)
        let openai = discovered[.openai] ?? []

        // Should yield exactly 2 deduplicated accounts (OldDeleted ignored)
        XCTAssertEqual(openai.count, 2)

        // Default ~/.codex account sorted first
        XCTAssertEqual(openai[0].id, "openai:acct-personal")
        XCTAssertEqual(openai[0].chipLabel, "Personal")
        XCTAssertEqual(openai[0].email, "alex@example.com")
        if case .codexAuthFile(let path, _) = openai[0].primarySource {
            XCTAssertEqual(path, defaultAuthURL.standardizedFileURL.path)
        } else {
            XCTFail("Expected ~/.codex/auth.json to win freshness ranking for Personal")
        }
        XCTAssertEqual(openai[0].fallbackSources.count, 1)

        // Work account should pick fresher OpenCodex entry first and keep CodexBar managed file as fallback
        XCTAssertEqual(openai[1].id, "openai:acct-work")
        XCTAssertEqual(openai[1].chipLabel, "Acme")
        XCTAssertEqual(openai[1].email, "alex@acme.dev")
        if case .openCodexEntry(_, let entryName) = openai[1].primarySource {
            XCTAssertEqual(entryName, "Acme")
        } else {
            XCTFail("Expected fresher OpenCodex entry to be primary for Acme")
        }
        XCTAssertEqual(openai[1].fallbackSources.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: workHome.appendingPathComponent("auth.json").path))
    }

    func testClaudeDiscoveryFindsDefaultSiblingProfilesAndCustomAccounts() throws {
        try writeJSON([
            "oauthAccount": ["emailAddress": "alex@example.com"]
        ], to: tempHome.appendingPathComponent(".claude.json"))

        let workDir = tempHome.appendingPathComponent(".claude-work")
        try writeJSON([
            "oauthAccount": ["emailAddress": "alex@acme.dev"]
        ], to: workDir.appendingPathComponent(".claude.json"))

        let custom = CustomAccountRecord(
            id: "custom:claude:lab",
            provider: .claude,
            label: "Lab",
            source: .claudeConfigDir(path: tempHome.appendingPathComponent("custom-claude").path),
            isAppManagedProfile: true
        )

        let claude = AccountDiscovery.discoverAll(customAccounts: [custom], homeDirectory: tempHome)[.claude] ?? []

        XCTAssertEqual(claude.count, 3)
        XCTAssertEqual(claude[0].id, "claude:default")
        XCTAssertEqual(claude[0].email, "alex@example.com")
        XCTAssertEqual(claude[1].chipLabel, "Work")
        XCTAssertEqual(claude[1].email, "alex@acme.dev")
        XCTAssertEqual(claude[2].id, "custom:claude:lab")
        XCTAssertTrue(claude[2].isCustom)
    }

    func testAntigravityDiscoveryOnlyIncludesT3ProfilesWithOAuthTokenFile() throws {
        let profileWithToken = tempHome.appendingPathComponent(".t3/userdata/providers/antigravity/prof-a")
        let tokenURL = profileWithToken.appendingPathComponent("antigravity-acp/antigravity-oauth-token")
        try FileManager.default.createDirectory(at: tokenURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: tokenURL)

        let profileWithoutToken = tempHome.appendingPathComponent(".t3/userdata/providers/antigravity/prof-b/antigravity-acp")
        try FileManager.default.createDirectory(at: profileWithoutToken, withIntermediateDirectories: true)

        let antigravity = AccountDiscovery.discoverAll(customAccounts: [], homeDirectory: tempHome)[.antigravity] ?? []

        XCTAssertEqual(antigravity.count, 2)
        XCTAssertEqual(antigravity[0].id, "antigravity:default")
        if case .antigravityHomeDir(let path) = antigravity[1].primarySource {
            XCTAssertEqual(path, profileWithToken.standardizedFileURL.path)
        } else {
            XCTFail("Expected isolated T3 profile with token file to be discovered")
        }
    }

    // MARK: - Helpers

    private func writeJSON(_ object: Any, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted])
        try data.write(to: url)
    }

    private func makeFakeJWT(email: String, accountId: String, exp: TimeInterval) -> String {
        let header = base64URL(Data("{\"alg\":\"none\",\"typ\":\"JWT\"}".utf8))
        let payloadObj: [String: Any] = [
            "exp": exp,
            "https://api.openai.com/profile": ["email": email],
            "https://api.openai.com/auth": ["chatgpt_account_id": accountId]
        ]
        let payloadData = try! JSONSerialization.data(withJSONObject: payloadObj)
        let payload = base64URL(payloadData)
        return "\(header).\(payload).sig"
    }

    private func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
