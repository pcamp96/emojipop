// Text expansion tests from design/emoji-browser.md.
import XCTest
@testable import EmojiPopCore

final class ExpansionTests: XCTestCase {
    let kkem = CustomEntry(name: "kkem", kind: .text("test@example.com"), expand: true)

    func ctx(_ custom: [CustomEntry], builtins: Bool = true, trigger: Character = ":") -> Ctx {
        Ctx(db: sharedDB, usage: [:], skinTone: 0, minQuery: 2, custom: custom, builtins: builtins, trigger: trigger)
    }

    /// Types `s`; returns the verdict and commit of the last key that produced a commit.
    func typ(_ e: inout Engine, _ s: String, _ c: Ctx) -> [(Character, Verdict, Commit?)] {
        s.map { ch in let (v, cm) = e.key(.char(ch), c); return (ch, v, cm) }
    }

    func testExpandsAtFinalLetterWithBackspaces() {
        var e = Engine()
        let r = typ(&e, "hi kkem", ctx([kkem]))
        XCTAssertEqual(r.last?.1, .swallow)
        XCTAssertEqual(r.last?.2, Commit(backspaces: 3, text: "test@example.com", name: "custom:kkem", kind: .text))
        XCTAssertTrue(r.dropLast().allSatisfy { $0.1 == .pass && $0.2 == nil })
        // At the very start of typing, and case-insensitive.
        var s = Engine()
        XCTAssertEqual(typ(&s, "KKEM", ctx([kkem])).last?.2?.text, "test@example.com")
    }

    func testOnlyWholeWords() {
        for text in ["skkem", "x-kkem", "a_kkem", "9kkem", "+kkem"] {
            var e = Engine()
            XCTAssertTrue(typ(&e, text, ctx([kkem])).allSatisfy { $0.2 == nil }, text)
        }
        // After a line break, punctuation or an emoji: a new word.
        for text in ["x\nkkem", "(kkem", "hi.kkem", "😀kkem"] {
            var e = Engine()
            XCTAssertNotNil(typ(&e, text, ctx([kkem])).last?.2, text)
        }
    }

    func testTriggerTokenShowsPopupInstead() {
        var e = Engine()
        let r = typ(&e, ":kkem", ctx([kkem]))
        XCTAssertTrue(r.allSatisfy { $0.2 == nil })
        XCTAssertTrue(e.visible)
        XCTAssertEqual(e.matches.first, .custom(0))
        XCTAssertEqual(typ(&e, ":", ctx([kkem])).last?.2?.text, "test@example.com")
    }

    func testOffWhenExpandIsFalse() {
        var e = Engine()
        XCTAssertTrue(typ(&e, "hi kkem", ctx([CustomEntry(name: "kkem", kind: .text("x"))])).allSatisfy { $0.2 == nil })
    }

    func testSkippedAppsFollowCustomInSkipped() {
        // In skipped apps the tap runs the engine with only custom entries (custom_in_skipped on)…
        var on = Engine()
        XCTAssertNotNil(typ(&on, "hi kkem", ctx([kkem], builtins: false)).last?.2)
        // …or not at all (custom_in_skipped off), which leaves no custom entries to expand.
        var off = Engine()
        XCTAssertTrue(typ(&off, "hi kkem", ctx([], builtins: false)).allSatisfy { $0.2 == nil })
    }

    func testBackspaceAndRetype() {
        var e = Engine()
        let c = ctx([kkem])
        _ = typ(&e, "hi kkex", c)
        _ = e.key(.backspace, c)
        XCTAssertNotNil(typ(&e, "m", c).last?.2)
        // Deleting past the start of the word: unknown context, no expansion until a boundary.
        var d = Engine()
        _ = typ(&d, "ab", c)
        _ = d.key(.backspace, c); _ = d.key(.backspace, c); _ = d.key(.backspace, c)
        XCTAssertTrue(typ(&d, "kkem", c).allSatisfy { $0.2 == nil })
        XCTAssertNotNil(typ(&d, " kkem", c).last?.2)
    }

    func testOtherTrigger() {
        var e = Engine()
        XCTAssertNotNil(typ(&e, "x kkem", ctx([kkem], trigger: ";")).last?.2)
        var t = Engine()
        XCTAssertTrue(typ(&t, ";kkem", ctx([kkem], trigger: ";")).allSatisfy { $0.2 == nil })
    }

    func testRoundTripOfExpand() throws {
        var s = Settings()
        s.custom = [kkem, CustomEntry(name: "lol", kind: .emoji("😂"))]
        let data = try JSONEncoder().encode(s)
        let json = String(data: data, encoding: .utf8)!
        XCTAssertTrue(json.contains(#""expand":true"#))
        XCTAssertEqual(json.components(separatedBy: "\"expand\"").count - 1, 1, "left out when false")
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: data), s)
        let old = try JSONDecoder().decode(Settings.self, from: Data(#"{"custom":[{"name":"lol","emoji":"😂"}]}"#.utf8))
        XCTAssertFalse(old.custom[0].expand)
    }
}
