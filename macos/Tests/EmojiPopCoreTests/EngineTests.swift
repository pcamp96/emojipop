// Ported from the tests in src/engine.rs.
import XCTest
@testable import EmojiPopCore

final class EngineTests: XCTestCase {
    func ctx(_ min: Int = 2, tone: Int = 0) -> Ctx { Ctx(db: sharedDB, usage: [:], skinTone: tone, minQuery: min) }

    @discardableResult
    func typ(_ e: inout Engine, _ s: String) -> Commit? {
        var last: Commit?
        for c in s {
            let (_, commit) = e.key(.char(c), ctx())
            if commit != nil { last = commit }
        }
        return last
    }

    @discardableResult
    func press(_ e: inout Engine, _ k: Key) -> (Verdict, Commit?) { e.key(k, ctx()) }

    func testPopupAfterTwoChars() {
        var e = Engine()
        typ(&e, "hi :f")
        XCTAssertFalse(e.visible)
        typ(&e, "i")
        XCTAssertTrue(e.visible)
        XCTAssertEqual(e.query, "fi")
    }

    func testEnterCommitsSelection() {
        var e = Engine()
        typ(&e, ":fire")
        let (v, c) = press(&e, .accept)
        XCTAssertEqual(v, .swallow)
        XCTAssertEqual(c?.text, "🔥")
        XCTAssertEqual(c?.backspaces, 5)
        XCTAssertFalse(e.visible)
    }

    func testArrowsMoveSelection() {
        var e = Engine()
        typ(&e, ":heart")
        let first = e.matches[0]
        XCTAssertEqual(press(&e, .down).0, .swallow)
        XCTAssertEqual(e.sel, 1)
        press(&e, .up)
        press(&e, .up)
        XCTAssertEqual(e.sel, e.matches.count - 1)
        XCTAssertNotEqual(e.matches[e.sel], first)
    }

    func testClosingColonCompletesExact() {
        var e = Engine()
        let c = typ(&e, "nice :tada:")
        XCTAssertEqual(c?.text, "🎉")
        XCTAssertEqual(c?.backspaces, 5)
    }

    func testIgnoresColonsInsideWordsAndTimes() {
        var e = Engine()
        typ(&e, "http://example")
        XCTAssertFalse(e.visible)
        typ(&e, " 12:30")
        XCTAssertFalse(e.visible)
        XCTAssertNil(typ(&e, " a:fire:"))
    }

    func testEnterPassesWhenHidden() {
        var e = Engine()
        typ(&e, ":p")
        XCTAssertEqual(press(&e, .accept).0, .pass)
    }

    func testEscapeDismissesUntilNextColon() {
        var e = Engine()
        typ(&e, ":smi")
        XCTAssertEqual(press(&e, .escape).0, .swallow)
        XCTAssertFalse(e.visible)
        typ(&e, "le")
        XCTAssertFalse(e.visible)
        XCTAssertEqual(press(&e, .accept).0, .pass)
        typ(&e, " :smi")
        XCTAssertTrue(e.visible)
    }

    func testBackspaceEditsAndCancels() {
        var e = Engine()
        typ(&e, ":fir")
        press(&e, .backspace)
        XCTAssertEqual(e.query, "fi")
        press(&e, .backspace)
        press(&e, .backspace)
        XCTAssertFalse(e.visible)
        press(&e, .backspace) // deletes the colon
        typ(&e, "ab")
        XCTAssertFalse(e.visible)
    }

    func testCaretMovesCancel() {
        var e = Engine()
        typ(&e, ":fire")
        press(&e, .other)
        XCTAssertFalse(e.visible)
        XCTAssertEqual(press(&e, .accept).0, .pass)
    }

    func testMinQuerySetting() {
        var e = Engine()
        _ = e.key(.char(":"), ctx(1))
        _ = e.key(.char("f"), ctx(1))
        XCTAssertTrue(e.visible)
        _ = e.key(.char("i"), ctx(3))
        XCTAssertFalse(e.visible)
        _ = e.key(.char("r"), ctx(3))
        XCTAssertTrue(e.visible)
    }

    func testClickPicksRow() {
        var e = Engine()
        typ(&e, ":thumbs")
        let c = e.pick(0, ctx(tone: 2))
        XCTAssertEqual(c?.text, "👍🏼")
        XCTAssertEqual(c?.backspaces, 7)
    }

    // Mac additions.

    func testShortcutCancels() {
        var e = Engine()
        typ(&e, ":fire")
        press(&e, .shortcut)
        XCTAssertFalse(e.visible)
    }

    func testUppercaseQueryIsLowered() {
        var e = Engine()
        typ(&e, ":FIre")
        XCTAssertEqual(e.query, "fire")
        XCTAssertTrue(e.visible)
    }

    func testTokenIncrementsPerColon() {
        var e = Engine()
        typ(&e, ":fi")
        let t = e.token
        typ(&e, " :fi")
        XCTAssertEqual(e.token, t + 1)
    }
}
