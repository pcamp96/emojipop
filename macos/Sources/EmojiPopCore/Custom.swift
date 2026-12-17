// "Your shortcuts": the user's own names for emoji, text snippets and images.
// Spec: design/custom-shortcuts.md (shared with the Windows app).

import Foundation

public struct CustomEntry: Equatable, Codable {
    public enum Kind: Equatable {
        case emoji(String)
        case text(String)
        /// A file name inside the images folder next to settings.json.
        case image(String)
    }

    public var name: String
    public var kind: Kind
    /// Text expansion: typing the name as a whole word inserts it, no trigger needed.
    public var expand: Bool

    public init(name: String, kind: Kind, expand: Bool = false) {
        self.name = name
        self.kind = kind
        self.expand = expand
    }

    /// Key for this entry's count in `usage`.
    public var usageKey: String { "custom:\(name)" }

    enum CodingKeys: String, CodingKey { case name, emoji, text, image, expand }

    /// Decodes one entry; throws if it has no valid name or not exactly one of emoji/text/image.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawName = try c.decode(String.self, forKey: .name)
        guard let name = CustomShortcuts.normalizeName(rawName) else {
            throw DecodingError.dataCorruptedError(forKey: .name, in: c, debugDescription: "invalid name")
        }
        let emoji = try? c.decode(String.self, forKey: .emoji)
        let text = try? c.decode(String.self, forKey: .text)
        let image = try? c.decode(String.self, forKey: .image)
        let kinds: [Kind] = [emoji.map(Kind.emoji), text.map(Kind.text), image.map(Kind.image)].compactMap { $0 }
        guard kinds.count == 1 else {
            throw DecodingError.dataCorruptedError(forKey: .name, in: c, debugDescription: "needs exactly one of emoji, text, image")
        }
        if case .emoji(let e) = kinds[0], e.isEmpty { throw DecodingError.dataCorruptedError(forKey: .emoji, in: c, debugDescription: "empty") }
        if case .image(let f) = kinds[0], !CustomShortcuts.isPlainFileName(f) {
            throw DecodingError.dataCorruptedError(forKey: .image, in: c, debugDescription: "bad file name")
        }
        self.name = name
        self.kind = kinds[0]
        self.expand = (try? c.decode(Bool.self, forKey: .expand)) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        switch kind {
        case .emoji(let e): try c.encode(e, forKey: .emoji)
        case .text(let t): try c.encode(t, forKey: .text)
        case .image(let f): try c.encode(f, forKey: .image)
        }
        if expand { try c.encode(true, forKey: .expand) } // left out when false
    }
}

public enum CustomShortcuts {
    public static let maxNameLength = 40
    /// Text longer than this, or with a line break, is pasted instead of typed.
    public static let maxTypedText = 200
    public static let maxImageBytes = 10 * 1024 * 1024
    public static let imageExtensions = ["png", "jpg", "jpeg", "gif"]

    /// `:LoL:` → `lol` (also with the trigger character, `;lol;`). Nil if empty, too long, or has
    /// characters a shortcode can't have.
    public static func normalizeName(_ raw: String, trigger: Character = ":") -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let f = s.first, f == ":" || f == trigger { s.removeFirst() }
        if let l = s.last, l == ":" || l == trigger { s.removeLast() }
        s = s.lowercased()
        guard !s.isEmpty, s.count <= maxNameLength, s.allSatisfy(EmojiData.isShortcodeChar) else { return nil }
        return s
    }

    /// Why a typed shortcode can't be saved, or nil if it can. `existing` excludes the entry being edited.
    public static func nameProblem(_ raw: String, existing: [String], trigger: Character = ":") -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let marks = CharacterSet(charactersIn: ":" + String(trigger))
        if t.trimmingCharacters(in: marks).isEmpty { return "Enter a shortcode." }
        guard let n = normalizeName(t, trigger: trigger) else {
            if t.trimmingCharacters(in: marks).count > maxNameLength { return "Use at most \(maxNameLength) characters." }
            return "Use only letters, digits, _ + and -."
        }
        if existing.contains(where: { $0.caseInsensitiveCompare(n) == .orderedSame }) { return ":\(n): is already one of your shortcuts." }
        return nil
    }

    public enum EmojiResolution: Equatable {
        case emoji(String)
        case unknownName(String)
        case invalid
        case empty
    }

    /// The emoji field accepts an emoji or an existing shortcode (`joy`, `:joy:`), resolved to its emoji.
    public static func resolveEmoji(_ input: String, db: [Emoji], trigger: Character = ":") -> EmojiResolution {
        let t = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return .empty }
        if t.allSatisfy({ EmojiData.isShortcodeChar($0) || $0 == ":" || $0 == trigger }) {
            guard let n = normalizeName(t, trigger: trigger) else { return .invalid }
            if let i = EmojiData.exact(db, n) { return .emoji(db[i].ch) }
            return .unknownName(n)
        }
        return t.allSatisfy(isEmojiCharacter) ? .emoji(t) : .invalid
    }

    static func isEmojiCharacter(_ c: Character) -> Bool {
        guard let first = c.unicodeScalars.first else { return false }
        if first.properties.isEmojiPresentation { return true }
        // Text-default emoji (☝, ❤) count when followed by VS16, a skin tone, or as part of a sequence.
        return first.properties.isEmoji && c.unicodeScalars.count > 1
    }

    /// Text is typed when it's one short line; otherwise it's pasted.
    public static func shouldPaste(_ text: String) -> Bool {
        text.contains(where: { $0.isNewline }) || text.count > maxTypedText
    }

    /// First line of a snippet, for previews.
    public static func firstLine(_ text: String) -> String {
        let line = text.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline }).first.map(String.init) ?? ""
        return line
    }

    static func isPlainFileName(_ f: String) -> Bool {
        !f.isEmpty && !f.contains("/") && !f.contains("\\") && f != "." && f != ".." && !f.hasPrefix(".")
    }

    /// `PNG` → `png`, `jpeg` → `jpg`; nil if not an allowed image type.
    public static func imageExtension(for fileName: String) -> String? {
        let ext = (fileName as NSString).pathExtension.lowercased()
        guard imageExtensions.contains(ext) else { return nil }
        return ext == "jpeg" ? "jpg" : ext
    }

    /// `<name>.<ext>`, or `<name>-2.<ext>`, `-3`… if taken.
    public static func uniqueImageFileName(name: String, ext: String, taken: Set<String>) -> String {
        let lowerTaken = Set(taken.map { $0.lowercased() })
        var candidate = "\(name).\(ext)"
        var n = 2
        while lowerTaken.contains(candidate.lowercased()) {
            candidate = "\(name)-\(n).\(ext)"
            n += 1
        }
        return candidate
    }

    public enum ImportError: Error, Equatable, CustomStringConvertible {
        case unsupportedType
        case tooLarge
        case unreadable

        public var description: String {
            switch self {
            case .unsupportedType: return "Choose a PNG, JPEG or GIF image."
            case .tooLarge: return "That image is over 10 MB. Choose a smaller one."
            case .unreadable: return "That file couldn't be read."
            }
        }
    }

    /// Copies an image into the images folder as `<name>.<ext>` and returns the stored file name.
    public static func importImage(from source: URL, name: String, into dir: URL) throws -> String {
        guard let ext = imageExtension(for: source.lastPathComponent) else { throw ImportError.unsupportedType }
        let attrs = try? FileManager.default.attributesOfItem(atPath: source.path)
        guard let size = (attrs?[.size] as? NSNumber)?.intValue else { throw ImportError.unreadable }
        guard size <= maxImageBytes else { throw ImportError.tooLarge }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let taken = Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
        let file = uniqueImageFileName(name: name, ext: ext, taken: taken)
        do {
            try FileManager.default.copyItem(at: source, to: dir.appendingPathComponent(file))
        } catch {
            throw ImportError.unreadable
        }
        return file
    }

    /// Deletes an image file unless another entry still uses it.
    public static func deleteImageIfUnused(_ file: String, entries: [CustomEntry], dir: URL) {
        guard isPlainFileName(file) else { return }
        let used = entries.contains { if case .image(let f) = $0.kind { return f.caseInsensitiveCompare(file) == .orderedSame } else { return false } }
        if !used { try? FileManager.default.removeItem(at: dir.appendingPathComponent(file)) }
    }
}
