import XCTest
@testable import AIUsageCore

@MainActor
final class PreferencesTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        suiteName = "com.aiusage.tests.prefs.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testMenuBarProvidersCanBeFilteredIndependentlyOfEnabledSubscriptions() {
        let prefs = Preferences(defaults: defaults, manageLaunchAgent: false)
        XCTAssertEqual(prefs.enabledProviders, [.claude, .openai, .antigravity])
        XCTAssertEqual(prefs.menuBarProviders, [.claude, .openai, .antigravity])

        // Hide Claude and OpenAI from the menu bar while keeping all 3 enabled in the popover
        prefs.claudeInMenuBar = false
        prefs.openaiInMenuBar = false

        XCTAssertEqual(prefs.enabledProviders, [.claude, .openai, .antigravity])
        XCTAssertEqual(prefs.menuBarProviders, [.antigravity])

        // Persistence check
        let reloaded = Preferences(defaults: defaults, manageLaunchAgent: false)
        XCTAssertEqual(reloaded.enabledProviders, [.claude, .openai, .antigravity])
        XCTAssertEqual(reloaded.menuBarProviders, [.antigravity])
    }

    func testMenuBarProvidersNeverReturnsEmptyWhenAllPinnedFlagsAreFalse() {
        let prefs = Preferences(defaults: defaults, manageLaunchAgent: false)
        prefs.claudeEnabled = false
        prefs.openaiEnabled = true
        prefs.antigravityEnabled = true

        prefs.claudeInMenuBar = true
        prefs.openaiInMenuBar = false
        prefs.antigravityInMenuBar = false

        // Claude is disabled and both enabled providers are unpinned -> falls back to first enabled provider
        XCTAssertEqual(prefs.menuBarProviders, [.openai])
    }

    func testMergedMenuBarSourcePersistsSelectedProvider() {
        let prefs = Preferences(defaults: defaults, manageLaunchAgent: false)
        XCTAssertEqual(prefs.mergedMenuBarSource, .lowest)

        prefs.menuBarLayout = .merged
        prefs.mergedMenuBarSource = .antigravity

        let reloaded = Preferences(defaults: defaults, manageLaunchAgent: false)
        XCTAssertEqual(reloaded.menuBarLayout, .merged)
        XCTAssertEqual(reloaded.mergedMenuBarSource, .antigravity)
    }
}
