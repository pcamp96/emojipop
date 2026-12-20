// Settings and usage counts, kept in ~/Library/Application Support/EmojiPop/settings.json.
// Same JSON field names as src/settings.rs. App entries are bundle IDs or app names
// instead of .exe names.

import Foundation

public struct Settings: Codable, Equatable {
    /// Apps and sites with their own `:emoji:` picker, where EmojiPop stays out of the way.
    public static let defaultExcluded = [
        "com.tinyspeck.slackmacgap", "com.hnc.discord", "slack.com", "discord.com", "x.com", "twitter.com",
    ]

    public var enabled = true
    /// 0 = default yellow, 1-5 = light to dark.
    public var skinTone = 0
    /// Letters typed after the colon before suggestions appear (1-3).
    public var minChars = 2
    /// Bundle IDs (`com.tinyspeck.slackmacgap`), app names (`Slack`) and website domains (`x.com`).
    public var excluded = Settings.defaultExcluded
    public var welcomed = false
    public var usage: [String: UInt32] = [:]
    /// Your shortcuts, in the user's order (design/custom-shortcuts.md).
    public var custom: [CustomEntry] = []
    /// In skipped apps and sites, still offer the user's own shortcuts (only those).
    public var customInSkipped = true
    /// nil = not asked yet, true = check for updates once a day, false = never (design/update-check.md).
    public var updateCheck: Bool?
    /// Unix seconds of the last update check attempt.
    public var lastUpdateCheck: Int64 = 0
    /// The newest version the user was already notified about.
    public var notifiedVersion = ""
    /// First aliases of emoji hidden from suggestions, sorted, no duplicates (design/emoji-browser.md).
    /// Unknown names are kept but ignored.
    public var hidden: [String] = []
    /// First aliases of emoji suggested first: when what you type starts one of their names, they come
    /// before the others (design/emoji-browser.md). Sorted, no duplicates; never also in `hidden`.
    public var preferred: [String] = []
    /// The character that starts (and closes) a name. One of `triggers`; anything else loads as `:`.
    public var trigger = ":"

    /// Offered under "Start suggestions with". Characters that can be part of a name aren't.
    public static let triggers = [":", ";", "\\", "`"]

    public var triggerChar: Character { Settings.triggers.contains(trigger) ? Character(trigger) : ":" }

    public init() {}

    /// Hides or shows an emoji by its first alias, keeping `hidden` sorted and unique.
    public mutating func setHidden(_ name: String, _ on: Bool) {
        var set = Set(hidden)
        if on { set.insert(name) } else { set.remove(name) }
        hidden = set.sorted()
        if on { preferred.removeAll { $0 == name } }
    }

    /// Marks an emoji to be suggested first, or not, keeping `preferred` sorted and unique.
    /// Suggesting a hidden emoji first shows it again.
    public mutating func setPreferred(_ name: String, _ on: Bool) {
        var set = Set(preferred)
        if on { set.insert(name) } else { set.remove(name) }
        preferred = set.sorted()
        if on { hidden.removeAll { $0 == name } }
    }

    enum CodingKeys: String, CodingKey {
        case enabled, skinTone = "skin_tone", minChars = "min_chars", excluded, welcomed, usage, custom
        case customInSkipped = "custom_in_skipped"
        case updateCheck = "update_check", lastUpdateCheck = "last_update_check", notifiedVersion = "notified_version"
        case hidden, preferred, trigger
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(skinTone, forKey: .skinTone)
        try c.encode(minChars, forKey: .minChars)
        try c.encode(excluded, forKey: .excluded)
        try c.encode(welcomed, forKey: .welcomed)
        try c.encode(usage, forKey: .usage)
        try c.encode(custom, forKey: .custom)
        try c.encode(customInSkipped, forKey: .customInSkipped)
        try c.encode(updateCheck, forKey: .updateCheck) // null while not asked, as on Windows
        try c.encode(lastUpdateCheck, forKey: .lastUpdateCheck)
        try c.encode(notifiedVersion, forKey: .notifiedVersion)
        try c.encode(hidden, forKey: .hidden)
        try c.encode(preferred, forKey: .preferred)
        try c.encode(trigger, forKey: .trigger)
    }

    // Missing or malformed fields fall back to defaults, like serde(default).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? d.enabled
        skinTone = (try? c.decode(Int.self, forKey: .skinTone)) ?? d.skinTone
        minChars = (try? c.decode(Int.self, forKey: .minChars)) ?? d.minChars
        excluded = (try? c.decode([String].self, forKey: .excluded)) ?? d.excluded
        welcomed = (try? c.decode(Bool.self, forKey: .welcomed)) ?? d.welcomed
        usage = (try? c.decode([String: UInt32].self, forKey: .usage)) ?? d.usage
        customInSkipped = (try? c.decode(Bool.self, forKey: .customInSkipped)) ?? d.customInSkipped
        updateCheck = (try? c.decodeIfPresent(Bool.self, forKey: .updateCheck)) ?? nil
        lastUpdateCheck = (try? c.decode(Int64.self, forKey: .lastUpdateCheck)) ?? d.lastUpdateCheck
        notifiedVersion = (try? c.decode(String.self, forKey: .notifiedVersion)) ?? d.notifiedVersion
        hidden = Array(Set((try? c.decode([String].self, forKey: .hidden)) ?? [])).sorted()
        let hiddenSet = Set(hidden)
        preferred = Array(Set((try? c.decode([String].self, forKey: .preferred)) ?? []).subtracting(hiddenSet)).sorted()
        let t = (try? c.decode(String.self, forKey: .trigger)) ?? d.trigger
        trigger = Settings.triggers.contains(t) ? t : ":"
        // Invalid entries are skipped one by one; the first of two with the same name wins.
        var entries: [CustomEntry] = []
        if var list = try? c.nestedUnkeyedContainer(forKey: .custom) {
            while !list.isAtEnd {
                if let e = try? list.decode(CustomEntry.self) {
                    if !entries.contains(where: { $0.name == e.name }) { entries.append(e) }
                } else {
                    _ = try? list.decode(Skip.self)
                }
            }
        }
        custom = entries
    }

    /// Consumes one element of any type.
    private struct Skip: Decodable {
        init(from decoder: Decoder) throws {}
    }

    public var clampedMinChars: Int { min(max(minChars, 1), 3) }
    public var clampedSkinTone: Int { min(max(skinTone, 0), 5) }

    public static func load(from url: URL) -> Settings {
        guard let data = try? Data(contentsOf: url),
              let s = try? JSONDecoder().decode(Settings.self, from: data) else { return Settings() }
        return s
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(self).write(to: url, options: .atomic)
    }
}

/// What an exclusion entry refers to, normalized.
public enum Rule: Equatable {
    /// A bundle identifier, lowercased.
    case bundleID(String)
    /// An app's name (`slack`), lowercased; matches the app's display or executable name.
    case appName(String)
    /// A website host without `www.`.
    case site(String)
}

public enum Rules {
    // First labels of reverse-DNS bundle IDs, and the usual last labels of websites,
    // to tell `com.hnc.Discord` from `app.slack.com`.
    static let reverseDNSStarts: Set<String> = [
        "com", "org", "net", "edu", "gov", "io", "me", "dev", "app", "co", "ai", "us", "uk", "de", "fr", "nl", "ch",
        "se", "no", "dk", "fi", "it", "es", "jp", "cn", "ru", "ca", "au", "at", "be", "br", "pl", "cz", "info", "tv",
        "eu", "md", "is", "in", "sh", "xyz", "so", "fm", "ly", "cc", "to", "ws", "im", "pro", "tech", "studio",
    ]
    static let siteEndings: Set<String> = [
        "com", "org", "net", "edu", "gov", "io", "me", "dev", "app", "co", "ai", "us", "uk", "de", "fr", "nl", "ch",
        "se", "no", "dk", "fi", "it", "es", "jp", "cn", "ru", "ca", "au", "at", "be", "br", "pl", "cz", "info", "tv",
        "eu", "is", "in", "sh", "xyz", "so", "fm", "ly", "cc", "to", "ws", "im", "pro", "tech", "studio", "gg",
        "social", "chat", "site", "online", "blog", "news", "page", "link", "local", "localhost",
    ]

    static func looksLikeBundleID(_ e: String) -> Bool {
        let labels = e.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count >= 3, labels.allSatisfy({ !$0.isEmpty }), let first = labels.first, let last = labels.last
        else { return false }
        // No website starts with "com." and friends.
        if ["com", "org", "net", "edu", "gov"].contains(first) { return true }
        return reverseDNSStarts.contains(first) && !siteEndings.contains(last)
    }

    /// Parses what the user typed: `Slack`, `Slack.app`, `com.tinyspeck.slackmacgap`,
    /// `x.com`, `https://www.X.com/home`. Old Windows entries (`slack.exe`) become app names.
    public static func parse(_ entry: String) -> Rule? {
        let e = entry.trimmingCharacters(in: .whitespaces).lowercased()
        if e.isEmpty { return nil }
        if e.hasSuffix(".app") || e.hasSuffix(".exe") {
            let name = String(e.dropLast(4)).trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : .appName(name)
        }
        if !e.contains(".") && !e.contains("/") {
            // App names can contain spaces ("Google Chrome").
            return .appName(e)
        }
        if e.contains(where: { $0.isWhitespace }) { return nil }
        if !e.contains("/") && !e.contains(":") && looksLikeBundleID(e) {
            return .bundleID(e)
        }
        guard let host = hostOf(e) else { return nil }
        return host.contains(".") ? .site(host) : .appName(host)
    }

    /// The entry as it should be stored: bundle IDs and hosts normalized, app names as typed.
    public static func normalizedEntry(_ entry: String) -> String? {
        switch parse(entry) {
        case .bundleID(let id): return id
        case .site(let h): return h
        case .appName:
            var t = entry.trimmingCharacters(in: .whitespaces)
            if t.lowercased().hasSuffix(".app") { t = String(t.dropLast(4)) }
            return t
        case nil: return nil
        }
    }

    /// Host part of a URL or address-bar text, without `www.`.
    public static func hostOf(_ url: String) -> String? {
        var s = url.trimmingCharacters(in: .whitespaces).lowercased()
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        guard var host = s.split(omittingEmptySubsequences: false, whereSeparator: { "/?#".contains($0) }).first.map(String.init)
        else { return nil }
        if let at = host.lastIndex(of: "@") { host = String(host[host.index(after: at)...]) }
        host = host.split(separator: ":", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        if host.isEmpty || host.contains(where: { $0.isWhitespace }) { return nil }
        return host
    }

    public static func siteMatches(_ host: String, _ ruleHost: String) -> Bool {
        host == ruleHost || host.hasSuffix("." + ruleHost)
    }

    /// Whether an app is excluded by any rule.
    public static func appMatches(_ rules: [Rule], bundleID: String?, names: [String]) -> Bool {
        let id = bundleID?.lowercased()
        let lowered = names.map { $0.lowercased() }
        return rules.contains { r in
            switch r {
            case .bundleID(let b): return b == id
            case .appName(let n): return lowered.contains(n)
            case .site: return false
            }
        }
    }
}
