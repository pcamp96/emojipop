// The tests listed in design/custom-shortcuts.md, plus image file handling.
import XCTest
@testable import EmojiPopCore

final class CustomSettingsTests: XCTestCase {
    func testRoundTripAllThreeKinds() throws {
        var s = Settings()
        s.custom = [
            CustomEntry(name: "lol", kind: .emoji("😂")),
            CustomEntry(name: "sig", kind: .text("Thanks,\nPatrick")),
            CustomEntry(name: "partyparrot", kind: .image("partyparrot.gif")),
        ]
        s.customInSkipped = false
        s.usage = ["custom:lol": 3]
        let data = try JSONEncoder().encode(s)
        let json = String(data: data, encoding: .utf8)!
        XCTAssertTrue(json.contains("\"custom_in_skipped\":false"))
        XCTAssertTrue(json.contains("\"custom\":["))
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: data), s)
    }

    func testSpecExampleParses() throws {
        let json = #"""
        {"custom":[{"name":"lol","emoji":"😂"},{"name":"shrug","text":"¯\\_(ツ)_/¯"},{"name":"partyparrot","image":"partyparrot.gif"}],
         "custom_in_skipped":true,"some_future_field":1}
        """#
        let s = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
        XCTAssertEqual(s.custom, [
            CustomEntry(name: "lol", kind: .emoji("😂")),
            CustomEntry(name: "shrug", kind: .text("¯\\_(ツ)_/¯")),
            CustomEntry(name: "partyparrot", kind: .image("partyparrot.gif")),
        ])
        XCTAssertTrue(s.customInSkipped)
    }

    func testOldFileWithoutCustomLoads() throws {
        let s = try JSONDecoder().decode(Settings.self, from: Data(#"{"enabled":false,"skin_tone":2,"usage":{"fire":1}}"#.utf8))
        XCTAssertFalse(s.enabled)
        XCTAssertEqual(s.custom, [])
        XCTAssertTrue(s.customInSkipped)
    }

    func testInvalidEntriesIgnored() throws {
        let json = #"""
        {"custom":[
          {"name":"none"},
          {"name":"both","emoji":"😂","text":"x"},
          {"name":"bad name","emoji":"😂"},
          {"name":"","text":"x"},
          {"name":"toolong_toolong_toolong_toolong_toolong_x","text":"x"},
          {"emoji":"😂"},
          {"name":"path","image":"../secret.png"},
          42,
          {"name":"LOL","emoji":"😂"},
          {"name":"lol","emoji":"🙃"},
          {"name":"ok","text":"fine"}
        ]}
        """#
        let s = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
        XCTAssertEqual(s.custom, [CustomEntry(name: "lol", kind: .emoji("😂")), CustomEntry(name: "ok", kind: .text("fine"))])
    }

    func testNameValidationAndNormalization() {
        XCTAssertEqual(CustomShortcuts.normalizeName(":LoL:"), "lol")
        XCTAssertEqual(CustomShortcuts.normalizeName("  party_parrot+1- "), "party_parrot+1-")
        XCTAssertNil(CustomShortcuts.normalizeName("two words"))
        XCTAssertNil(CustomShortcuts.normalizeName("émoji"))
        XCTAssertNil(CustomShortcuts.normalizeName("::"))
        XCTAssertNil(CustomShortcuts.normalizeName(String(repeating: "a", count: 41)))
        XCTAssertEqual(CustomShortcuts.normalizeName(String(repeating: "a", count: 40))?.count, 40)
        XCTAssertNil(CustomShortcuts.nameProblem(":new:", existing: ["lol"]))
        XCTAssertNotNil(CustomShortcuts.nameProblem(":LOL:", existing: ["lol"]))
        XCTAssertNotNil(CustomShortcuts.nameProblem("", existing: []))
        XCTAssertNotNil(CustomShortcuts.nameProblem("a b", existing: []))
        // A built-in alias is allowed; the custom entry wins.
        XCTAssertNil(CustomShortcuts.nameProblem("joy", existing: []))
    }
}

final class CustomEngineTests: XCTestCase {
    let custom = [
        CustomEntry(name: "fireball", kind: .text("whoosh")),
        CustomEntry(name: "lol", kind: .emoji("😂")),
        CustomEntry(name: "shrug", kind: .text("¯\\_(ツ)_/¯")),
        CustomEntry(name: "sig", kind: .text("Thanks,\nPatrick")),
        CustomEntry(name: "partyparrot", kind: .image("partyparrot.gif")),
        CustomEntry(name: "joy", kind: .emoji("🙃")),
    ]

    func ctx(usage: [String: UInt32] = [:], builtins: Bool = true) -> Ctx {
        Ctx(db: sharedDB, usage: usage, skinTone: 3, minQuery: 2, custom: custom, builtins: builtins)
    }

    @discardableResult
    func typ(_ e: inout Engine, _ s: String, _ c: Ctx) -> Commit? {
        var last: Commit?
        for ch in s {
            let (_, commit) = e.key(.char(ch), c)
            if commit != nil { last = commit }
        }
        return last
    }

    func testCustomRanksAboveBuiltin() {
        var e = Engine()
        typ(&e, ":fir", ctx())
        XCTAssertEqual(e.matches.first, .custom(0))
        XCTAssertEqual(e.matches.count, 7)
        XCTAssertEqual(e.matches[1], .builtin(EmojiData.exact(sharedDB, "fire")!))
        // A custom name equal to a built-in alias comes first and wins.
        var j = Engine()
        typ(&j, ":joy", ctx())
        XCTAssertEqual(j.matches.first, .custom(5))
    }

    func testExactClosingColonInsertsCustom() {
        var e = Engine()
        let c = typ(&e, "ha :lol:", ctx())
        XCTAssertEqual(c, Commit(backspaces: 4, text: "😂", name: "custom:lol", kind: .emoji))
        var j = Engine()
        XCTAssertEqual(typ(&j, ":joy:", ctx())?.text, "🙃")
        var s = Engine()
        XCTAssertEqual(typ(&s, ":sig:", ctx()), Commit(backspaces: 4, text: "Thanks,\nPatrick", name: "custom:sig", kind: .text))
        var p = Engine()
        XCTAssertEqual(typ(&p, ":partyparrot:", ctx())?.kind, .image)
    }

    func testCustomEmojiGetsNoSkinTone() {
        var e = Engine()
        typ(&e, ":lo", ctx())
        let (_, c) = e.key(.accept, ctx())
        XCTAssertEqual(c?.text, "😂")
    }

    func testSkippedModeOffersOnlyCustom() {
        let c = ctx(builtins: false)
        var e = Engine()
        typ(&e, ":fir", c)
        XCTAssertEqual(e.matches, [.custom(0)])
        var f = Engine()
        typ(&f, ":hea", c)
        XCTAssertFalse(f.visible)
        XCTAssertEqual(f.key(.accept, c).0, .pass)
        var g = Engine()
        XCTAssertNil(typ(&g, ":fire:", c))
        XCTAssertEqual(typ(&g, " :lol:", c)?.text, "😂")
    }

    func testUsageBoostForCustom() {
        let two = [CustomEntry(name: "party", kind: .emoji("🎉")), CustomEntry(name: "parrot", kind: .emoji("🦜"))]
        let plain = Ctx(db: sharedDB, usage: [:], skinTone: 0, minQuery: 2, custom: two)
        XCTAssertEqual(Engine.search("par", plain).prefix(2), [.custom(0), .custom(1)])
        let boosted = Ctx(db: sharedDB, usage: ["custom:parrot": 5], skinTone: 0, minQuery: 2, custom: two)
        XCTAssertEqual(Engine.search("par", boosted).prefix(2), [.custom(1), .custom(0)])
    }

    func testTiesKeepUserOrderAndSegmentsMatch() {
        let list = [CustomEntry(name: "b-cat", kind: .emoji("🐱")), CustomEntry(name: "a-cat", kind: .emoji("😺"))]
        let c = Ctx(db: sharedDB, usage: [:], skinTone: 0, minQuery: 2, custom: list, builtins: false)
        XCTAssertEqual(Engine.search("cat", c), [.custom(0), .custom(1)])
    }
}

final class CustomHelpersTests: XCTestCase {
    func testEmojiFieldResolution() {
        XCTAssertEqual(CustomShortcuts.resolveEmoji("joy", db: sharedDB), .emoji("😂"))
        XCTAssertEqual(CustomShortcuts.resolveEmoji(":joy:", db: sharedDB), .emoji("😂"))
        XCTAssertEqual(CustomShortcuts.resolveEmoji("😂", db: sharedDB), .emoji("😂"))
        XCTAssertEqual(CustomShortcuts.resolveEmoji(" :JOY: ", db: sharedDB), .emoji("😂"))
        XCTAssertEqual(CustomShortcuts.resolveEmoji("👍🏽", db: sharedDB), .emoji("👍🏽"))
        XCTAssertEqual(CustomShortcuts.resolveEmoji("❤️", db: sharedDB), .emoji("❤️"))
        XCTAssertEqual(CustomShortcuts.resolveEmoji("notanemoji", db: sharedDB), .unknownName("notanemoji"))
        XCTAssertEqual(CustomShortcuts.resolveEmoji("hello there", db: sharedDB), .invalid)
        XCTAssertEqual(CustomShortcuts.resolveEmoji("", db: sharedDB), .empty)
    }

    func testTextInsertionChoice() {
        XCTAssertFalse(CustomShortcuts.shouldPaste("¯\\_(ツ)_/¯"))
        XCTAssertFalse(CustomShortcuts.shouldPaste(String(repeating: "a", count: 200)))
        XCTAssertTrue(CustomShortcuts.shouldPaste(String(repeating: "a", count: 201)))
        XCTAssertTrue(CustomShortcuts.shouldPaste("Thanks,\nPatrick"))
        XCTAssertTrue(CustomShortcuts.shouldPaste("a\r\nb"))
        XCTAssertEqual(CustomShortcuts.firstLine("Thanks,\nPatrick"), "Thanks,")
    }

    func testImageFileNames() {
        XCTAssertEqual(CustomShortcuts.imageExtension(for: "Parrot.JPEG"), "jpg")
        XCTAssertEqual(CustomShortcuts.imageExtension(for: "a.gif"), "gif")
        XCTAssertNil(CustomShortcuts.imageExtension(for: "a.webp"))
        XCTAssertEqual(CustomShortcuts.uniqueImageFileName(name: "parrot", ext: "gif", taken: []), "parrot.gif")
        XCTAssertEqual(CustomShortcuts.uniqueImageFileName(name: "parrot", ext: "gif", taken: ["Parrot.gif", "parrot-2.gif"]), "parrot-3.gif")
    }

    func testImportAndDelete() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let images = tmp.appendingPathComponent("images")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let src = tmp.appendingPathComponent("Pic.JPEG")
        try Data([1, 2, 3]).write(to: src)
        XCTAssertEqual(try CustomShortcuts.importImage(from: src, name: "pic", into: images), "pic.jpg")
        XCTAssertEqual(try CustomShortcuts.importImage(from: src, name: "pic", into: images), "pic-2.jpg")
        let big = tmp.appendingPathComponent("big.png")
        try Data(count: CustomShortcuts.maxImageBytes + 1).write(to: big)
        XCTAssertThrowsError(try CustomShortcuts.importImage(from: big, name: "big", into: images)) {
            XCTAssertEqual($0 as? CustomShortcuts.ImportError, .tooLarge)
        }
        let txt = tmp.appendingPathComponent("a.txt")
        try Data([1]).write(to: txt)
        XCTAssertThrowsError(try CustomShortcuts.importImage(from: txt, name: "a", into: images))
        // Kept while another entry uses it, deleted once nothing does.
        let others = [CustomEntry(name: "other", kind: .image("pic.jpg"))]
        CustomShortcuts.deleteImageIfUnused("pic.jpg", entries: others, dir: images)
        XCTAssertTrue(FileManager.default.fileExists(atPath: images.appendingPathComponent("pic.jpg").path))
        CustomShortcuts.deleteImageIfUnused("pic.jpg", entries: [], dir: images)
        XCTAssertFalse(FileManager.default.fileExists(atPath: images.appendingPathComponent("pic.jpg").path))
        try? FileManager.default.removeItem(at: tmp)
    }
}
