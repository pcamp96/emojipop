// Finds the text caret of the focused app through the Accessibility API, in
// Quartz (top-left origin) screen coordinates. Runs on its own queue: AX calls
// can block on a busy app, and must never run on the event tap thread.

import AppKit

enum AX {
    static func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
    }

    static func element(_ el: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = attr(el, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func string(_ el: AXUIElement, _ name: String) -> String? {
        attr(el, name) as? String
    }

    static func children(_ el: AXUIElement) -> [AXUIElement] {
        (attr(el, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    static func range(_ el: AXUIElement, _ name: String) -> CFRange? {
        guard let v = attr(el, name), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        return AXValueGetValue(v as! AXValue, .cfRange, &r) ? r : nil
    }

    static func rect(_ v: CFTypeRef?) -> CGRect? {
        guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CGRect.zero
        return AXValueGetValue(v as! AXValue, .cgRect, &r) ? r : nil
    }

    static func parameterized(_ el: AXUIElement, _ name: String, _ param: CFTypeRef) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyParameterizedAttributeValue(el, name as CFString, param, &v) == .success ? v : nil
    }

    static func boundsForRange(_ el: AXUIElement, location: Int, length: Int) -> CGRect? {
        var r = CFRange(location: location, length: length)
        guard let param = AXValueCreate(.cfRange, &r) else { return nil }
        return rect(parameterized(el, kAXBoundsForRangeParameterizedAttribute, param))
    }

    static func frame(_ el: AXUIElement) -> CGRect? {
        var p = CGPoint.zero, s = CGSize.zero
        guard let pv = attr(el, kAXPositionAttribute), let sv = attr(el, kAXSizeAttribute),
              CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID(),
              AXValueGetValue(pv as! AXValue, .cgPoint, &p), AXValueGetValue(sv as! AXValue, .cgSize, &s)
        else { return nil }
        return CGRect(origin: p, size: s)
    }

    static func app(_ pid: pid_t) -> AXUIElement {
        let el = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(el, 0.35)
        return el
    }

    /// Chromium and Electron apps build their accessibility tree only when asked.
    private static var enabledPIDs = Set<pid_t>()
    private static let enabledLock = NSLock()

    static func enableAccessibility(for app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard pid != getpid() else { return }
        enabledLock.lock()
        let done = enabledPIDs.contains(pid)
        enabledLock.unlock()
        if done { return }
        let el = Self.app(pid)
        let manual = AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var ok = manual == .success
        if !ok, isChromiumBased(app) {
            // Older Chromium builds only respond to the VoiceOver switch.
            let enhanced = AXUIElementSetAttributeValue(el, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            ok = enhanced == .success
            Log.info("AX enable \(app.bundleIdentifier ?? "?"): manual=\(manual.rawValue) enhanced=\(enhanced.rawValue)")
        } else if manual == .attributeUnsupported || manual == .notImplemented {
            ok = true // a native app: nothing to switch on
        }
        // Not ready yet (just launched, busy): try again next time.
        if ok {
            enabledLock.lock()
            enabledPIDs.insert(pid)
            enabledLock.unlock()
        }
    }

    static func forget(pid: pid_t) {
        enabledLock.lock()
        enabledPIDs.remove(pid)
        enabledLock.unlock()
    }

    static func isChromiumBased(_ app: NSRunningApplication) -> Bool {
        guard let url = app.bundleURL else { return false }
        let fw = url.appendingPathComponent("Contents/Frameworks")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: fw.path)) ?? []
        return names.contains { $0.hasPrefix("Electron Framework") || $0.contains("Chromium") || $0.contains("Chrome Framework") }
            || Exclusions.browserBundleIDs.contains(app.bundleIdentifier?.lowercased() ?? "")
    }
}

enum Caret {
    static let queue = DispatchQueue(label: "EmojiPop.caret", qos: .userInitiated)

    /// How the last caret was found, for troubleshooting and tests.
    static let lastSource = Locked("none")

    static func plausible(_ r: CGRect) -> Bool {
        guard (4...400).contains(r.height), (0...400).contains(r.width) else { return false }
        guard r.origin != .zero else { return false }
        return ScreenCoords.onAnyScreen(CGPoint(x: r.minX, y: r.midY))
    }

    /// Caret rectangle of the frontmost app, if any method finds one.
    static func find(pid: pid_t) -> CGRect? {
        let app = AX.app(pid)
        var focused = AX.element(app, kAXFocusedUIElementAttribute)
        if focused == nil, let running = NSRunningApplication(processIdentifier: pid) {
            // Chromium/Electron may only now be building its tree.
            AX.enableAccessibility(for: running)
            usleep(60_000)
            focused = AX.element(app, kAXFocusedUIElementAttribute)
        }
        if focused == nil {
            let system = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(system, 0.35)
            if let f = AX.element(system, kAXFocusedUIElementAttribute) {
                var fpid: pid_t = 0
                if AXUIElementGetPid(f, &fpid) == .success, fpid == pid { focused = f }
            }
        }
        guard let focused else {
            lastSource.value = "no focused element"
            return nil
        }
        if let sel = AX.range(focused, kAXSelectedTextRangeAttribute) {
            let loc = sel.location + sel.length
            // The character before the caret is the last one typed: measure its right edge.
            if loc > 0, let r = AX.boundsForRange(focused, location: loc - 1, length: 1), r.height > 0 {
                let caret = CGRect(x: r.maxX, y: r.minY, width: 1, height: r.height)
                if plausible(caret) { lastSource.value = "range-before"; return caret }
            }
            if let r = AX.boundsForRange(focused, location: loc, length: 0), plausible(r) {
                lastSource.value = "range-empty"
                return CGRect(x: r.minX, y: r.minY, width: max(r.width, 1), height: r.height)
            }
            if let r = AX.boundsForRange(focused, location: loc, length: 1), r.height > 0 {
                let caret = CGRect(x: r.minX, y: r.minY, width: 1, height: r.height)
                if plausible(caret) { lastSource.value = "range-after"; return caret }
            }
        }
        // WebKit and Chromium web content: text markers.
        if let marker = AX.attr(focused, "AXSelectedTextMarkerRange"),
           let r = AX.rect(AX.parameterized(focused, "AXBoundsForTextMarkerRange", marker)) {
            let caret = CGRect(x: r.maxX, y: r.minY, width: 1, height: r.height)
            if plausible(caret) { lastSource.value = "text-marker"; return caret }
        }
        lastSource.value = "unavailable"
        return nil
    }

    /// Looks up the caret off the main thread and hands the result back on the main thread.
    static func ask(pid: pid_t, _ done: @escaping (CGRect?) -> Void) {
        queue.async {
            let r = find(pid: pid)
            DispatchQueue.main.async { done(r) }
        }
    }
}
