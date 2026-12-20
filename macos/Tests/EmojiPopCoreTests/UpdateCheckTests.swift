// The tests listed in design/update-check.md.
import XCTest
@testable import EmojiPopCore

final class UpdateCheckTests: XCTestCase {
    func testOldFileLoadsWithUpdateCheckNull() throws {
        let s = try JSONDecoder().decode(Settings.self, from: Data(#"{"enabled":true,"custom":[]}"#.utf8))
        XCTAssertNil(s.updateCheck)
        XCTAssertEqual(s.lastUpdateCheck, 0)
        XCTAssertEqual(s.notifiedVersion, "")
    }

    func testRoundTripOfAllThreeFields() throws {
        for value in [nil, true, false] as [Bool?] {
            var s = Settings()
            s.updateCheck = value
            s.lastUpdateCheck = 1_766_000_000
            s.notifiedVersion = "0.4.2"
            let data = try JSONEncoder().encode(s)
            let json = String(data: data, encoding: .utf8)!
            XCTAssertTrue(json.contains("\"update_check\":\(value.map { "\($0)" } ?? "null")"), json)
            XCTAssertTrue(json.contains("\"last_update_check\":1766000000"))
            XCTAssertTrue(json.contains("\"notified_version\":\"0.4.2\""))
            XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: data), s)
        }
        // Windows writes an explicit null.
        let w = try JSONDecoder().decode(Settings.self, from: Data(#"{"update_check":null,"last_update_check":5,"notified_version":""}"#.utf8))
        XCTAssertNil(w.updateCheck)
        XCTAssertEqual(w.lastUpdateCheck, 5)
    }

    func testVersionParsing() {
        XCTAssertEqual(AppVersion("0.4.1")?.description, "0.4.1")
        XCTAssertEqual(AppVersion("9999.0.10")?.description, "9999.0.10")
        for bad in ["v0.4.1", "0.4", "0.4.1-beta", "1.2.3.4", "00000.1.1", "", "a.b.c", "1..2", " 0.4.1", "0.4.1 ", "１.2.3"] {
            XCTAssertNil(AppVersion(bad), bad)
        }
    }

    func testNumericCompare() {
        XCTAssertGreaterThan(AppVersion("0.10.0")!, AppVersion("0.9.9")!)
        XCTAssertGreaterThan(AppVersion("1.0.0")!, AppVersion("0.99.99")!)
        XCTAssertGreaterThan(AppVersion("0.4.2")!, AppVersion("0.4.1")!)
        XCTAssertEqual(AppVersion("0.4.1")!, AppVersion("0.4.1")!)
        XCTAssertFalse(AppVersion("0.4.1")! > AppVersion("0.4.1")!)
    }

    func testFeedParsing() {
        XCTAssertEqual(UpdateCheck.parseFeed(Data(#"{"version":"0.4.2"}"#.utf8))?.description, "0.4.2")
        XCTAssertEqual(UpdateCheck.parseFeed(Data(#"{"version":"0.4.2","notes":"hi","url":"https://evil.example/x.dmg"}"#.utf8))?.description, "0.4.2")
        XCTAssertNil(UpdateCheck.parseFeed(Data(#"{"name":"0.4.2"}"#.utf8)))
        XCTAssertNil(UpdateCheck.parseFeed(Data(#"{"version":"v0.4.2"}"#.utf8)))
        XCTAssertNil(UpdateCheck.parseFeed(Data(#"{"version":42}"#.utf8)))
        XCTAssertNil(UpdateCheck.parseFeed(Data(#"["0.4.2"]"#.utf8)))
        XCTAssertNil(UpdateCheck.parseFeed(Data("not json".utf8)))
        let padded = #"{"version":"0.4.2","pad":""# + String(repeating: "x", count: 4100) + #""}"#
        XCTAssertNil(UpdateCheck.parseFeed(Data(padded.utf8)))
    }

    func testURLsBuiltFromVersion() {
        let v = AppVersion("0.4.2")!
        XCTAssertEqual(UpdateCheck.dmgURL(v).absoluteString, "https://github.com/pcamp96/emojipop/releases/download/v0.4.2/EmojiPop.dmg")
        XCTAssertEqual(UpdateCheck.installerURL(v).absoluteString, "https://github.com/pcamp96/emojipop/releases/download/v0.4.2/EmojiPop-Setup.exe")
        XCTAssertEqual(UpdateCheck.releasePageURL(v).absoluteString, "https://github.com/pcamp96/emojipop/releases/tag/v0.4.2")
    }

    func testOncePerDay() {
        XCTAssertTrue(UpdateCheck.isDue(lastCheck: 0, now: 1_766_000_000))
        XCTAssertFalse(UpdateCheck.isDue(lastCheck: 1_766_000_000, now: 1_766_000_000 + 86_399))
        XCTAssertTrue(UpdateCheck.isDue(lastCheck: 1_766_000_000, now: 1_766_000_000 + 86_400))
        XCTAssertTrue(UpdateCheck.isDue(lastCheck: 1_766_000_000 + 999, now: 1_766_000_000)) // clock set back
    }
}

final class ManualCheckTests: XCTestCase {
    let running = AppVersion("0.4.6")

    func testResultMapping() {
        XCTAssertEqual(ManualCheckResult.from(feed: AppVersion("0.4.7"), running: running), .found(AppVersion("0.4.7")!))
        XCTAssertEqual(ManualCheckResult.from(feed: AppVersion("0.4.6"), running: running), .latest)
        XCTAssertEqual(ManualCheckResult.from(feed: AppVersion("0.4.5"), running: running), .latest) // dev build ahead
        XCTAssertEqual(ManualCheckResult.from(feed: nil, running: running), .failed)
        // A failed feed is what parseFeed returns for bad files.
        XCTAssertEqual(ManualCheckResult.from(feed: UpdateCheck.parseFeed(Data(#"{"version":"v0.5.0"}"#.utf8)), running: running), .failed)
        XCTAssertEqual(ManualCheckResult.from(feed: AppVersion("0.10.0"), running: AppVersion("0.9.9")), .found(AppVersion("0.10.0")!))
    }
}

final class SelfUpdatePlanTests: XCTestCase {
    func testPathAllowsUpdate() {
        XCTAssertTrue(SelfUpdatePlan.pathAllowsUpdate("/Applications/EmojiPop.app"))
        XCTAssertTrue(SelfUpdatePlan.pathAllowsUpdate("/Users/me/Applications/EmojiPop.app/"))
        XCTAssertFalse(SelfUpdatePlan.pathAllowsUpdate("/Volumes/EmojiPop 0.4.9/EmojiPop.app"))
        XCTAssertFalse(SelfUpdatePlan.pathAllowsUpdate("/private/var/folders/x/y/T/AppTranslocation/ABC/d/EmojiPop.app"))
        XCTAssertFalse(SelfUpdatePlan.pathAllowsUpdate("/Applications/EmojiPop.app/Contents/MacOS/EmojiPop"))
        XCTAssertFalse(SelfUpdatePlan.pathAllowsUpdate("EmojiPop.app"))
    }

    func testRequirementNamesTeamAndNotarization() {
        let r = SelfUpdatePlan.codeRequirement(bundleID: "me.campanale.EmojiPop")
        XCTAssertTrue(r.contains(#"identifier "me.campanale.EmojiPop""#))
        XCTAssertTrue(r.contains(#"leaf[subject.OU] = "7YRDJ7AV9J""#))
        XCTAssertTrue(r.hasSuffix("and notarized"))
    }

    func testMountPointFromAttachPlist() {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>system-entities</key><array>
          <dict><key>content-hint</key><string>GUID_partition_scheme</string></dict>
          <dict><key>content-hint</key><string>Apple_HFS</string><key>mount-point</key><string>/private/tmp/x/dmg.Ab12</string></dict>
        </array></dict></plist>
        """
        XCTAssertEqual(SelfUpdatePlan.mountPoint(fromAttachPlist: Data(plist.utf8)), "/private/tmp/x/dmg.Ab12")
        XCTAssertNil(SelfUpdatePlan.mountPoint(fromAttachPlist: Data("nope".utf8)))
    }
}
