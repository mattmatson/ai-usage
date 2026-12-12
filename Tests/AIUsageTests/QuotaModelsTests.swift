import XCTest
@testable import AIUsageCore

final class QuotaModelsTests: XCTestCase {
    func testQuotaWindowClampingAndHealthThresholds() {
        let full = makeWindow(remaining: 1.25)
        XCTAssertEqual(full.clampedFraction, 1.0)
        XCTAssertEqual(full.remainingPercent, 100)
        XCTAssertEqual(full.healthLevel, .healthy)

        let healthyEdge = makeWindow(remaining: 0.41)
        XCTAssertEqual(healthyEdge.healthLevel, .healthy)

        let warningHigh = makeWindow(remaining: 0.40)
        XCTAssertEqual(warningHigh.healthLevel, .warning)

        let warningLow = makeWindow(remaining: 0.16)
        XCTAssertEqual(warningLow.healthLevel, .warning)

        let critical = makeWindow(remaining: 0.15)
        XCTAssertEqual(critical.healthLevel, .critical)

        let negative = makeWindow(remaining: -0.2)
        XCTAssertEqual(negative.clampedFraction, 0.0)
        XCTAssertEqual(negative.remainingPercent, 0)
        XCTAssertEqual(negative.healthLevel, .critical)
    }

    func testExpectedRemainingFractionPaceMath() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // Halfway through a 5-hour window -> 0.5
        let fiveHourHalf = makeWindow(
            kind: .fiveHour,
            duration: 5 * 3600,
            resetDate: now.addingTimeInterval(2.5 * 3600)
        )
        XCTAssertEqual(fiveHourHalf.expectedRemainingFraction(at: now) ?? -1, 0.5, accuracy: 0.0001)

        // Past reset -> 0.0
        let past = makeWindow(
            kind: .fiveHour,
            duration: 5 * 3600,
            resetDate: now.addingTimeInterval(-60)
        )
        XCTAssertEqual(past.expectedRemainingFraction(at: now), 0.0)

        // Greater than duration -> clamped to 1.0
        let beyond = makeWindow(
            kind: .fiveHour,
            duration: 5 * 3600,
            resetDate: now.addingTimeInterval(8 * 3600)
        )
        XCTAssertEqual(beyond.expectedRemainingFraction(at: now), 1.0)

        // Missing reset date -> nil
        let noReset = makeWindow(kind: .weekly, duration: 7 * 86400, resetDate: nil)
        XCTAssertNil(noReset.expectedRemainingFraction(at: now))
    }

    func testFormattedResetTextAndCountdown() {
        let utc = TimeZone(secondsFromGMT: 0)!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = utc

        let now = ISO8601DateParser.parse("2026-12-12T10:00:00Z")!

        let sameDay = makeWindow(resetDate: ISO8601DateParser.parse("2026-12-12T15:30:00Z")!)
        XCTAssertEqual(sameDay.formattedResetText(at: now, calendar: cal, timeZone: utc), "Resets Today 15:30")
        XCTAssertEqual(sameDay.formattedCountdown(at: now), "5h 30m")

        let tomorrow = makeWindow(resetDate: ISO8601DateParser.parse("2026-12-13T08:15:00Z")!)
        XCTAssertEqual(tomorrow.formattedResetText(at: now, calendar: cal, timeZone: utc), "Resets Tomorrow 08:15")
        XCTAssertEqual(tomorrow.formattedCountdown(at: now), "22h 15m")

        let nextWeek = makeWindow(resetDate: ISO8601DateParser.parse("2026-12-18T14:27:00Z")!)
        XCTAssertEqual(nextWeek.formattedResetText(at: now, calendar: cal, timeZone: utc), "Resets Dec 18, 14:27")
        XCTAssertEqual(nextWeek.formattedCountdown(at: now), "6d 4h")

        let soon = makeWindow(resetDate: now.addingTimeInterval(45))
        XCTAssertEqual(soon.formattedCountdown(at: now), "1m")

        let elapsed = makeWindow(resetDate: now.addingTimeInterval(-10))
        XCTAssertEqual(elapsed.formattedResetText(at: now, calendar: cal, timeZone: utc), "Resets soon")
        XCTAssertNil(elapsed.formattedCountdown(at: now))

        let fullNoReset = makeWindow(remaining: 1.0, resetDate: nil)
        XCTAssertEqual(fullNoReset.formattedResetText(at: now, calendar: cal, timeZone: utc), "Full quota available")

        let partialNoReset = makeWindow(remaining: 0.7, resetDate: nil)
        XCTAssertEqual(partialNoReset.formattedResetText(at: now, calendar: cal, timeZone: utc), "Reset time unavailable")
    }

    func testMenuBarWindowSelectionPrefersPrimaryPools() {
        let session = makeWindow(id: "5h", kind: .fiveHour, remaining: 0.85, isSecondary: false)
        let weekly = makeWindow(id: "weekly", kind: .weekly, remaining: 0.70, isSecondary: false)
        let extra = makeWindow(id: "extra", kind: .weekly, remaining: 0.10, isSecondary: true)

        let snap = AccountSnapshot(
            accountID: "acct",
            provider: .claude,
            accountLabel: "alex@example.com",
            planLabel: "Claude Max",
            windows: [session, weekly, extra],
            resetCreditsAvailable: nil,
            fetchedAt: Date(),
            errorMessage: nil
        )

        XCTAssertEqual(snap.menuBarWindow(for: .lowest)?.id, "weekly")
        XCTAssertEqual(snap.menuBarWindow(for: .fiveHour)?.id, "5h")
        XCTAssertEqual(snap.menuBarWindow(for: .weekly)?.id, "weekly")
    }

    func testISO8601DateParserHandlesStandardAndFractionalSeconds() {
        XCTAssertNotNil(ISO8601DateParser.parse("2026-12-18T14:27:10Z"))
        XCTAssertNotNil(ISO8601DateParser.parse("2026-12-11T21:49:59.701381+00:00"))
        XCTAssertNil(ISO8601DateParser.parse(""))
        XCTAssertNil(ISO8601DateParser.parse("   "))
        XCTAssertNil(ISO8601DateParser.parse("not-a-date"))
        XCTAssertNil(ISO8601DateParser.parse(nil))
    }

    private func makeWindow(
        id: String = "w",
        kind: QuotaWindowKind = .fiveHour,
        duration: TimeInterval? = 5 * 3600,
        remaining: Double = 0.8,
        resetDate: Date? = nil,
        isSecondary: Bool = false
    ) -> QuotaWindow {
        QuotaWindow(
            id: id,
            title: "Test",
            subtitle: nil,
            badge: nil,
            windowKind: kind,
            windowDurationSeconds: duration,
            remainingFraction: remaining,
            resetDate: resetDate,
            isSecondaryPool: isSecondary
        )
    }
}
