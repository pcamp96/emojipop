// Ported from the tests in src/data.rs.
import XCTest
@testable import EmojiPopCore

final class DataTests: XCTestCase {
    func top(_ q: String) -> String {
        let hits = EmojiData.search(sharedDB, q, usage: [:], limit: 6)
        return sharedDB[hits[0]].name
    }

    func testRanking() {
        XCTAssertGreaterThan(sharedDB.count, 1800)
        XCTAssertEqual(top("fire"), "fire")
        XCTAssertEqual(top("thumbsup"), "+1")
        XCTAssertEqual(top("+1"), "+1")
        XCTAssertEqual(top("joy"), "joy")
        XCTAssertEqual(top("tada"), "tada")
        XCTAssertEqual(top("heart"), "heart")
        XCTAssertTrue(EmojiData.search(sharedDB, "zzzzqq", usage: [:], limit: 6).isEmpty)
    }

    func testUsageBoost() {
        let usage: [String: UInt32] = ["smiling_face_with_three_hearts": 40]
        XCTAssertEqual(sharedDB[EmojiData.search(sharedDB, "smi", usage: usage, limit: 6)[0]].name, "smiling_face_with_three_hearts")
    }

    func testExactMatch() {
        XCTAssertEqual(sharedDB[EmojiData.exact(sharedDB, "fire")!].ch, "🔥")
        XCTAssertNil(EmojiData.exact(sharedDB, "fir"))
    }

    func testSkinTones() {
        func get(_ n: String) -> Emoji { sharedDB[EmojiData.exact(sharedDB, n)!] }
        XCTAssertEqual(EmojiData.withSkinTone(get("+1"), 3), "👍🏽")
        XCTAssertEqual(EmojiData.withSkinTone(get("point_up"), 1), "☝🏻")
        XCTAssertEqual(EmojiData.withSkinTone(get("technologist"), 5), "🧑🏿\u{200D}💻")
        XCTAssertEqual(EmojiData.withSkinTone(get("fire"), 3), "🔥")
        XCTAssertEqual(EmojiData.withSkinTone(get("+1"), 0), "👍")
    }

    /// The first few results for some queries, to catch drift from the Rust scoring.
    func testFirOrderMatchesWindowsScreenshot() {
        let names = EmojiData.search(sharedDB, "fir", usage: [:], limit: 7).map { sharedDB[$0].name }
        XCTAssertEqual(names, ["fire", "fireworks", "firefighter", "fire_engine", "firecracker", "fire_extinguisher", "first_quarter_moon"])
    }
}
