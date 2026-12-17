// App-wide state: the emoji list, the settings file, permissions and logging.

import AppKit
import EmojiPopCore
import os

let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.0"
let appBundleID = Bundle.main.bundleIdentifier ?? "me.campanale.EmojiPop"
let githubURL = URL(string: "https://github.com/pcamp96/emojipop")!
let websiteURL = URL(string: "https://emojipop.campanale.me")!

extension Notification.Name {
    /// Posted on the main thread after any setting changes.
    static let settingsChanged = Notification.Name("EmojiPopSettingsChanged")
    /// Asks a running copy to open Settings (sent by a second launch).
    static let showSettingsRequest = Notification.Name("me.campanale.EmojiPop.showSettings")
}

enum EmojiDB {
    /// Loaded once from the bundled emoji.json (the same file the Windows app embeds).
    static let all: [Emoji] = {
        var candidates: [URL] = []
        if let u = Bundle.main.url(forResource: "emoji", withExtension: "json") { candidates.append(u) }
        // `swift run` from a checkout: macos/Sources/EmojiPop/Shared.swift -> data/emoji.json
        candidates.append(URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("data/emoji.json"))
        for u in candidates {
            if let d = try? Data(contentsOf: u), let db = try? EmojiData.load(d) { return db }
        }
        Log.info("emoji.json not found")
        return []
    }()
}

/// Thread-safe settings with saving on a background queue.
final class SettingsStore {
    static let shared = SettingsStore()

    let url: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("EmojiPop/settings.json")
    /// Your shortcuts' images, next to settings.json.
    var imagesDir: URL { url.deletingLastPathComponent().appendingPathComponent("images", isDirectory: true) }

    func imageURL(_ file: String) -> URL { imagesDir.appendingPathComponent(file) }

    /// Custom entries that can be offered: image entries whose file is missing are left out.
    func availableCustom(_ list: [CustomEntry]) -> [CustomEntry] {
        list.filter {
            if case .image(let f) = $0.kind { return FileManager.default.fileExists(atPath: imageURL(f).path) }
            return true
        }
    }
    private let lock = NSLock()
    private var current: Settings
    private let saveQueue = DispatchQueue(label: "EmojiPop.save", qos: .utility)

    private init() {
        current = Settings.load(from: url)
    }

    var value: Settings {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    func update(_ change: (inout Settings) -> Void) {
        lock.lock()
        change(&current)
        let snapshot = current
        lock.unlock()
        saveQueue.async { [url] in
            do { try snapshot.save(to: url) } catch { Log.info("saving settings failed: \(error)") }
        }
        if Thread.isMainThread {
            NotificationCenter.default.post(name: .settingsChanged, object: nil)
        } else {
            DispatchQueue.main.async { NotificationCenter.default.post(name: .settingsChanged, object: nil) }
        }
    }

    /// Waits for pending writes, e.g. before quitting.
    func flush() { saveQueue.sync {} }
}

enum Permissions {
    static var accessibility: Bool { AXIsProcessTrusted() }
    static var inputMonitoring: Bool { CGPreflightListenEventAccess() }
    static var all: Bool { accessibility && inputMonitoring }

    static func requestAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    static func requestInputMonitoring() {
        _ = CGRequestListenEventAccess()
    }

    static func openAccessibilityPane() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    static func openInputMonitoringPane() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
    }
}

/// Logs to the unified log. With EMOJIPOP_LOG=1 in the environment, also to $TMPDIR/emojipop.log.
enum Log {
    private static let logger = Logger(subsystem: "me.campanale.EmojiPop", category: "app")
    private static let fileURL: URL? = ProcessInfo.processInfo.environment["EMOJIPOP_LOG"] == nil ? nil
        : FileManager.default.temporaryDirectory.appendingPathComponent("emojipop.log")
    private static let queue = DispatchQueue(label: "EmojiPop.log")

    static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        guard let url = fileURL else { return }
        queue.async {
            let line = "\(Date()) \(message)\n"
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(Data(line.utf8))
                try? h.close()
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }
}

/// A value guarded by a lock, readable from the event tap thread.
final class Locked<T> {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
}

/// Converts between AppKit screen coordinates (origin bottom-left of the main screen)
/// and Quartz/Accessibility coordinates (origin top-left).
enum ScreenCoords {
    // CoreGraphics calls, so these work off the main thread.
    static var primaryHeight: CGFloat {
        CGDisplayBounds(CGMainDisplayID()).height
    }

    static func toAppKit(_ r: CGRect) -> NSRect {
        NSRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    static func toQuartz(_ r: NSRect) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    static func onAnyScreen(_ quartzPoint: CGPoint) -> Bool {
        var count: UInt32 = 0
        var id: CGDirectDisplayID = 0
        return CGGetDisplaysWithPoint(quartzPoint, 1, &id, &count) == .success && count > 0
    }
}

/// Renders a view to PNG over the window background (no screen capture permission needed).
func renderPNG(_ view: NSView, background: NSColor? = .windowBackgroundColor) -> Data? {
    guard view.bounds.width > 0, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
    view.cacheDisplay(in: view.bounds, to: rep)
    guard let background else { return rep.representation(using: .png, properties: [:]) }
    guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    out.size = rep.size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
    view.effectiveAppearance.performAsCurrentDrawingAppearance {
        background.setFill()
        NSRect(origin: .zero, size: rep.size).fill()
    }
    rep.draw(in: NSRect(origin: .zero, size: rep.size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    NSGraphicsContext.restoreGraphicsState()
    return out.representation(using: .png, properties: [:])
}
