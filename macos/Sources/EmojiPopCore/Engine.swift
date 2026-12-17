// The typing state machine: watches keys after a `:` and decides when to show
// suggestions, which keys to swallow, and what to replace. No AppKit in here.
// A port of src/engine.rs; keep the two in step.

import Foundation

public enum EngineConst {
    /// Default shortcode characters typed before the popup appears (`:` + 2).
    public static let minQuery = 2
    public static let maxQuery = 40
    public static let maxRows = 7
}

public enum Key: Equatable {
    case char(Character)
    case backspace
    case up
    case down
    /// Tab or Return.
    case accept
    case escape
    /// Arrows left/right, Home, Delete, F-keys...: the caret may have moved.
    case other
    /// Command/Control combinations.
    case shortcut
}

public enum Verdict: Equatable {
    case pass
    case swallow
}

public struct Commit: Equatable {
    /// Characters to delete before typing: the colon and the query.
    public let backspaces: Int
    public let text: String
    public let name: String
}

public struct Ctx {
    public let db: [Emoji]
    public let usage: [String: UInt32]
    public let skinTone: Int
    public let minQuery: Int

    public init(db: [Emoji], usage: [String: UInt32], skinTone: Int, minQuery: Int) {
        self.db = db
        self.usage = usage
        self.skinTone = skinTone
        self.minQuery = minQuery
    }
}

public struct Engine {
    private var active = false
    public private(set) var query = ""
    private var prevWordChar = false
    private var dismissed = false
    public private(set) var matches: [Int] = []
    public private(set) var sel = 0
    /// Characters before suggestions show; 0 means EngineConst.minQuery.
    private var minQuery = 0
    /// Increments for every new `:` so the UI knows when to find the caret again.
    public private(set) var token: UInt64 = 0

    public init() {}

    private var minChars: Int { minQuery == 0 ? EngineConst.minQuery : minQuery }

    public var visible: Bool {
        active && !dismissed && query.count >= minChars && !matches.isEmpty
    }

    /// Forget the current token, e.g. after a click or an app switch.
    public mutating func reset() {
        active = false
        query = ""
        dismissed = false
        matches = []
        sel = 0
        prevWordChar = false
    }

    private mutating func refresh(_ ctx: Ctx) {
        matches = query.count >= minChars
            ? EmojiData.search(ctx.db, query, usage: ctx.usage, limit: EngineConst.maxRows)
            : []
        sel = 0
    }

    private mutating func commit(_ idx: Int, _ ctx: Ctx) -> Commit {
        let e = ctx.db[idx]
        let c = Commit(
            backspaces: query.unicodeScalars.count + 1,
            text: EmojiData.withSkinTone(e, ctx.skinTone),
            name: e.name
        )
        reset()
        return c
    }

    /// Commit the row at `row`, as when it's clicked.
    public mutating func pick(_ row: Int, _ ctx: Ctx) -> Commit? {
        guard visible, row >= 0, row < matches.count else { return nil }
        return commit(matches[row], ctx)
    }

    public mutating func key(_ key: Key, _ ctx: Ctx) -> (Verdict, Commit?) {
        minQuery = ctx.minQuery
        if visible {
            switch key {
            case .up:
                sel = (sel + matches.count - 1) % matches.count
                return (.swallow, nil)
            case .down:
                sel = (sel + 1) % matches.count
                return (.swallow, nil)
            case .accept:
                return (.swallow, commit(matches[sel], ctx))
            case .escape:
                dismissed = true
                return (.swallow, nil)
            default:
                break
            }
        }
        switch key {
        case .char(":"):
            if active && !query.isEmpty {
                if let idx = EmojiData.exact(ctx.db, query) {
                    return (.swallow, commit(idx, ctx))
                }
                // "12:30:45" or a word that isn't a shortcode: don't start a new token.
                reset()
                prevWordChar = true
            } else if !prevWordChar {
                active = true
                query = ""
                dismissed = false
                matches = []
                token &+= 1
            }
        case .char(let c) where active && EmojiData.isShortcodeChar(c):
            query.append(Character(c.lowercased()))
            if query.count > EngineConst.maxQuery {
                reset()
            } else {
                refresh(ctx)
            }
        case .char(let c):
            reset()
            prevWordChar = c.isLetter || c.isNumber
        case .backspace:
            if active {
                if query.isEmpty {
                    reset()
                } else {
                    query.removeLast()
                    refresh(ctx)
                }
            } else {
                prevWordChar = false
            }
        default:
            reset()
        }
        return (.pass, nil)
    }
}
