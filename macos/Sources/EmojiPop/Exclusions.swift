// Watches the frontmost app and decides whether EmojiPop should stay out of it:
// excluded apps by bundle ID or name, excluded websites by the browser's address
// (read through Accessibility, so no Automation prompts).

import AppKit
import EmojiPopCore

final class Exclusions {
    static let shared = Exclusions()

    static let browserBundleIDs: Set<String> = [
        "com.apple.safari", "com.apple.safaritechnologypreview", "com.google.chrome", "com.google.chrome.beta",
        "com.google.chrome.dev", "com.google.chrome.canary", "org.chromium.chromium", "com.microsoft.edgemac",
        "com.microsoft.edgemac.beta", "com.microsoft.edgemac.dev", "com.brave.browser", "com.brave.browser.beta",
        "company.thebrowser.browser", "company.thebrowser.dia", "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition",
        "org.mozilla.nightly", "com.vivaldi.vivaldi", "com.operasoftware.opera", "com.operasoftware.operagx",
        "app.zen-browser.zen", "io.github.zen-browser.zen", "org.mozilla.librewolf", "net.waterfox.waterfox",
        "com.kagi.kagimacos", "com.sigmaos.sigmaos.macos", "ai.perplexity.comet", "com.openai.atlas",
    ]

    /// True while the frontmost app or site is excluded. Read by the event tap.
    let blocked = Locked(false)
    /// True while one of our own windows is in front: always fully skipped.
    let ownApp = Locked(false)
    /// What was decided last, for troubleshooting and tests.
    let lastDecision = Locked("")

    private let queue = DispatchQueue(label: "EmojiPop.context", qos: .userInitiated)
    private var timer: Timer?
    // Only touched on `queue`.
    private var lastKey = ""
    private var dirty = true

    func start() {
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        tick()
    }

    /// Re-check now, e.g. after the list changed.
    func markDirty() {
        queue.async { self.dirty = true }
        tick()
    }

    private func tick() {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        let info = AppInfo(app)
        queue.async { self.check(info) }
    }

    struct AppInfo {
        let pid: pid_t
        let bundleID: String?
        let names: [String]
        let app: NSRunningApplication

        init(_ app: NSRunningApplication) {
            self.app = app
            pid = app.processIdentifier
            bundleID = app.bundleIdentifier
            var n: [String] = []
            if let l = app.localizedName { n.append(l) }
            if let exe = app.executableURL?.lastPathComponent { n.append(exe) }
            if let b = app.bundleURL?.deletingPathExtension().lastPathComponent { n.append(b) }
            names = n
        }
    }

    private func check(_ info: AppInfo) {
        let rules = SettingsStore.shared.value.excluded.compactMap(Rules.parse)
        let sites = rules.compactMap { r -> String? in if case .site(let s) = r { return s } else { return nil } }
        let isBrowser = Exclusions.browserBundleIDs.contains(info.bundleID?.lowercased() ?? "")
        // Only browsers need the window title (it changes with the tab).
        let title = isBrowser && !sites.isEmpty ? windowTitle(info.pid) : ""
        let key = "\(info.pid)|\(title)"
        if key == lastKey && !dirty { return }
        lastKey = key
        dirty = false
        let decision = decide(info, rules: rules, sites: sites, isBrowser: isBrowser, title: title)
        let changed = blocked.value != decision.blocked || lastDecision.value != decision.reason
        blocked.value = decision.blocked
        ownApp.value = info.pid == getpid()
        lastDecision.value = decision.reason
        if changed { Log.info("\(info.bundleID ?? "?") \(decision.reason) blocked=\(decision.blocked)") }
    }

    private func decide(_ info: AppInfo, rules: [Rule], sites: [String], isBrowser: Bool, title: String) -> (blocked: Bool, reason: String) {
        if info.pid == getpid() { return (true, "own app") }
        if Rules.appMatches(rules, bundleID: info.bundleID, names: info.names) { return (true, "app") }
        guard isBrowser, !sites.isEmpty else { return (false, "app allowed") }
        AX.enableAccessibility(for: info.app)
        if let url = browserURL(info.pid), let host = Rules.hostOf(url), host.contains(".") || host == "localhost" {
            return (sites.contains { Rules.siteMatches(host, $0) }, "site=\(host)")
        }
        // Address unreadable: X's tab titles end in " / X".
        let x = sites.contains { $0 == "x.com" || $0 == "twitter.com" } && title.hasSuffix(" / X")
        return (x, "site=? title-check")
    }

    private func focusedWindow(_ pid: pid_t) -> AXUIElement? {
        let app = AX.app(pid)
        return AX.element(app, kAXFocusedWindowAttribute) ?? AX.element(app, kAXMainWindowAttribute)
    }

    private func windowTitle(_ pid: pid_t) -> String {
        guard let w = focusedWindow(pid) else { return "" }
        return AX.string(w, kAXTitleAttribute) ?? ""
    }

    /// The current page's address in a browser window.
    func browserURL(_ pid: pid_t) -> String? {
        let app = AX.app(pid)
        // 1. Focus inside the page: walk up to the outermost web area (not an iframe's), which knows its URL.
        if var el = AX.element(app, kAXFocusedUIElementAttribute) {
            var found: String?
            for _ in 0..<60 {
                if AX.string(el, kAXRoleAttribute) == "AXWebArea", let u = urlString(AX.attr(el, kAXURLAttribute)) {
                    found = u
                }
                guard let parent = AX.element(el, kAXParentAttribute) else { break }
                el = parent
            }
            if let found { return found }
        }
        guard let window = focusedWindow(pid) else { return nil }
        // 2. Some browsers put the page URL on the window.
        if let u = urlString(AX.attr(window, kAXDocumentAttribute)), u.contains("://") { return u }
        // 3. Search the window: the address field or the top web area.
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var visited = 0
        var webAreaURL: String?
        while !queue.isEmpty && visited < 600 {
            let (el, depth) = queue.removeFirst()
            visited += 1
            let role = AX.string(el, kAXRoleAttribute) ?? ""
            if role == "AXTextField" || role == "AXComboBox" {
                let ident = AX.string(el, kAXIdentifierAttribute) ?? ""
                let desc = (AX.string(el, kAXDescriptionAttribute) ?? "").lowercased()
                if ident == "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD" || desc.contains("address") || ident.contains("urlbar") {
                    if let v = AX.string(el, kAXValueAttribute), !v.isEmpty { return v }
                }
            } else if role == "AXWebArea" {
                if webAreaURL == nil { webAreaURL = urlString(AX.attr(el, kAXURLAttribute)) }
                continue // don't descend into page content
            }
            if depth < 14 {
                for c in AX.children(el) { queue.append((c, depth + 1)) }
            }
        }
        return webAreaURL
    }

    private func urlString(_ v: CFTypeRef?) -> String? {
        if let u = v as? URL { return u.absoluteString }
        if let s = v as? String, !s.isEmpty { return s }
        return nil
    }
}
