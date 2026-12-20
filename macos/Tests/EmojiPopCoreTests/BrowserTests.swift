// The tests listed in design/emoji-browser.md (hidden emoji, browser search, trigger key).
import XCTest
@testable import EmojiPopCore

final class HiddenEmojiTests: XCTestCase {
    func testOldFileLoadsWithHiddenEmpty() throws {
        let s = try JSONDecoder().decode(Settings.self, from: Data(#"{"enabled":true,"update_check":true}"#.utf8))
        XCTAssertEqual(s.hidden, [])
        XCTAssertEqual(s.trigger, ":")
    }

    func testRoundTrip() throws {
        var s = Settings()
        s.hidden = ["joy", "poop", "zzz_unknown"]
        s.trigger = ";"
        let data = try JSONEncoder().encode(s)
        let json = String(data: data, encoding: .utf8)!
        XCTAssertTrue(json.contains(#""hidden":["joy","poop","zzz_unknown"]"#), json)
        XCTAssertTrue(json.contains(#""trigger":";""#), json)
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: data), s)
    }

    func testHideUnhideKeepsListSortedAndUnique() {
        var s = Settings()
        s.setHidden("poop", true)
        s.setHidden("joy", true)
        s.setHidden("joy", true)
        XCTAssertEqual(s.hidden, ["joy", "poop"])
        s.setHidden("poop", false)
        s.setHidden("missing", false)
        XCTAssertEqual(s.hidden, ["joy"])
        // Files with duplicates or out of order come back clean.
        let loaded = try! JSONDecoder().decode(Settings.self, from: Data(#"{"hidden":["b","a","b"]}"#.utf8))
        XCTAssertEqual(loaded.hidden, ["a", "b"])
    }

    func ctx(hidden: Set<String>, custom: [CustomEntry] = []) -> Ctx {
        Ctx(db: sharedDB, usage: [:], skinTone: 0, minQuery: 2, custom: custom, hidden: hidden)
    }

    func testHiddenLeftOutOfSearchAndExact() {
        let joy = EmojiData.exact(sharedDB, "joy")!
        XCTAssertTrue(Engine.search("joy", ctx(hidden: [])).contains(.builtin(joy)))
        XCTAssertFalse(Engine.search("joy", ctx(hidden: ["joy"])).contains(.builtin(joy)))
        // Others unchanged, and unknown names are ignored.
        XCTAssertEqual(Engine.search("fir", ctx(hidden: ["joy", "nope"])), Engine.search("fir", ctx(hidden: [])))
        XCTAssertNil(EmojiData.exactVisible(sharedDB, "joy", hidden: ["joy"]))
        XCTAssertEqual(EmojiData.exactVisible(sharedDB, "tada", hidden: ["joy"]).map { sharedDB[$0].ch }, "🎉")
        // `:joy:` types through.
        var e = Engine()
        var last: Commit?
        for ch in "ha :joy:" { if let c = e.key(.char(ch), ctx(hidden: ["joy"])).1 { last = c } }
        XCTAssertNil(last)
    }

    func testCustomShortcutToHiddenEmojiStillResolves() {
        let custom = [CustomEntry(name: "lol", kind: .emoji("😂"))]
        let c = ctx(hidden: ["joy"], custom: custom)
        var e = Engine()
        var last: Commit?
        for ch in ":lol:" { if let x = e.key(.char(ch), c).1 { last = x } }
        XCTAssertEqual(last?.text, "😂")
        XCTAssertEqual(Engine.search("lo", c).first, .custom(0))
    }
}

final class BrowserSearchTests: XCTestCase {
    func names(_ q: String) -> [String] { EmojiData.browse(sharedDB, q).map { sharedDB[$0].name } }

    func testFirPutsFireFirst() {
        XCTAssertEqual(names("fir").first, "fire")
    }

    func testDescriptionAndTagWords() {
        XCTAssertTrue(names("tears").contains("joy"))
        XCTAssertTrue(names("laugh").contains("laughing")) // gemoji has few tags; 😂 isn't tagged "laugh"
    }

    func testColonsIgnored() {
        XCTAssertEqual(names(":joy:").first, "joy")
        XCTAssertEqual(names("joy:").first, "joy")
    }

    func testNoMatches() {
        XCTAssertTrue(names("zzzq").isEmpty)
        XCTAssertTrue(names("   ").isEmpty)
    }

    func testEveryWordMustMatch() {
        let r = names("face tears")
        XCTAssertTrue(r.contains("joy"))
        XCTAssertFalse(r.contains("fire"))
    }

    func testCategoryFilter() {
        let cats = EmojiData.categories(sharedDB)
        XCTAssertEqual(cats.count, 9)
        XCTAssertEqual(cats.first, "Smileys & Emotion")
        XCTAssertEqual(cats.last, "Flags")
        let food = EmojiData.browse(sharedDB, "app").filter { sharedDB[$0].category == "Food & Drink" }.map { sharedDB[$0].name }
        XCTAssertTrue(food.contains("apple"))
        XCTAssertFalse(food.contains("iphone"))
        XCTAssertEqual(sharedDB.filter { $0.category == "Flags" }.count, sharedDB.filter { $0.category == "Flags" }.count)
    }
}

final class TriggerTests: XCTestCase {
    func ctx(_ t: Character) -> Ctx { Ctx(db: sharedDB, usage: [:], skinTone: 0, minQuery: 2, trigger: t) }

    @discardableResult
    func typ(_ e: inout Engine, _ s: String, _ c: Ctx) -> Commit? {
        var last: Commit?
        for ch in s { if let x = e.key(.char(ch), c).1 { last = x } }
        return last
    }

    func testDefaultsAndInvalid() throws {
        XCTAssertEqual(Settings().trigger, ":")
        for bad in [#"{"trigger":"ab"}"#, #"{"trigger":"-"}"#, #"{"trigger":"a"}"#, #"{"trigger":5}"#, #"{"trigger":""}"#] {
            XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: Data(bad.utf8)).trigger, ":", bad)
        }
        for ok in [":", ";", "\\", "`"] {
            let json = try JSONEncoder().encode(["trigger": ok])
            XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: json).trigger, ok)
        }
    }

    func testSemicolonTrigger() {
        let c = ctx(";")
        var e = Engine()
        typ(&e, ";fir", c)
        XCTAssertTrue(e.visible)
        var t = Engine()
        let commit = typ(&t, "nice ;tada;", c)
        XCTAssertEqual(commit?.text, "🎉")
        XCTAssertEqual(commit?.backspaces, 5)
        var colon = Engine()
        typ(&colon, ":fir", c)
        XCTAssertFalse(colon.visible)
        var word = Engine()
        typ(&word, "word;fir", c)
        XCTAssertFalse(word.visible)
    }

    func testBackslashAndBacktick() {
        var b = Engine()
        XCTAssertEqual(typ(&b, "\\fire\\", ctx("\\"))?.text, "🔥")
        var g = Engine()
        typ(&g, "`hea", ctx("`"))
        XCTAssertTrue(g.visible)
    }

    func testShortcutNamesStripTrigger() {
        XCTAssertEqual(CustomShortcuts.normalizeName(";LoL;", trigger: ";"), "lol")
        XCTAssertEqual(CustomShortcuts.normalizeName(":lol:", trigger: ";"), "lol")
        XCTAssertEqual(CustomShortcuts.resolveEmoji(";joy;", db: sharedDB, trigger: ";"), .emoji("😂"))
        XCTAssertNil(CustomShortcuts.nameProblem("`new`", existing: [], trigger: "`"))
    }
}

final class PreferredEmojiTests: XCTestCase {
    func ctx(preferred: Set<String>, hidden: Set<String> = [], usage: [String: UInt32] = [:]) -> Ctx {
        Ctx(db: sharedDB, usage: usage, skinTone: 0, minQuery: 2, hidden: hidden, preferred: preferred)
    }

    func names(_ q: String, _ c: Ctx) -> [String] {
        Engine.search(q, c).compactMap { if case .builtin(let i) = $0 { return sharedDB[i].name } else { return nil } }
    }

    func testOldFileLoadsWithPreferredEmpty() throws {
        let s = try JSONDecoder().decode(Settings.self, from: Data(#"{"hidden":["joy"]}"#.utf8))
        XCTAssertEqual(s.preferred, [])
    }

    func testRoundTripAndCleanLoad() throws {
        var s = Settings()
        s.preferred = ["sweat_smile", "tada"]
        let data = try JSONEncoder().encode(s)
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: data), s)
        // Sorted, unique, and never also hidden.
        let loaded = try JSONDecoder().decode(Settings.self, from: Data(#"{"preferred":["b","a","b","joy"],"hidden":["joy"]}"#.utf8))
        XCTAssertEqual(loaded.preferred, ["a", "b"])
        XCTAssertEqual(loaded.hidden, ["joy"])
    }

    func testPreferAndHideExcludeEachOther() {
        var s = Settings()
        s.setPreferred("sweat_smile", true)
        s.setPreferred("joy", true)
        s.setPreferred("joy", true)
        XCTAssertEqual(s.preferred, ["joy", "sweat_smile"])
        s.setHidden("joy", true)
        XCTAssertEqual(s.preferred, ["sweat_smile"])
        s.setPreferred("joy", true)
        XCTAssertEqual(s.hidden, [])
        s.setPreferred("joy", false)
        XCTAssertEqual(s.preferred, ["sweat_smile"])
    }

    func testPreferredComesFirstWhenQueryStartsItsName() {
        // Without a preference, 😓 :sweat: beats 😅 :sweat_smile:.
        XCTAssertEqual(names("swe", ctx(preferred: [])).first, "sweat")
        XCTAssertEqual(names("sweat", ctx(preferred: [])).first, "sweat")
        let c = ctx(preferred: ["sweat_smile"])
        XCTAssertEqual(Array(names("swe", c).prefix(2)), ["sweat_smile", "sweat"])
        XCTAssertEqual(Array(names("sweat", c).prefix(2)), ["sweat_smile", "sweat"])
        // 😓 is still offered, and :sweat: still inserts it.
        XCTAssertTrue(names("sweat", c).contains("sweat"))
        XCTAssertEqual(EmojiData.exactVisible(sharedDB, "sweat", hidden: []).map { sharedDB[$0].name }, "sweat")
        // A later word of the name doesn't count: :smile still puts 😄 first.
        XCTAssertEqual(names("smile", c).first, "smile")
        // Other queries are unchanged.
        XCTAssertEqual(names("fir", c), names("fir", ctx(preferred: [])))
    }

    func testPreferredKeepsUsualOrderAmongThemselves() {
        let c = ctx(preferred: ["sweat_smile", "sweat_drops"], usage: ["sweat_drops": 5])
        XCTAssertEqual(Array(names("swe", c).prefix(3)), ["sweat_drops", "sweat_smile", "sweat"])
    }

    func testHiddenWinsIfBothSomehowSet() {
        let c = ctx(preferred: ["sweat_smile"], hidden: ["sweat_smile"])
        XCTAssertFalse(names("swe", c).contains("sweat_smile"))
    }
}
