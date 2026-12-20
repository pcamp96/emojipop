// The opt-in update check: parsing the one static file it fetches, comparing
// versions, and building download URLs. Spec: design/update-check.md.

import Foundation

public struct AppVersion: Comparable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    /// `0.4.1` only: three groups of 1-4 ASCII digits. `v0.4.1`, `0.4`, `0.4.1-beta`, `1.2.3.4` are rejected.
    public init?(_ s: String) {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var nums: [Int] = []
        for p in parts {
            guard (1...4).contains(p.count), p.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(p) else { return nil }
            nums.append(n)
        }
        (major, minor, patch) = (nums[0], nums[1], nums[2])
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }

    public static func == (a: AppVersion, b: AppVersion) -> Bool {
        (a.major, a.minor, a.patch) == (b.major, b.minor, b.patch)
    }
}

public enum UpdateCheck {
    public static let feedURL = URL(string: "https://emojipop.campanale.me/version.json")!
    public static let maxBytes = 4096
    public static let interval: Int64 = 24 * 60 * 60
    public static let userAgent = "EmojiPop"

    /// The version in `{"version": "0.4.1"}`; nil for anything else (too big, not JSON, bad version).
    public static func parseFeed(_ data: Data) -> AppVersion? {
        guard data.count <= maxBytes,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let v = obj["version"] as? String else { return nil }
        return AppVersion(v)
    }

    /// Whether a check is due: at most once per 24 hours. A last check in the future
    /// (the clock was set back) counts as due.
    public static func isDue(lastCheck: Int64, now: Int64) -> Bool {
        now - lastCheck >= interval || lastCheck > now
    }

    public static func dmgURL(_ v: AppVersion) -> URL {
        URL(string: "https://github.com/pcamp96/emojipop/releases/download/v\(v)/EmojiPop.dmg")!
    }

    public static func installerURL(_ v: AppVersion) -> URL {
        URL(string: "https://github.com/pcamp96/emojipop/releases/download/v\(v)/EmojiPop-Setup.exe")!
    }

    public static func releasePageURL(_ v: AppVersion) -> URL {
        URL(string: "https://github.com/pcamp96/emojipop/releases/tag/v\(v)")!
    }
}

/// What a manual "Check for updates…" tells the user.
public enum ManualCheckResult: Equatable {
    /// A newer version: "EmojiPop <version> is available".
    case found(AppVersion)
    /// Same or older (a development build): "You're up to date".
    case latest
    /// No network, an HTTP error or a bad file: "Couldn't check for updates".
    case failed

    /// `feed` is the version the file named, or nil when the check failed.
    public static func from(feed: AppVersion?, running: AppVersion?) -> ManualCheckResult {
        guard let feed else { return .failed }
        if let running, feed > running { return .found(feed) }
        if running == nil { return .found(feed) }
        return .latest
    }
}

/// In-app update on the Mac (design/update-check.md › In-app update): the parts that don't touch the system.
public enum SelfUpdatePlan {
    /// Patrick Campanale's Apple Developer team.
    public static let teamID = "7YRDJ7AV9J"
    /// Nothing EmojiPop ships comes close; anything bigger is refused before it's written to disk.
    public static let maxDownloadBytes: Int64 = 100 * 1024 * 1024

    /// What the downloaded app must satisfy: EmojiPop, signed with Patrick's Developer ID certificate
    /// (issued by Apple), and notarized by Apple.
    public static func codeRequirement(bundleID: String) -> String {
        "anchor apple generic and identifier \"\(bundleID)\""
            + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
            + " and certificate leaf[subject.OU] = \"\(teamID)\""
            + " and notarized"
    }

    /// Whether a copy at `path` can update itself in place, judging by the path alone (the app also checks
    /// it can write there). Not from a disk image, not from a translocated (quarantined, read-only) copy.
    public static func pathAllowsUpdate(_ path: String) -> Bool {
        let p = path.hasSuffix("/") ? String(path.dropLast()) : path
        guard p.hasSuffix(".app"), p.hasPrefix("/") else { return false }
        if p.contains("/AppTranslocation/") || p.hasPrefix("/Volumes/") { return false }
        return true
    }

    /// The mount point in `hdiutil attach -plist` output.
    public static func mountPoint(fromAttachPlist data: Data) -> String? {
        guard let obj = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let entities = obj["system-entities"] as? [[String: Any]] else { return nil }
        return entities.compactMap { $0["mount-point"] as? String }.first
    }
}
