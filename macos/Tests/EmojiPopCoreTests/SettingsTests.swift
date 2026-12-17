// Ported from the tests in src/settings.rs, with Mac app entries.
import XCTest
@testable import EmojiPopCore

final class SettingsTests: XCTestCase {
    func testRules() {
        XCTAssertEqual(Rules.parse("com.tinyspeck.slackmacgap"), .bundleID("com.tinyspeck.slackmacgap"))
        XCTAssertEqual(Rules.parse("com.hnc.Discord"), .bundleID("com.hnc.discord"))
        XCTAssertEqual(Rules.parse("me.campanale.EmojiPop"), .bundleID("me.campanale.emojipop"))
        XCTAssertEqual(Rules.parse("Slack"), .appName("slack"))
        XCTAssertEqual(Rules.parse("Google Chrome"), .appName("google chrome"))
        XCTAssertEqual(Rules.parse("Slack.app"), .appName("slack"))
        XCTAssertEqual(Rules.parse("Slack.exe"), .appName("slack"))
        XCTAssertEqual(Rules.parse("x.com"), .site("x.com"))
        XCTAssertEqual(Rules.parse("me.com"), .site("me.com"))
        XCTAssertEqual(Rules.parse("app.slack.com"), .site("app.slack.com"))
        XCTAssertEqual(Rules.parse("https://www.X.com/home?x=1"), .site("x.com"))
        XCTAssertEqual(Rules.parse("  "), nil)
        XCTAssertEqual(Rules.parse("two words.com"), nil)
    }

    func testNormalizedEntry() {
        XCTAssertEqual(Rules.normalizedEntry("https://www.X.com/home"), "x.com")
        XCTAssertEqual(Rules.normalizedEntry("Slack.app"), "Slack")
        XCTAssertEqual(Rules.normalizedEntry("com.hnc.Discord"), "com.hnc.discord")
    }

    func testHosts() {
        XCTAssertEqual(Rules.hostOf("x.com/home"), "x.com")
        XCTAssertEqual(Rules.hostOf("https://app.slack.com/client/T1"), "app.slack.com")
        XCTAssertEqual(Rules.hostOf("localhost:3000/x"), "localhost")
        XCTAssertEqual(Rules.hostOf("https://user@www.example.com:8080/a"), "example.com")
        XCTAssertTrue(Rules.siteMatches("app.slack.com", "slack.com"))
        XCTAssertTrue(Rules.siteMatches("x.com", "x.com"))
        XCTAssertFalse(Rules.siteMatches("notx.com", "x.com"))
    }

    func testAppMatches() {
        let rules = Settings.defaultExcluded.compactMap(Rules.parse) + [.appName("textedit")]
        XCTAssertTrue(Rules.appMatches(rules, bundleID: "com.tinyspeck.slackmacgap", names: ["Slack"]))
        XCTAssertTrue(Rules.appMatches(rules, bundleID: "com.hnc.Discord", names: ["Discord"]))
        XCTAssertTrue(Rules.appMatches(rules, bundleID: "com.apple.TextEdit", names: ["TextEdit"]))
        XCTAssertFalse(Rules.appMatches(rules, bundleID: "com.apple.Notes", names: ["Notes"]))
    }

    func testDefaultsAreParsedAsIntended() {
        let rules = Settings.defaultExcluded.compactMap(Rules.parse)
        XCTAssertEqual(rules, [
            .bundleID("com.tinyspeck.slackmacgap"), .bundleID("com.hnc.discord"),
            .site("slack.com"), .site("discord.com"), .site("x.com"), .site("twitter.com"),
        ])
    }

    func testOldSettingsFilesGetDefaultExclusions() throws {
        let s = try JSONDecoder().decode(Settings.self, from: Data(#"{"enabled":true,"skin_tone":3,"usage":{"fire":2}}"#.utf8))
        XCTAssertEqual(s.skinTone, 3)
        XCTAssertEqual(s.minChars, 2)
        XCTAssertEqual(s.usage["fire"], 2)
        XCTAssertTrue(s.excluded.contains("x.com"))
    }

    func testRoundTripUsesWindowsFieldNames() throws {
        var s = Settings()
        s.minChars = 3
        s.usage = ["tada": 4]
        let json = String(data: try JSONEncoder().encode(s), encoding: .utf8)!
        for key in ["\"enabled\"", "\"skin_tone\"", "\"min_chars\"", "\"excluded\"", "\"welcomed\"", "\"usage\""] {
            XCTAssertTrue(json.contains(key), key)
        }
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: Data(json.utf8)), s)
    }

    func testSaveAndLoad() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("settings.json")
        var s = Settings()
        s.enabled = false
        s.excluded = ["example.com"]
        try s.save(to: url)
        XCTAssertEqual(Settings.load(from: url), s)
        XCTAssertEqual(Settings.load(from: url.appendingPathExtension("missing")), Settings())
    }
}
