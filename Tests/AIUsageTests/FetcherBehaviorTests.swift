import XCTest
@testable import AIUsageCore

final class FetcherBehaviorTests: XCTestCase {
    func testFetchAccountFallsBackWhenPrimarySourceFails() async {
        let primary = AccountSource.codexAuthFile(path: "/tmp/stale.json", accountIdHint: "acct-1")
        let fallback = AccountSource.openCodexEntry(filePath: "/tmp/opencodex.json", entryName: "Work")

        let account = ProviderAccount(
            id: "openai:acct-1",
            provider: .openai,
            label: "Work",
            email: "alex@acme.dev",
            workspaceLabel: "Work",
            primarySource: primary,
            fallbackSources: [fallback],
            isCustom: false
        )

        actor CallRecorder {
            var sources: [AccountSource] = []
            func record(_ source: AccountSource) { sources.append(source) }
        }
        let recorder = CallRecorder()

        let result = await UsageService.fetchAccount(account, customAgyPath: "") { source, acct, _ in
            await recorder.record(source)
            if source == primary {
                return AccountSnapshot(
                    accountID: acct.id,
                    provider: .openai,
                    accountLabel: acct.email,
                    planLabel: "OpenAI",
                    windows: [],
                    resetCreditsAvailable: nil,
                    fetchedAt: Date(),
                    errorMessage: "OpenAI session expired."
                )
            }
            return AccountSnapshot(
                accountID: acct.id,
                provider: .openai,
                accountLabel: acct.email,
                planLabel: "Business Pro Lite",
                windows: [
                    QuotaWindow(
                        id: "ok-weekly",
                        title: "All models",
                        subtitle: nil,
                        badge: "Weekly",
                        windowKind: .weekly,
                        windowDurationSeconds: 7 * 86400,
                        remainingFraction: 0.95,
                        resetDate: nil,
                        isSecondaryPool: false
                    )
                ],
                resetCreditsAvailable: 2,
                fetchedAt: Date(),
                errorMessage: nil
            )
        }

        let called = await recorder.sources
        XCTAssertEqual(called, [primary, fallback])
        XCTAssertTrue(result.isOperational)
        XCTAssertEqual(result.windows.first?.remainingPercent, 95)
    }

    func testClaudeFetcherMapsUnauthorizedToFriendlyMessage() async {
        let session = makeMockSession(statusCode: 401, body: Data("{\"error\":\"unauthorized\"}".utf8))
        let account = ProviderAccount(
            id: "claude:default",
            provider: .claude,
            label: "Default",
            email: "alex@example.com",
            workspaceLabel: nil,
            primarySource: .claudeDefault,
            fallbackSources: [],
            isCustom: false
        )

        let snap = await ClaudeFetcher.fetchWithToken(
            account: account,
            token: "test-token",
            accountEmail: "alex@example.com",
            subscriptionType: "max",
            session: session
        )

        XCTAssertFalse(snap.isOperational)
        XCTAssertTrue(snap.errorMessage?.contains("Session expired") == true)
    }

    func testOpenAIFetcherMapsHTTP500ToErrorMessage() async {
        let session = makeMockSession(statusCode: 500, body: Data())
        let account = ProviderAccount(
            id: "openai:default",
            provider: .openai,
            label: "Default",
            email: "alex@example.com",
            workspaceLabel: nil,
            primarySource: .codexAuthFile(path: "/tmp/auth.json", accountIdHint: nil),
            fallbackSources: [],
            isCustom: false
        )

        let snap = await OpenAIFetcher.fetchWithToken(
            account: account,
            token: "test-token",
            chatgptAccountId: "acct-1",
            session: session
        )

        XCTAssertFalse(snap.isOperational)
        XCTAssertEqual(snap.errorMessage, "OpenAI API returned HTTP 500.")
        XCTAssertTrue(snap.isTransientError)
    }

    func testClaudeFetcherMapsHTTP429WithRetryAfterAsTransient() async {
        let now = ISO8601DateParser.parse("2026-12-14T07:00:00Z")!
        let session = makeMockSession(
            statusCode: 429,
            body: Data("{\"error\":{\"type\":\"rate_limit_error\"}}".utf8),
            headers: ["Retry-After": "180"]
        )
        let account = ProviderAccount(
            id: "claude:default",
            provider: .claude,
            label: "Default",
            email: "alex@example.com",
            workspaceLabel: nil,
            primarySource: .claudeDefault,
            fallbackSources: [],
            isCustom: false
        )

        let snap = await ClaudeFetcher.fetchWithToken(
            account: account,
            token: "test-token",
            accountEmail: "alex@example.com",
            subscriptionType: "max",
            session: session,
            now: now
        )

        XCTAssertFalse(snap.isOperational)
        XCTAssertTrue(snap.isTransientError)
        XCTAssertEqual(snap.retryAfter, now.addingTimeInterval(180))
        XCTAssertTrue(snap.errorMessage?.contains("429") == true)
    }

    func testPreservingPreviousKeepsCachedWindowsOn429ButNotOn401() {
        let now = ISO8601DateParser.parse("2026-12-14T07:00:00Z")!
        let previous = AccountSnapshot(
            accountID: "claude:default",
            provider: .claude,
            accountLabel: "alex@example.com",
            planLabel: "Claude Max",
            windows: [
                QuotaWindow(
                    id: "claude-weekly",
                    title: "All models",
                    subtitle: nil,
                    badge: "Weekly",
                    windowKind: .weekly,
                    windowDurationSeconds: 7 * 86400,
                    remainingFraction: 0.84,
                    resetDate: now.addingTimeInterval(3 * 86400),
                    isSecondaryPool: false
                )
            ],
            resetCreditsAvailable: nil,
            fetchedAt: now.addingTimeInterval(-120),
            errorMessage: nil
        )

        let rateLimited = AccountSnapshot(
            accountID: "claude:default",
            provider: .claude,
            accountLabel: "alex@example.com",
            planLabel: "Claude",
            windows: [],
            resetCreditsAvailable: nil,
            fetchedAt: now,
            errorMessage: "Rate limited by Anthropic (HTTP 429).",
            isTransientError: true,
            retryAfter: now.addingTimeInterval(180)
        )

        let preserved = rateLimited.preservingPrevious(previous)
        XCTAssertTrue(preserved.isOperational)
        XCTAssertEqual(preserved.windows.first?.remainingPercent, 84)
        XCTAssertEqual(preserved.planLabel, "Claude Max")
        XCTAssertEqual(preserved.staleNotice, "Rate limited by Anthropic (HTTP 429).")
        XCTAssertEqual(preserved.retryAfter, now.addingTimeInterval(180))

        let expiredAuth = AccountSnapshot(
            accountID: "claude:default",
            provider: .claude,
            accountLabel: "alex@example.com",
            planLabel: "Claude",
            windows: [],
            resetCreditsAvailable: nil,
            fetchedAt: now,
            errorMessage: "Session expired.",
            isTransientError: false
        )

        let authResult = expiredAuth.preservingPrevious(previous)
        XCTAssertFalse(authResult.isOperational)
        XCTAssertTrue(authResult.windows.isEmpty)
        XCTAssertEqual(authResult.errorMessage, "Session expired.")
    }

    func testRateLimitBackoffEscalatesAndHonorsServerRetryAfter() {
        let now = ISO8601DateParser.parse("2026-12-14T07:00:00Z")!

        XCTAssertEqual(UsageService.rateLimitBackoffSeconds(retryAfterDate: nil, consecutiveCount: 1, now: now), 120)
        XCTAssertEqual(UsageService.rateLimitBackoffSeconds(retryAfterDate: nil, consecutiveCount: 2, now: now), 240)
        XCTAssertEqual(UsageService.rateLimitBackoffSeconds(retryAfterDate: nil, consecutiveCount: 3, now: now), 480)
        XCTAssertEqual(UsageService.rateLimitBackoffSeconds(retryAfterDate: nil, consecutiveCount: 4, now: now), 600)

        let serverHint = now.addingTimeInterval(310)
        XCTAssertEqual(UsageService.rateLimitBackoffSeconds(retryAfterDate: serverHint, consecutiveCount: 1, now: now), 310, accuracy: 0.1)

        // Long server Retry-After (e.g. ~1 hour from Anthropic) must be honored rather than truncated to 15 min
        let longServerHint = now.addingTimeInterval(3524)
        XCTAssertEqual(UsageService.rateLimitBackoffSeconds(retryAfterDate: longServerHint, consecutiveCount: 1, now: now), 3524, accuracy: 0.1)
    }

    func testSnapshotDiskCachePersistsOperationalSnapshotsAndSkipsExpiredOrError() throws {
        let tmpFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("aiusage-cache-test-\(UUID().uuidString)/snapshots.json")
        defer { try? FileManager.default.removeItem(at: tmpFile.deletingLastPathComponent()) }

        let now = ISO8601DateParser.parse("2026-12-14T07:00:00Z")!
        let fresh = AccountSnapshot(
            accountID: "claude:default",
            provider: .claude,
            accountLabel: "alex@example.com",
            planLabel: "Claude Max",
            windows: [
                QuotaWindow(
                    id: "w1",
                    title: "All models",
                    subtitle: nil,
                    badge: "Weekly",
                    windowKind: .weekly,
                    windowDurationSeconds: 7 * 86400,
                    remainingFraction: 0.85,
                    resetDate: nil,
                    isSecondaryPool: false
                )
            ],
            resetCreditsAvailable: nil,
            fetchedAt: now.addingTimeInterval(-300),
            errorMessage: nil
        )
        let expired = AccountSnapshot(
            accountID: "openai:old",
            provider: .openai,
            accountLabel: "old@example.com",
            planLabel: "Pro",
            windows: fresh.windows,
            resetCreditsAvailable: nil,
            fetchedAt: now.addingTimeInterval(-25 * 3600),
            errorMessage: nil
        )
        let broken = AccountSnapshot(
            accountID: "antigravity:err",
            provider: .antigravity,
            accountLabel: nil,
            planLabel: "Google Antigravity",
            windows: [],
            resetCreditsAvailable: nil,
            fetchedAt: now,
            errorMessage: "Failed"
        )

        SnapshotDiskCache.save([
            fresh.accountID: fresh,
            expired.accountID: expired,
            broken.accountID: broken
        ], to: tmpFile)

        let loaded = SnapshotDiskCache.load(from: tmpFile, now: now)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded["claude:default"]?.windows.first?.remainingPercent, 85)
        XCTAssertNil(loaded["openai:old"])
        XCTAssertNil(loaded["antigravity:err"])

        // Saving a later batch where Claude is errored must NOT delete Claude's previously cached snapshot on disk
        let openaiFresh = AccountSnapshot(
            accountID: "openai:fresh",
            provider: .openai,
            accountLabel: "alex@example.com",
            planLabel: "Pro Lite",
            windows: fresh.windows,
            resetCreditsAvailable: nil,
            fetchedAt: now,
            errorMessage: nil
        )
        let claudeErrored = AccountSnapshot(
            accountID: "claude:default",
            provider: .claude,
            accountLabel: "alex@example.com",
            planLabel: "Claude",
            windows: [],
            resetCreditsAvailable: nil,
            fetchedAt: now,
            errorMessage: "HTTP 429"
        )
        SnapshotDiskCache.save([
            "openai:fresh": openaiFresh,
            "claude:default": claudeErrored
        ], to: tmpFile)

        let merged = SnapshotDiskCache.load(from: tmpFile, now: now)
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged["claude:default"]?.windows.first?.remainingPercent, 85)
        XCTAssertEqual(merged["openai:fresh"]?.windows.first?.remainingPercent, 85)
    }

    private func makeMockSession(
        statusCode: Int,
        body: Data,
        headers: [String: String] = [:]
    ) -> URLSession {
        MockURLProtocol.handler = { request in
            var allHeaders = ["Content-Type": "application/json"]
            for (k, v) in headers { allHeaders[k] = v }
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: statusCode,
                httpVersion: nil,
                headerFields: allHeaders
            )!
            return (response, body)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }
}

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
