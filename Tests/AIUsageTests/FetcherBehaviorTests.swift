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
    }

    private func makeMockSession(statusCode: Int, body: Data) -> URLSession {
        MockURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: statusCode,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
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
