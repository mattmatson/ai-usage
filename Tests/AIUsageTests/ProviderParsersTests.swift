import XCTest
@testable import AIUsageCore

final class ProviderParsersTests: XCTestCase {
    private let fixedNow = ISO8601DateParser.parse("2026-12-12T12:00:00Z")!

    func testClaudeUsageJSONParsingWithScopedLimit() throws {
        let json = """
        {
          "five_hour": {
            "utilization": 10.0,
            "utilization_precise": 9.4,
            "resets_at": "2026-12-12T15:30:00.123456+00:00"
          },
          "seven_day": {
            "utilization": 14.0,
            "utilization_precise": 13.6,
            "resets_at": "2026-12-16T11:00:00+00:00"
          },
          "limits": [
            {
              "kind": "session",
              "percent": 10,
              "resets_at": "2026-12-12T15:30:00+00:00",
              "scope": null
            },
            {
              "kind": "weekly_scoped",
              "percent": 2,
              "percent_precise": 1.2,
              "resets_at": "2026-12-16T11:00:00+00:00",
              "scope": { "model": { "display_name": "Fable" } }
            }
          ]
        }
        """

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

        let snap = try ClaudeFetcher.parseUsageJSON(
            Data(json.utf8),
            account: account,
            accountEmail: "alex@example.com",
            subscriptionType: "max",
            now: fixedNow
        )

        XCTAssertTrue(snap.isOperational)
        XCTAssertEqual(snap.planLabel, "Claude Max")
        XCTAssertEqual(snap.accountLabel, "alex@example.com")
        XCTAssertEqual(snap.primaryWindows.count, 2)
        XCTAssertEqual(snap.secondaryWindows.count, 1)

        XCTAssertEqual(snap.primaryWindows[0].windowKind, .fiveHour)
        XCTAssertEqual(snap.primaryWindows[0].remainingFraction, 0.906, accuracy: 0.001)
        XCTAssertEqual(snap.primaryWindows[0].remainingPercent, 91)

        XCTAssertEqual(snap.primaryWindows[1].windowKind, .weekly)
        XCTAssertEqual(snap.primaryWindows[1].badge, "Weekly")
        XCTAssertEqual(snap.primaryWindows[1].remainingFraction, 0.864, accuracy: 0.001)

        XCTAssertEqual(snap.secondaryWindows[0].title, "Fable")
        XCTAssertEqual(snap.secondaryWindows[0].remainingPercent, 99)
    }

    func testClaudeCLIStreamOutputParsing() throws {
        let ndjson = """
        {"type":"control_response","response":{"subtype":"success","request_id":"1","response":{"commands":[]}}}
        {"type":"control_response","response":{"subtype":"success","request_id":"2","response":{"subscription_type":"max","rate_limits_available":true,"rate_limits":{"five_hour":{"utilization":0,"utilization_precise":0,"resets_at":null},"seven_day":{"utilization":35,"utilization_precise":34.7,"resets_at":"2026-12-15T11:00:00.399830+00:00"},"limits":[{"kind":"weekly_scoped","percent":6,"percent_precise":5.7,"resets_at":"2026-12-15T11:00:00.400002+00:00","scope":{"model":{"display_name":"Fable"}}}],"model_scoped":[{"display_name":"Fable","utilization":6,"utilization_precise":5.7,"resets_at":"2026-12-15T11:00:00.400002+00:00"}]}}}}
        """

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

        let snap = try XCTUnwrap(ClaudeFetcher.parseCLIStreamOutput(
            Data(ndjson.utf8),
            account: account,
            accountEmail: "alex@example.com",
            now: fixedNow
        ))

        XCTAssertTrue(snap.isOperational)
        XCTAssertEqual(snap.planLabel, "Claude Max")
        XCTAssertEqual(snap.primaryWindows.count, 2)
        XCTAssertEqual(snap.primaryWindows[0].remainingPercent, 100)
        XCTAssertEqual(snap.primaryWindows[1].remainingPercent, 65)
        // Duplicate Fable entry across `limits` and `model_scoped` is deduplicated
        XCTAssertEqual(snap.secondaryWindows.count, 1)
        XCTAssertEqual(snap.secondaryWindows[0].title, "Fable")
        XCTAssertEqual(snap.secondaryWindows[0].remainingPercent, 94)
    }

    func testOpenAIUsageJSONParsingSortsFiveHourBeforeWeeklyAndParsesCredits() throws {
        let json = """
        {
          "email": "alex@acme.dev",
          "plan_type": "self_serve_business_prolite",
          "rate_limit": {
            "primary_window": {
              "used_percent": 2,
              "limit_window_seconds": 604800,
              "reset_after_seconds": 480000,
              "reset_at": 1797494400
            },
            "secondary_window": {
              "used_percent": 15,
              "limit_window_seconds": 18000,
              "reset_after_seconds": 7200,
              "reset_at": null
            }
          },
          "rate_limit_reset_credits": {
            "available_count": 2
          }
        }
        """

        let account = ProviderAccount(
            id: "openai:work",
            provider: .openai,
            label: "Work",
            email: nil,
            workspaceLabel: "Work",
            primarySource: .codexAuthFile(path: "/tmp/auth.json", accountIdHint: nil),
            fallbackSources: [],
            isCustom: false
        )

        let snap = try OpenAIFetcher.parseUsageJSON(Data(json.utf8), account: account, now: fixedNow)

        XCTAssertTrue(snap.isOperational)
        XCTAssertEqual(snap.accountLabel, "alex@acme.dev")
        XCTAssertEqual(snap.planLabel, "Business Pro Lite")
        XCTAssertEqual(snap.resetCreditsAvailable, 2)
        XCTAssertEqual(snap.windows.count, 2)

        // 5-hour session window sorted before weekly window
        XCTAssertEqual(snap.windows[0].windowKind, .fiveHour)
        XCTAssertEqual(snap.windows[0].title, "Session Usage")
        XCTAssertEqual(snap.windows[0].remainingPercent, 85)
        XCTAssertEqual(snap.windows[0].resetDate, fixedNow.addingTimeInterval(7200))

        XCTAssertEqual(snap.windows[1].windowKind, .weekly)
        XCTAssertEqual(snap.windows[1].title, "All models")
        XCTAssertEqual(snap.windows[1].badge, "Weekly")
        XCTAssertEqual(snap.windows[1].remainingPercent, 98)
        XCTAssertEqual(snap.windows[1].resetDate, Date(timeIntervalSince1970: 1_797_494_400))
    }

    func testOpenAIPlanTypeFormatting() {
        XCTAssertEqual(OpenAIFetcher.formatPlanType("prolite"), "Pro Lite")
        XCTAssertEqual(OpenAIFetcher.formatPlanType("self_serve_business_prolite"), "Business Pro Lite")
        XCTAssertEqual(OpenAIFetcher.formatPlanType("plus"), "ChatGPT Plus")
        XCTAssertEqual(OpenAIFetcher.formatPlanType("pro"), "ChatGPT Pro")
        XCTAssertEqual(OpenAIFetcher.formatPlanType(nil), "OpenAI")
    }

    func testAntigravityUsageJSONParsingPrimaryAndSecondaryPools() throws {
        let json = """
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Gemini Models",
                  "buckets": [
                    {
                      "id": "gemini-weekly",
                      "name": "Weekly Limit Remaining",
                      "window": "weekly",
                      "remaining_fraction": 0.96,
                      "reset_time": "2026-12-18T14:27:10Z"
                    },
                    {
                      "id": "gemini-5h",
                      "name": "Five Hour Limit Remaining",
                      "window": "5h",
                      "remaining_fraction": 0.88,
                      "reset_time": "2026-12-12T15:27:10Z"
                    }
                  ]
                },
                {
                  "name": "Claude and GPT models",
                  "buckets": [
                    { "id": "3p-weekly", "window": "weekly", "remaining_fraction": 1.0 },
                    { "id": "3p-5h", "window": "5h", "remaining_fraction": 1.0 }
                  ]
                }
              ]
            }
          }
        }
        """

        let account = ProviderAccount(
            id: "antigravity:default",
            provider: .antigravity,
            label: "Default",
            email: "alex@example.com",
            workspaceLabel: nil,
            primarySource: .antigravityDefault,
            fallbackSources: [],
            isCustom: false
        )

        let snap = try AntigravityFetcher.parseUsageJSON(Data(json.utf8), account: account, now: fixedNow)

        XCTAssertTrue(snap.isOperational)
        XCTAssertEqual(snap.primaryWindows.count, 2)
        XCTAssertEqual(snap.secondaryWindows.count, 2)

        // Primary Gemini buckets sorted 5h then weekly
        XCTAssertEqual(snap.primaryWindows[0].title, "Session Usage")
        XCTAssertEqual(snap.primaryWindows[0].remainingPercent, 88)
        XCTAssertEqual(snap.primaryWindows[1].title, "Gemini Models")
        XCTAssertEqual(snap.primaryWindows[1].badge, "Weekly")
        XCTAssertEqual(snap.primaryWindows[1].remainingPercent, 96)

        // Secondary pool
        XCTAssertEqual(snap.secondaryWindows[0].title, "Claude & GPT")
        XCTAssertEqual(snap.secondaryWindows[0].badge, "5-hour")
        XCTAssertNil(snap.secondaryWindows[0].resetDate)
        XCTAssertEqual(snap.secondaryWindows[1].badge, "Weekly")
    }

    func testAntigravityNonSuccessStatusThrows() {
        let json = """
        { "status": "ERROR", "command": null }
        """
        let account = ProviderAccount(
            id: "antigravity:default",
            provider: .antigravity,
            label: "Default",
            email: nil,
            workspaceLabel: nil,
            primarySource: .antigravityDefault,
            fallbackSources: [],
            isCustom: false
        )
        XCTAssertThrowsError(try AntigravityFetcher.parseUsageJSON(Data(json.utf8), account: account, now: fixedNow))
    }
}
