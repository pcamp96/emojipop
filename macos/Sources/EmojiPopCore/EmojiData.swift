// Emoji database (GitHub's gemoji list, MIT) and shortcode search.
// A port of src/data.rs; keep the two in step.

import Foundation

public struct Emoji {
    public let ch: String
    /// gemoji's description ("face with tears of joy") and category ("Smileys & Emotion").
    public let description: String
    public let category: String
    public let aliases: [String]
    public let tags: [String]
    public let words: [String]
    public let skinTones: Bool

    public var name: String { aliases[0] }
}

private struct RawEmoji: Decodable {
    let emoji: String
    let description: String
    let category: String?
    let aliases: [String]
    let tags: [String]?
    let skin_tones: Bool?
}

public enum EmojiData {
    /// Parses gemoji's emoji.json.
    public static func load(_ json: Data) throws -> [Emoji] {
        let raw = try JSONDecoder().decode([RawEmoji].self, from: json)
        return raw.filter { !$0.aliases.isEmpty }.map { r in
            Emoji(
                ch: r.emoji,
                description: r.description,
                category: r.category ?? "",
                aliases: r.aliases,
                tags: r.tags ?? [],
                words: r.description.lowercased()
                    .split(whereSeparator: { !($0.isLetter || $0.isNumber) })
                    .map(String.init),
                skinTones: r.skin_tones ?? false
            )
        }
    }

    /// Characters that can appear in a shortcode after the opening colon.
    public static func isShortcodeChar(_ c: Character) -> Bool {
        guard c.isASCII else { return false }
        return c.isLetter || c.isNumber || c == "_" || c == "+" || c == "-"
    }

    /// Score of one shortcode against the query: exact, prefix, a later segment, or contains.
    static func aliasScore(_ a: String, _ q: String, separators: Set<Character> = ["_"]) -> Int {
        if a == q { return 1000 }
        if a.hasPrefix(q) { return 800 - min(a.utf8.count - q.utf8.count, 100) }
        if a.split(omittingEmptySubsequences: false, whereSeparator: { separators.contains($0) }).dropFirst().contains(where: { $0.hasPrefix(q) }) {
            return 600 - min(a.utf8.count, 100)
        }
        if q.utf8.count >= 3 && a.contains(q) { return 200 }
        return 0
    }

    static func score(_ e: Emoji, _ q: String) -> Int {
        var best = 0
        for a in e.aliases {
            best = max(best, aliasScore(a, q))
        }
        if best < 500 {
            for t in e.tags {
                if t == q {
                    best = max(best, 500)
                } else if t.hasPrefix(q) {
                    best = max(best, 400)
                }
            }
        }
        if best < 300 && e.words.contains(where: { $0.hasPrefix(q) }) {
            best = 300
        }
        return best
    }

    /// Best matches for `query`, most relevant first. `usage` boosts emoji the user picks often.
    /// Hidden emoji (by first alias) are left out. Preferred emoji come first when the query starts
    /// one of their names (`swe` and `sweat` for sweat_smile, not `smile`); among them, the usual order.
    public static func search(_ db: [Emoji], _ query: String, usage: [String: UInt32], hidden: Set<String> = [],
                              preferred: Set<String> = [], limit: Int) -> [Int] {
        if query.isEmpty { return [] }
        var hits: [(Bool, Int, Int)] = []
        for (i, e) in db.enumerated() {
            let s = hidden.contains(e.name) ? 0 : score(e, query)
            if s > 0 {
                let used = Int(min(usage[e.name] ?? 0, 40))
                let first = preferred.contains(e.name) && e.aliases.contains { $0.hasPrefix(query) }
                hits.append((first, s + used * 8, i))
            }
        }
        hits.sort { $0.0 != $1.0 ? $0.0 : $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }
        return hits.prefix(limit).map { $0.2 }
    }

    /// Custom entries matching `query`, best first; ties keep the user's order.
    public static func searchCustom(_ custom: [CustomEntry], _ query: String, usage: [String: UInt32], limit: Int) -> [Int] {
        if query.isEmpty { return [] }
        var hits: [(Int, Int)] = []
        for (i, c) in custom.enumerated() {
            let s = aliasScore(c.name, query, separators: ["_", "-"])
            if s > 0 {
                let used = Int(min(usage[c.usageKey] ?? 0, 40))
                hits.append((s + used * 8, i))
            }
        }
        hits.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
        return hits.prefix(limit).map { $0.1 }
    }

    /// The emoji whose shortcode is exactly `query`, for `:fire:`-style completion.
    public static func exact(_ db: [Emoji], _ query: String) -> Int? {
        db.firstIndex { $0.aliases.contains(query) }
    }

    /// `exact`, leaving out hidden emoji: what `:name:` with the closing colon inserts.
    public static func exactVisible(_ db: [Emoji], _ query: String, hidden: Set<String>) -> Int? {
        guard let i = exact(db, query), !hidden.contains(db[i].name) else { return nil }
        return i
    }

    /// The emoji browser's search: every word of `query` (colons ignored) must match a shortcode, a tag
    /// or a word of the description, scored like the popup (no usage boost). Best first; empty → nothing.
    public static func browse(_ db: [Emoji], _ query: String) -> [Int] {
        let terms = query.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == ":" }).map(String.init)
        if terms.isEmpty { return [] }
        var hits: [(Int, Int)] = []
        for (i, e) in db.enumerated() {
            var total = 0
            var all = true
            for t in terms {
                let s = score(e, t)
                if s == 0 { all = false; break }
                total += s
            }
            if all { hits.append((total, i)) }
        }
        hits.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
        return hits.map { $0.1 }
    }

    /// gemoji's categories in their order.
    public static func categories(_ db: [Emoji]) -> [String] {
        var out: [String] = []
        for e in db where !out.contains(e.category) { out.append(e.category) }
        return out
    }

    /// Applies a Fitzpatrick skin tone (1-5) to an emoji that supports one.
    public static func withSkinTone(_ e: Emoji, _ tone: Int) -> String {
        if tone == 0 || tone > 5 || !e.skinTones { return e.ch }
        let modifier = Unicode.Scalar(0x1F3FA + UInt32(tone))!
        var scalars = Array(e.ch.unicodeScalars)
        guard !scalars.isEmpty else { return e.ch }
        let first = scalars.removeFirst()
        if scalars.first == "\u{FE0F}" { scalars.removeFirst() }
        var out = String.UnicodeScalarView()
        out.append(first)
        out.append(modifier)
        out.append(contentsOf: scalars)
        return String(out)
    }
}
