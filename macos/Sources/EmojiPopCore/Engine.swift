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

/// A row in the suggestions: a built-in emoji (index into the database) or one of
/// the user's shortcuts (index into `Ctx.custom`).
public enum Match: Equatable {
    case builtin(Int)
    case custom(Int)
}

public enum InsertKind: Equatable {
    /// Built-in or custom emoji: typed.
    case emoji
    /// A snippet: typed when it's one short line, else pasted (CustomShortcuts.shouldPaste).
    case text
    /// An image file name in the images folder: pasted.
    case image
}

public struct Commit: Equatable {
    /// Characters to delete before typing: the colon and the query.
    public let backspaces: Int
    /// The emoji or snippet text, or the image file name.
    public let text: String
    /// Key in `usage`: the emoji's name, or `custom:<name>`.
    public let name: String
    public let kind: InsertKind

    public init(backspaces: Int, text: String, name: String, kind: InsertKind = .emoji) {
        self.backspaces = backspaces
        self.text = text
        self.name = name
        self.kind = kind
    }
}

public struct Ctx {
    public let db: [Emoji]
    public let usage: [String: UInt32]
    public let skinTone: Int
    public let minQuery: Int
    /// The user's shortcuts that can be offered (image entries with a missing file left out).
    public let custom: [CustomEntry]
    /// False in skipped apps and sites, where only custom entries are offered.
    public let builtins: Bool
    /// First aliases of emoji the user hid: never suggested, and `:name:` types through.
    public let hidden: Set<String>
    /// First aliases of emoji suggested first when the query starts one of their names.
    public let preferred: Set<String>
    /// Opens and closes a name (`:` by default).
    public let trigger: Character

    public init(db: [Emoji], usage: [String: UInt32], skinTone: Int, minQuery: Int,
                custom: [CustomEntry] = [], builtins: Bool = true, hidden: Set<String> = [], preferred: Set<String> = [],
                trigger: Character = ":") {
        self.hidden = hidden
        self.preferred = preferred
        self.trigger = trigger
        self.db = db
        self.usage = usage
        self.skinTone = skinTone
        self.minQuery = minQuery
        self.custom = custom
        self.builtins = builtins
    }
}

public struct Engine {
    private var active = false
    public private(set) var query = ""
    private var prevWordChar = false
    /// The word typed since the last boundary, lowercased, for text expansion. nil while unknown
    /// (inside a trigger token, or after deleting past its start).
    private var word: String? = ""
    private var dismissed = false
    public private(set) var matches: [Match] = []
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
        word = ""
    }

    private mutating func refresh(_ ctx: Ctx) {
        matches = query.count >= minChars ? Engine.search(query, ctx) : []
        sel = 0
    }

    /// Your shortcuts first (best first, ties in the user's order), then built-in emoji; 7 rows in all.
    public static func search(_ query: String, _ ctx: Ctx) -> [Match] {
        let limit = EngineConst.maxRows
        var out = EmojiData.searchCustom(ctx.custom, query, usage: ctx.usage, limit: limit).map(Match.custom)
        if ctx.builtins && out.count < limit {
            out += EmojiData.search(ctx.db, query, usage: ctx.usage, hidden: ctx.hidden, preferred: ctx.preferred,
                                       limit: limit - out.count).map(Match.builtin)
        }
        return out
    }

    private mutating func commit(_ m: Match, _ ctx: Ctx) -> Commit {
        let backspaces = query.unicodeScalars.count + 1
        let c: Commit
        switch m {
        case .builtin(let idx):
            let e = ctx.db[idx]
            c = Commit(backspaces: backspaces, text: EmojiData.withSkinTone(e, ctx.skinTone), name: e.name)
        case .custom(let idx):
            let e = ctx.custom[idx]
            switch e.kind {
            case .emoji(let s): c = Commit(backspaces: backspaces, text: s, name: e.usageKey, kind: .emoji)
            case .text(let s): c = Commit(backspaces: backspaces, text: s, name: e.usageKey, kind: .text)
            case .image(let f): c = Commit(backspaces: backspaces, text: f, name: e.usageKey, kind: .image)
            }
        }
        reset()
        return c
    }

    /// Text expansion: the current word is an expanding shortcut's whole name. The last key is
    /// swallowed and the letters typed before it are deleted.
    private mutating func expand(_ ctx: Ctx) -> Commit? {
        guard let w = word, !w.isEmpty, let idx = ctx.custom.firstIndex(where: { $0.expand && $0.name == w }) else { return nil }
        let e = ctx.custom[idx]
        let backspaces = w.unicodeScalars.count - 1
        word = ""
        prevWordChar = false
        switch e.kind {
        case .emoji(let s): return Commit(backspaces: backspaces, text: s, name: e.usageKey, kind: .emoji)
        case .text(let s): return Commit(backspaces: backspaces, text: s, name: e.usageKey, kind: .text)
        case .image(let f): return Commit(backspaces: backspaces, text: f, name: e.usageKey, kind: .image)
        }
    }

    /// Commit the row at `row`, as when it's clicked.
    public mutating func pick(_ row: Int, _ ctx: Ctx) -> Commit? {
        guard visible, row >= 0, row < matches.count, Engine.valid(matches[row], ctx) else { return nil }
        return commit(matches[row], ctx)
    }

    /// Whether a match still points at an entry in `ctx` (the shortcut list can change between keys).
    static func valid(_ m: Match, _ ctx: Ctx) -> Bool {
        switch m {
        case .builtin(let i): return i < ctx.db.count
        case .custom(let i): return i < ctx.custom.count
        }
    }

    public mutating func key(_ key: Key, _ ctx: Ctx) -> (Verdict, Commit?) {
        minQuery = ctx.minQuery
        if !matches.allSatisfy({ Engine.valid($0, ctx) }) { refresh(ctx) }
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
        case .char(let t) where t == ctx.trigger:
            word = nil
            if active && !query.isEmpty {
                if let idx = ctx.custom.firstIndex(where: { $0.name == query }) {
                    return (.swallow, commit(.custom(idx), ctx))
                }
                if ctx.builtins, let idx = EmojiData.exactVisible(ctx.db, query, hidden: ctx.hidden) {
                    return (.swallow, commit(.builtin(idx), ctx))
                }
                // "12:30:45" or a word that isn't a shortcode: don't start a new token.
                reset()
                prevWordChar = true
            } else if prevWordChar {
                word = "" // "word:" — the trigger is a boundary
            } else {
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
            let wasActive = active
            let w = word
            reset()
            prevWordChar = c.isLetter || c.isNumber
            if EmojiData.isShortcodeChar(c) && !wasActive {
                word = w.map { $0 + c.lowercased() }
                if let expanded = expand(ctx) { return (.swallow, expanded) }
            } else {
                word = "" // a boundary
            }
        case .backspace:
            if active {
                if query.isEmpty {
                    reset()
                    word = nil // what's before the deleted trigger is unknown
                } else {
                    query.removeLast()
                    refresh(ctx)
                }
            } else {
                prevWordChar = false
                if let w = word, !w.isEmpty { word = String(w.dropLast()) } else { word = nil }
            }
        default:
            reset()
        }
        return (.pass, nil)
    }
}
