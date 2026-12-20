// The event tap thread: owns the CGEventTap and the engine, and types the
// replacement with synthesized key events. It tells the popup what to show.

import AppKit
import Carbon
import EmojiPopCore

/// One suggestion as the popup draws it.
struct PopupRow: Equatable {
    enum Icon: Equatable {
        case emoji(String)
        case text
        /// Full path of the image file.
        case image(String)
    }

    var icon: Icon
    /// The shortcode shown as `:alias:`.
    var alias: String
    /// First line of a text snippet.
    var preview: String?
    var custom: Bool
}

/// What the popup draws, published by the tap thread.
struct Snapshot: Equatable {
    var visible = false
    var rows: [PopupRow] = []
    var sel = 0
    var token: UInt64 = 0
    var query = ""
    /// The trigger character, for the `:alias:` labels.
    var trigger: Character = ":"
}

final class KeyTap {
    static let shared = KeyTap()

    /// Marks events we inject so our own tap ignores them ("EMOJ").
    static let magic: Int64 = 0x454D_4F4A

    let enabled = Locked(true)
    /// Quartz-coordinates rect of the popup while it's shown, so clicks on it don't cancel.
    let popupRect = Locked<CGRect?>(nil)
    private(set) var running = false

    // Only touched on the tap thread.
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    private var engine = Engine()
    private var swallowUp: Int64?
    private var last = Snapshot()
    /// Whether built-in emoji were offered for the current key (false in skipped apps).
    private var builtins = true

    private init() {}

    // MARK: Lifecycle

    /// Creates the tap on its own thread. Returns false if macOS refused (no permission yet).
    @discardableResult
    func start() -> Bool {
        if running { return true }
        let ready = DispatchSemaphore(value: 0)
        var ok = false
        let t = Thread { [weak self] in
            guard let self else { return }
            ok = self.install()
            ready.signal()
            if ok { CFRunLoopRun() }
        }
        t.name = "EmojiPop.tap"
        t.qualityOfService = .userInteractive
        t.start()
        ready.wait()
        if ok {
            thread = t
            running = true
            Log.info("event tap started")
        }
        return ok
    }

    func stop() {
        guard running, let rl = runLoop else { return }
        perform {
            if let tap = self.tap {
                CGEvent.tapEnable(tap: tap, enable: false)
                CFMachPortInvalidate(tap)
            }
            self.tap = nil
            CFRunLoopStop(rl)
        }
        running = false
        runLoop = nil
        thread = nil
    }

    private func install() -> Bool {
        let types: [CGEventType] = [.keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, info in
                let me = Unmanaged<KeyTap>.fromOpaque(info!).takeUnretainedValue()
                return me.handle(type, event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        self.tap = tap
        runLoop = CFRunLoopGetCurrent()
        let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(runLoop, src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    /// Runs `block` on the tap thread.
    func perform(_ block: @escaping () -> Void) {
        guard let rl = runLoop else { return }
        CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue, block)
        CFRunLoopWakeUp(rl)
    }

    // MARK: Engine

    private func withEngine<R>(_ f: (inout Engine, Ctx) -> R) -> R {
        let s = SettingsStore.shared.value
        let ctx = Ctx(db: EmojiDB.all, usage: s.usage, skinTone: s.clampedSkinTone, minQuery: s.clampedMinChars,
                      custom: SettingsStore.shared.availableCustom(s.custom), builtins: builtins,
                      hidden: Set(s.hidden), preferred: Set(s.preferred), trigger: s.triggerChar)
        let r = f(&engine, ctx)
        publish(ctx)
        return r
    }

    static func rows(_ matches: [Match], _ ctx: Ctx, query q: String) -> [PopupRow] {
        matches.compactMap { m in
            switch m {
            case .builtin(let i):
                guard i < ctx.db.count else { return nil }
                let e = ctx.db[i]
                // Show the alias that matched what was typed.
                let alias = e.aliases.first { $0.contains(q) } ?? e.name
                return PopupRow(icon: .emoji(EmojiData.withSkinTone(e, ctx.skinTone)), alias: alias, preview: nil, custom: false)
            case .custom(let i):
                guard i < ctx.custom.count else { return nil }
                let e = ctx.custom[i]
                switch e.kind {
                case .emoji(let s): return PopupRow(icon: .emoji(s), alias: e.name, preview: nil, custom: true)
                case .text(let t): return PopupRow(icon: .text, alias: e.name, preview: CustomShortcuts.firstLine(t), custom: true)
                case .image(let f): return PopupRow(icon: .image(SettingsStore.shared.imageURL(f).path), alias: e.name, preview: nil, custom: true)
                }
            }
        }
    }

    private func publish(_ ctx: Ctx? = nil) {
        let e = engine
        let rows = e.visible && ctx != nil ? KeyTap.rows(e.matches, ctx!, query: e.query) : []
        let snap = Snapshot(visible: e.visible && !rows.isEmpty, rows: rows, sel: e.sel, token: e.token, query: e.query,
                            trigger: ctx?.trigger ?? ":")
        // Only bother the UI when something it draws changed.
        let changed = last.visible != snap.visible
            || (snap.visible && (last.rows != snap.rows || last.sel != snap.sel || last.token != snap.token || last.query != snap.query))
        last = snap
        if changed {
            DispatchQueue.main.async { Popup.shared.update(snap) }
        }
    }

    private func resetEngine() {
        let wasVisible = engine.visible
        engine.reset()
        if wasVisible { publish() }
    }

    /// Forget the current token (app switch, click elsewhere). Safe from any thread.
    func reset() {
        perform { self.resetEngine() }
    }

    /// The user clicked row `row` in the popup.
    func pick(_ row: Int) {
        perform {
            if let c = self.withEngine({ e, ctx in e.pick(row, ctx) }) {
                self.send(c)
            }
        }
    }

    // MARK: Events

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            Log.info("event tap re-enabled after \(type == .tapDisabledByTimeout ? "timeout" : "user input")")
            return Unmanaged.passUnretained(event)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            let onPopup = popupRect.value?.contains(event.location) ?? false
            if !onPopup { resetEngine() }
            return Unmanaged.passUnretained(event)
        case .keyDown, .keyUp:
            break
        default:
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == KeyTap.magic {
            return Unmanaged.passUnretained(event)
        }
        // Password fields and other secure input, and our own windows: stay out entirely.
        if !enabled.value || Exclusions.shared.ownApp.value || IsSecureEventInputEnabled() {
            resetEngine()
            swallowUp = nil
            return Unmanaged.passUnretained(event)
        }
        // Skipped apps and sites: only the user's own shortcuts, if they asked for that.
        if Exclusions.shared.blocked.value {
            let s = SettingsStore.shared.value
            if !s.customInSkipped || s.custom.isEmpty {
                resetEngine()
                swallowUp = nil
                return Unmanaged.passUnretained(event)
            }
            if builtins { builtins = false; resetEngine() }
        } else if !builtins {
            builtins = true
            resetEngine()
        }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if type == .keyUp {
            if swallowUp == code {
                swallowUp = nil
                return nil
            }
            return Unmanaged.passUnretained(event)
        }
        let key = KeyTap.classify(event, code: code)
        let (verdict, commit) = withEngine { e, ctx in e.key(key, ctx) }
        if let commit {
            // Type after this callback returns, so the swallowed key is gone first.
            perform { self.send(commit) }
        }
        if verdict == .swallow {
            swallowUp = code
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    static func classify(_ event: CGEvent, code: Int64) -> Key {
        let flags = event.flags
        if flags.contains(.maskCommand) || flags.contains(.maskControl) {
            return .shortcut
        }
        let special: Key?
        switch Int(code) {
        case kVK_Delete: special = .backspace
        case kVK_UpArrow: special = .up
        case kVK_DownArrow: special = .down
        case kVK_Tab, kVK_Return, kVK_ANSI_KeypadEnter: special = .accept
        case kVK_Escape: special = .escape
        default: special = nil
        }
        if let special {
            // Option+arrow/delete move or edit by word: treat as a caret move.
            return flags.contains(.maskAlternate) ? .other : special
        }
        var len = 0
        var buf = [UniChar](repeating: 0, count: 8)
        event.keyboardGetUnicodeString(maxStringLength: buf.count, actualStringLength: &len, unicodeString: &buf)
        guard len > 0 else { return .other }
        let s = String(utf16CodeUnits: buf, count: len)
        guard s.count == 1, let c = s.first, let scalar = c.unicodeScalars.first else { return .other }
        // Control characters and the private-use codes AppKit gives function and arrow keys.
        if scalar.value < 0x20 || scalar.value == 0x7F || (0xF700...0xF8FF).contains(scalar.value) {
            return .other
        }
        return .char(c)
    }

    // MARK: Typing the replacement

    static func post(_ e: CGEvent?, flags: CGEventFlags = []) {
        guard let e else { return }
        e.flags = flags
        e.setIntegerValueField(.eventSourceUserData, value: KeyTap.magic)
        e.post(tap: .cghidEventTap)
    }

    private func post(_ e: CGEvent?) { KeyTap.post(e) }

    private func send(_ c: Commit) {
        let src = CGEventSource(stateID: .privateState)
        src?.userData = KeyTap.magic
        for _ in 0..<c.backspaces {
            post(CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_Delete), keyDown: true))
            post(CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_Delete), keyDown: false))
        }
        // Give the app a moment to apply the deletions before the replacement arrives.
        usleep(8_000)
        switch c.kind {
        case .emoji:
            type(c.text, src)
        case .text where !CustomShortcuts.shouldPaste(c.text):
            type(c.text, src)
        case .text:
            let text = c.text
            DispatchQueue.main.async { Paster.paste(text: text) }
        case .image:
            let url = SettingsStore.shared.imageURL(c.text)
            DispatchQueue.main.async { Paster.paste(image: url) }
        }
        SettingsStore.shared.update { $0.usage[c.name, default: 0] += 1 }
    }

    private func type(_ text: String, _ src: CGEventSource?) {
        for chunk in KeyTap.chunks(text) {
            let units = Array(chunk.utf16)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                post(e)
            }
        }
    }

    /// Splits text into pieces of at most 20 UTF-16 units (the limit per key event)
    /// without breaking an emoji apart.
    static func chunks(_ text: String) -> [String] {
        var out: [String] = []
        var cur = ""
        for ch in text {
            if !cur.isEmpty && cur.utf16.count + String(ch).utf16.count > 20 {
                out.append(cur)
                cur = ""
            }
            cur.append(ch)
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }
}
