// End-to-end test hooks, compiled only into test builds (-DEMOJIPOP_TESTDRIVER),
// never into releases. `epctl` sends JSON commands as distributed notifications;
// the driver types with synthetic (untagged) key events, so EmojiPop's own tap
// treats them like a person typing, and reports what happened.

#if EMOJIPOP_TESTDRIVER
import AppKit
import Carbon
import EmojiPopCore
import UserNotifications

enum TestDriver {
    static let command = Notification.Name("me.campanale.EmojiPop.test.command")
    static let reply = Notification.Name("me.campanale.EmojiPop.test.reply")
    private static let typing = DispatchQueue(label: "EmojiPop.test.typing")
    private static var savedClipboard: [[(NSPasteboard.PasteboardType, Data)]]?

    static func start() {
        // Listen on a thread of its own: the main run loop doesn't deliver distributed
        // notifications while a modal alert is up, but the main queue still runs then.
        let t = Thread {
            let center = CFNotificationCenterGetDistributedCenter()
            CFNotificationCenterAddObserver(center, nil, { _, _, _, object, _ in
                guard let s = object.map({ Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String }) else { return }
                DispatchQueue.main.async { TestDriver.handle(s) }
            }, command.rawValue as CFString, nil, .deliverImmediately)
            while true { RunLoop.current.run(mode: .default, before: .distantFuture) }
        }
        t.name = "EmojiPop.testdriver"
        t.start()
        Log.info("test driver listening")
    }

    private static func respond(_ id: String, _ obj: [String: Any]) {
        var o = obj
        o["id"] = id
        let data = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data("{}".utf8)
        let s = String(data: data, encoding: .utf8)!
        DistributedNotificationCenter.default().postNotificationName(reply, object: s, userInfo: nil, deliverImmediately: true)
    }

    private static func handle(_ json: String) {
        guard let data = json.data(using: .utf8),
              let cmd = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = cmd["cmd"] as? String else { return }
        let id = cmd["id"] as? String ?? ""
        switch name {
        case "state":
            respond(id, state())
        case "type":
            let text = cmd["text"] as? String ?? ""
            let delay = cmd["delay"] as? Double ?? 0.04
            typing.async {
                typeText(text, delay: delay)
                usleep(250_000)
                DispatchQueue.main.async { respond(id, state()) }
            }
        case "click":
            if let row = cmd["row"] as? Int, Popup.shared.isShown {
                let f = ScreenCoords.toQuartz(Popup.shared.frame)
                let p = CGPoint(x: f.midX, y: f.minY + Popup.pad + (CGFloat(row) + 0.5) * Popup.row)
                typing.async {
                    click(p)
                    usleep(300_000)
                    DispatchQueue.main.async { respond(id, state()) }
                }
            } else if let x = cmd["x"] as? Double, let y = cmd["y"] as? Double {
                typing.async {
                    click(CGPoint(x: x, y: y))
                    usleep(300_000)
                    DispatchQueue.main.async { respond(id, state()) }
                }
            } else {
                respond(id, ["error": "popup not shown"])
            }
        case "focused":
            Caret.queue.async {
                let r = focusedInfo()
                DispatchQueue.main.async { respond(id, r) }
            }
        case "snapshot":
            let what = cmd["what"] as? String ?? "popup"
            let path = cmd["path"] as? String ?? ""
            let png: Data? = what == "settings" ? SettingsWindow.pngData() : what == "onboarding" ? Onboarding.pngData() : Popup.shared.pngData()
            if let png, (try? png.write(to: URL(fileURLWithPath: path))) != nil {
                respond(id, ["ok": true, "path": path])
            } else {
                respond(id, ["error": "no image"])
            }
        case "show":
            switch cmd["what"] as? String {
            case "settings": SettingsWindow.show()
            case "onboarding": Onboarding.show()
            case "close-settings": SettingsWindow.close()
            case "close-onboarding": Onboarding.close()
            default: break
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { respond(id, state()) }
        case "menu":
            respond(id, ["items": AppController.status?.describe() ?? []])
        case "mainMenuKey":
            // Sends a ⌘-key to EmojiPop's own main menu, in process (never to the frontmost app).
            let k = cmd["key"] as? String ?? ""
            let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                      windowNumber: 0, context: nil,
                                      characters: k, charactersIgnoringModifiers: k, isARepeat: false, keyCode: 0)
            let handled = ev.map { NSApp.mainMenu?.performKeyEquivalent(with: $0) ?? false } ?? false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { var r = state(); r["handled"] = handled; respond(id, r) }
        case "menuToggleEnabled":
            AppController.status?.toggleEnabled()
            respond(id, state())
        case "settings":
            respond(id, ["path": SettingsStore.shared.url.path, "loginItem": "\(LoginItem.status.rawValue)", "loginItemOn": LoginItem.isOn])
        case "loginItem":
            LoginItem.set(cmd["on"] as? Bool ?? false)
            respond(id, ["loginItem": "\(LoginItem.status.rawValue)", "loginItemOn": LoginItem.isOn])
        case "focusDOM":
            let domID = cmd["dom"] as? String ?? ""
            Caret.queue.async {
                let r = focusDOM(domID)
                DispatchQueue.main.async { respond(id, r) }
            }
        case "describe":
            Caret.queue.async {
                var lines: [String] = []
                let maxDepth = cmd["depth"] as? Int ?? 4
                let maxLines = cmd["lines"] as? Int ?? 60
                if let app = NSWorkspace.shared.frontmostApplication,
                   let f = AX.element(AX.app(app.processIdentifier), (cmd["root"] as? String) == "window" ? kAXFocusedWindowAttribute : kAXFocusedUIElementAttribute) {
                    func walk(_ e: AXUIElement, _ d: Int) {
                        guard lines.count < maxLines else { return }
                        let t = [AX.string(e, kAXRoleAttribute), AX.string(e, kAXTitleAttribute), AX.string(e, kAXDescriptionAttribute),
                                 (AX.attr(e, kAXValueAttribute) as? String).map { String($0.prefix(60)) }].compactMap { $0 }.filter { !$0.isEmpty }
                        lines.append(String(repeating: "  ", count: d) + t.joined(separator: " | "))
                        if d < maxDepth { for c in AX.children(e) { walk(c, d + 1) } }
                    }
                    walk(f, 0)
                }
                DispatchQueue.main.async { respond(id, ["tree": lines]) }
            }
        case "notesDeleteBlank":
            // Deletes the selected note only if it's a blank "New Note" (the one a test created).
            Caret.queue.async {
                var result: [String: Any] = ["ok": false]
                if let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == "com.apple.Notes",
                   let win = AX.element(AX.app(app.processIdentifier), kAXFocusedWindowAttribute) {
                    var queue = [win]
                    var table: AXUIElement?
                    while !queue.isEmpty, table == nil {
                        let e = queue.removeFirst()
                        if AX.string(e, kAXRoleAttribute) == "AXTable", AX.string(e, kAXDescriptionAttribute) == "My Notes as List" { table = e }
                        queue.append(contentsOf: AX.children(e))
                    }
                    if let table, let rows = AX.attr(table, kAXSelectedRowsAttribute) as? [AXUIElement], rows.count == 1 {
                        func text(_ e: AXUIElement, _ d: Int) -> String {
                            let own = [AX.string(e, kAXTitleAttribute), AX.string(e, kAXDescriptionAttribute), AX.attr(e, kAXValueAttribute) as? String]
                                .compactMap { $0 }.joined(separator: " ")
                            return d > 6 ? own : ([own] + AX.children(e).map { text($0, d + 1) }).joined(separator: " ")
                        }
                        let t = text(rows[0], 0)
                        let blank = t.contains("New Note") && t.contains("No additional text")
                        result["blank"] = blank
                        if blank {
                            AXUIElementSetAttributeValue(table, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                            usleep(300_000)
                            DispatchQueue.main.sync { typeText("{cmd-delete}", delay: 0.1) }
                            result["ok"] = true
                        }
                    } else { result["error"] = "no single selected row" }
                }
                DispatchQueue.main.async { respond(id, result) }
            }
        case "customAdd":
            // {"name","emoji"|"text"|"imagePath"} through the same code the Settings sheet uses.
            let m = SettingsWindow.settingsModel
            m.reload()
            let name = cmd["name"] as? String ?? ""
            var kind: CustomEntry.Kind?
            if let e = cmd["emoji"] as? String, case .emoji(let r) = CustomShortcuts.resolveEmoji(e, db: EmojiDB.all) { kind = .emoji(r) }
            if let t = cmd["text"] as? String { kind = .text(t) }
            let img = (cmd["imagePath"] as? String).map { URL(fileURLWithPath: $0) }
            let original = m.settings.custom.first { $0.name == CustomShortcuts.normalizeName(name) }
            let err = m.saveCustom(name: name, kind: kind, newImage: img, replacing: (cmd["replace"] as? Bool) == true ? original : nil,
                                   expand: (cmd["expand"] as? Bool) == true)
            respond(id, ["error": err ?? "", "custom": SettingsStore.shared.value.custom.map { $0.name }])
        case "customRemove":
            let m = SettingsWindow.settingsModel
            m.reload()
            m.removeCustom(cmd["name"] as? String ?? "")
            respond(id, ["custom": SettingsStore.shared.value.custom.map { $0.name }])
        case "customInSkipped":
            SettingsStore.shared.update { $0.customInSkipped = cmd["on"] as? Bool ?? true }
            respond(id, ["customInSkipped": SettingsStore.shared.value.customInSkipped])
        case "clipboard":
            let pb = NSPasteboard.general
            if let set = cmd["set"] as? String {
                pb.clearContents()
                let item = NSPasteboardItem()
                item.setString(set, forType: .string)
                item.setString("<b>\(set)</b>", forType: .html)
                pb.writeObjects([item])
            }
            respond(id, ["string": pb.string(forType: .string) ?? NSNull(), "types": (pb.pasteboardItems ?? []).map { $0.types.map(\.rawValue) },
                         "changeCount": pb.changeCount])
        case "settingsTab":
            let tab: SettingsTab = ["skipped": .skipped, "shortcuts": .shortcuts][cmd["tab"] as? String ?? ""] ?? .general
            SettingsWindow.show(tab: tab)
            if let editName = cmd["edit"] as? String {
                let m = SettingsWindow.settingsModel
                m.editing = ShortcutEditorTarget(original: m.settings.custom.first { $0.name == editName })
            } else if (cmd["add"] as? Bool) == true {
                SettingsWindow.settingsModel.editing = ShortcutEditorTarget(original: nil)
            } else {
                SettingsWindow.settingsModel.editing = nil
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { respond(id, ["ok": true]) }
        case "snapshotSheet":
            let path = cmd["path"] as? String ?? ""
            let sheet = NSApp.windows.first { $0.isSheet && $0.isVisible }
            if let v = sheet?.contentView, let png = renderPNG(v), (try? png.write(to: URL(fileURLWithPath: path))) != nil {
                respond(id, ["ok": true])
            } else {
                respond(id, ["error": "no sheet"])
            }
        case "pasteVariant":
            let url = URL(fileURLWithPath: cmd["path"] as? String ?? "")
            let types = cmd["types"] as? [String] ?? []
            guard let data = try? Data(contentsOf: url) else { respond(id, ["error": "no file"]); break }
            let item = NSPasteboardItem()
            let full = Paster.imageItem(url: url, data: data)
            for t in types {
                let pt = NSPasteboard.PasteboardType(t)
                if let d = full.data(forType: pt) { item.setData(d, forType: pt) }
                if t == "public.html" { item.setString("<img src=\"\(url.absoluteString)\">", forType: .html) }
            }
            Paster.pasteForTest(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { respond(id, ["ok": true, "types": item.types.map(\.rawValue)]) }
        case "updateFeed":
            if let u = (cmd["url"] as? String).flatMap(URL.init(string:)) { Updater.shared.feedURL = u }
            respond(id, ["feed": Updater.shared.feedURL.absoluteString])
        case "updateReset":
            SettingsStore.shared.update { st in
                if cmd.keys.contains("check") { st.updateCheck = cmd["check"] as? Bool }
                if let l = cmd["last"] as? Int { st.lastUpdateCheck = Int64(l) }
                if let n = cmd["notified"] as? String { st.notifiedVersion = n }
            }
            updateState(id)
        case "updateState":
            updateState(id)
        case "selfUpdate":
            // {"cmd":"selfUpdate","version":"0.5.0","dmg":"http://127.0.0.1:8765/EmojiPop.dmg"}
            if let d = (cmd["dmg"] as? String).flatMap(URL.init(string:)) { SelfUpdate.dmgURLOverride = d }
            if let v = (cmd["version"] as? String).flatMap(AppVersion.init) { SelfUpdate.start(v) }
            respond(id, selfUpdateState())
        case "selfUpdateState":
            respond(id, selfUpdateState())
        case "selfUpdateCancel":
            SelfUpdate.cancel()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { respond(id, selfUpdateState()) }
        case "updateCheckNow":
            Updater.shared.checkIfDue()
            DispatchQueue.main.asyncAfter(deadline: .now() + (cmd["wait"] as? Double ?? 2)) { updateState(id) }
        case "showUpdatePrompt":
            UpdatePrompt.show()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { updateState(id) }
        case "pressOwn":
            // Clicks a button in one of our own windows through Accessibility. In-process AX calls run
            // directly on the calling thread, so this stays on the main thread like a real AX client's.
            let title = cmd["title"] as? String ?? ""
            let closeWindow = cmd["close"] as? String
            DispatchQueue.main.async {
                let app = AX.app(getpid())
                var ok = false
                for w in (AX.attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
                    if let wt = closeWindow {
                        if AX.string(w, kAXTitleAttribute) == wt, let b = AX.element(w, kAXCloseButtonAttribute) {
                            ok = AXUIElementPerformAction(b, kAXPressAction as CFString) == .success
                        }
                        continue
                    }
                    var queue = [w]
                    while !queue.isEmpty, !ok {
                        let e = queue.removeFirst()
                        if ["AXButton", "AXCheckBox"].contains(AX.string(e, kAXRoleAttribute) ?? ""), AX.string(e, kAXTitleAttribute) == title || AX.string(e, kAXDescriptionAttribute) == title {
                            ok = AXUIElementPerformAction(e, kAXPressAction as CFString) == .success
                        }
                        // Form rows: a label followed by its unlabeled switch.
                        let kids = AX.children(e)
                        for (i, k) in kids.enumerated() where !ok && i + 1 < kids.count {
                            if AX.string(k, kAXRoleAttribute) == "AXStaticText", (AX.attr(k, kAXValueAttribute) as? String) == title || AX.string(k, kAXTitleAttribute) == title,
                               AX.string(kids[i + 1], kAXRoleAttribute) == "AXCheckBox" {
                                ok = AXUIElementPerformAction(kids[i + 1], kAXPressAction as CFString) == .success
                            }
                        }
                        queue.append(contentsOf: kids)
                    }
                    if ok { break }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { var r = updateFields(); r["pressed"] = ok; respond(id, r) }
            }
        case "menuPress":
            let ok = AppController.status?.press(cmd["title"] as? String ?? "") ?? false
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { var r = updateFields(); r["pressed"] = ok; respond(id, r) }
        case "notifications":
            UNUserNotificationCenter.current().getNotificationSettings { st in
                UNUserNotificationCenter.current().getDeliveredNotifications { list in
                    let items = list.map { ["title": $0.request.content.title, "body": $0.request.content.body] }
                    DispatchQueue.main.async { respond(id, ["auth": st.authorizationStatus.rawValue, "delivered": items]) }
                }
            }
        case "clickBanner":
            // Clicks our notification banner (or its entry) in Notification Center.
            let text = cmd["text"] as? String ?? ""
            Caret.queue.async {
                var result: [String: Any] = ["clicked": false]
                if let nc = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first {
                    let app = AX.app(nc.processIdentifier)
                    var queue = (AX.attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
                    var n = 0
                    while !queue.isEmpty, n < 2000 {
                        let e = queue.removeFirst()
                        n += 1
                        let label = [AX.string(e, kAXDescriptionAttribute), AX.string(e, kAXTitleAttribute), AX.string(e, kAXValueAttribute)]
                            .compactMap { $0 }.joined(separator: " ")
                        if label.contains(text) {
                            var names: CFArray?
                            AXUIElementCopyActionNames(e, &names)
                            let actions = (names as? [String]) ?? []
                            result["actions"] = actions
                            result["role"] = AX.string(e, kAXRoleAttribute) ?? ""
                            if actions.contains(kAXPressAction) {
                                result["clicked"] = AXUIElementPerformAction(e, kAXPressAction as CFString) == .success
                                break
                            }
                        }
                        queue.append(contentsOf: AX.children(e))
                    }
                    result["visited"] = n
                }
                DispatchQueue.main.async { respond(id, result) }
            }
        case "windowPNG":
            let title = cmd["title"] as? String ?? ""
            let w = NSApp.windows.first { $0.isVisible && $0.title == title && !$0.title.contains("Settings") && $0.frame.width < 600 }
            if let v = w?.contentView, let png = renderPNG(v), (try? png.write(to: URL(fileURLWithPath: cmd["path"] as? String ?? ""))) != nil {
                respond(id, ["ok": true])
            } else { respond(id, ["error": "no window"]) }
        case "browser":
            if (cmd["open"] as? Bool) == true { EmojiBrowser.show() }
            guard let b = EmojiBrowser.controller else { respond(id, ["error": "no browser"]); break }
            if let q = cmd["search"] as? String { b.searchField.stringValue = q; b.reload() }
            if let c = cmd["category"] as? String { b.categoryPopup.selectItem(withTitle: c); b.reload() }
            if let n = cmd["select"] as? Int {
                var flat: [IndexPath] = []
                for (si, sec) in b.sections.enumerated() { for ii in sec.items.indices { flat.append(IndexPath(item: ii, section: si)) } }
                if n < flat.count { b.select(flat[n]) }
            }
            if let press = cmd["press"] as? String {
                switch press {
                case "copy": b.copySelected()
                case "hide": b.toggleHidden()
                case "prefer": b.togglePreferred()
                case "addName": b.addName()
                case "showAll": b.showAllAgain()
                default: break
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + (cmd["wait"] as? Double ?? 0.5)) { respond(id, browserState()) }
        case "browserPNG":
            if let b = EmojiBrowser.controller, let v = b.window.contentView, let png = renderPNG(v),
               (try? png.write(to: URL(fileURLWithPath: cmd["path"] as? String ?? ""))) != nil {
                respond(id, ["ok": true])
            } else { respond(id, ["error": "no browser"]) }
        case "clipSave":
            let pb = NSPasteboard.general
            savedClipboard = (pb.pasteboardItems ?? []).map { item in item.types.compactMap { t in item.data(forType: t).map { (t, $0) } } }
            respond(id, ["items": savedClipboard?.count ?? 0, "types": savedClipboard?.map { $0.map { $0.0.rawValue } } ?? []])
        case "clipRestore":
            let pb = NSPasteboard.general
            pb.clearContents()
            let items: [NSPasteboardItem] = (savedClipboard ?? []).compactMap { pairs in
                guard !pairs.isEmpty else { return nil }
                let item = NSPasteboardItem()
                for (t, d) in pairs { item.setData(d, forType: t) }
                return item
            }
            if !items.isEmpty { pb.writeObjects(items) }
            respond(id, ["restored": items.count, "types": (pb.pasteboardItems ?? []).map { $0.types.map(\.rawValue) }])
        case "clearNotifications":
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            respond(id, ["ok": true])
        case "checkNow":
            Updater.shared.checkNow()
            respond(id, ["manualRunning": Updater.shared.manualRunning])
        case "alert":
            // The manual check's alert: texts and buttons, optional snapshot, optional click.
            guard let a = UpdateAlert.current, let w = UpdateAlert.window else {
                respond(id, ["open": false, "manualRunning": Updater.shared.manualRunning]); break
            }
            var r: [String: Any] = ["open": true, "title": a.title, "text": a.text, "buttons": a.buttons,
                                    "key": w.isKeyWindow, "manualRunning": Updater.shared.manualRunning]
            if let path = cmd["snapshot"] as? String, let v = w.contentView, let png = renderPNG(v) {
                r["snapshot"] = (try? png.write(to: URL(fileURLWithPath: path))) != nil
            }
            respond(id, r)
        case "set":
            SettingsStore.shared.update { st in
                if let v = cmd["skinTone"] as? Int { st.skinTone = v }
                if let v = cmd["minChars"] as? Int { st.minChars = v }
                if let v = cmd["trigger"] as? String { st.trigger = v }
            }
            let v = SettingsStore.shared.value
            respond(id, ["skinTone": v.skinTone, "minChars": v.minChars, "trigger": v.trigger])
        case "exclude":
            if let add = cmd["add"] as? String { _ = Rules.normalizedEntry(add).map { e in SettingsStore.shared.update { if !$0.excluded.contains(e) { $0.excluded.append(e) } } } }
            if let rm = cmd["remove"] as? String { SettingsStore.shared.update { $0.excluded.removeAll { $0.caseInsensitiveCompare(rm) == .orderedSame } } }
            Exclusions.shared.markDirty()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { respond(id, state()) }
        default:
            respond(id, ["error": "unknown command \(name)"])
        }
    }

    static func browserState() -> [String: Any] {
        guard let b = EmojiBrowser.controller else { return ["error": "no browser"] }
        let db = EmojiDB.all
        let flat = b.sections.flatMap { $0.items }
        return [
            "visible": b.window.isVisible,
            "key": b.window.isKeyWindow,
            "search": b.searchField.stringValue,
            "category": b.category,
            "count": b.countLabel.stringValue,
            "empty": b.emptyLabel.isHidden ? "" : b.emptyLabel.stringValue,
            "headings": b.sections.compactMap { $0.title },
            "first": flat.prefix(8).map { db[$0].name },
            "total": flat.count,
            "selected": b.selected.map { db[$0].name } ?? "",
            "selectedGlyph": b.selected.map { b.glyph($0) } ?? "",
            "description": b.descriptionLabel.stringValue,
            "names": b.namesLabel.stringValue,
            "tags": b.tagsLabel.stringValue,
            "hideTitle": b.hideButton.title,
            "preferTitle": b.preferButton.title,
            "copied": !b.copiedLabel.isHidden,
            "footer": b.footerLabel.stringValue,
            "showAllVisible": !b.showAllButton.isHidden,
            "hidden": SettingsStore.shared.value.hidden,
            "preferred": SettingsStore.shared.value.preferred,
            "firstResponder": String(describing: type(of: b.window.firstResponder ?? b.window)),
            "sheet": b.window.attachedSheet != nil,
        ]
    }

    static func selfUpdateState() -> [String: Any] {
        [
            "running": SelfUpdate.isRunning,
            "canUpdateInPlace": SelfUpdate.canUpdateInPlace,
            "windowOpen": SelfUpdate.window?.isVisible ?? false,
            "status": SelfUpdate.model.status,
            "fraction": SelfUpdate.model.fraction.map { $0 as Any } ?? NSNull(),
            "lastError": SelfUpdate.lastError,
            "alert": UpdateAlert.current.map { ["title": $0.title, "text": $0.text] as Any } ?? NSNull(),
            "version": appVersion,
            "bundle": Bundle.main.bundlePath,
        ]
    }

    static func updateFields() -> [String: Any] {
        let st = SettingsStore.shared.value
        return [
            "update_check": st.updateCheck.map { $0 as Any } ?? NSNull(),
            "last_update_check": st.lastUpdateCheck,
            "notified_version": st.notifiedVersion,
            "available": Updater.shared.available?.description ?? "",
            "promptVisible": UpdatePrompt.isVisible,
            "onboardingVisible": Onboarding.isVisible,
            "menu": AppController.status?.describe().map { $0["title"] as? String ?? "" } ?? [],
            "feed": Updater.shared.feedURL.absoluteString,
        ]
    }

    private static func updateState(_ id: String) { respond(id, updateFields()) }

    static func state() -> [String: Any] {
        let s = Popup.shared.snap
        var o: [String: Any] = [
            "enabled": SettingsStore.shared.value.enabled,
            "tap": KeyTap.shared.running,
            "accessibility": Permissions.accessibility,
            "inputMonitoring": Permissions.inputMonitoring,
            "blocked": Exclusions.shared.blocked.value,
            "decision": Exclusions.shared.lastDecision.value,
            "frontmost": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "",
            "popupShown": Popup.shared.isShown,
            "rows": s.visible ? s.rows.map { ($0.custom ? "custom:" : "") + $0.alias } : [],
            "sel": s.sel,
            "query": s.query,
            "caretSource": Caret.lastSource.value,
            "secureInput": IsSecureEventInputEnabled(),
            "settingsVisible": SettingsWindow.isVisible,
            "dockIcon": NSApp.activationPolicy() == .regular,
            "onboardingVisible": Onboarding.isVisible,
        ]
        if Popup.shared.isShown {
            let f = ScreenCoords.toQuartz(Popup.shared.frame)
            o["popupFrame"] = [f.minX, f.minY, f.width, f.height]
        }
        if let a = Popup.shared.lastAnchor { o["caret"] = [a.minX, a.minY, a.width, a.height] }
        return o
    }

    /// Focuses the element with this DOM id in the frontmost browser window.
    private static func focusDOM(_ domID: String) -> [String: Any] {
        guard let app = NSWorkspace.shared.frontmostApplication else { return ["error": "no app"] }
        let el = AX.app(app.processIdentifier)
        guard let win = AX.element(el, kAXFocusedWindowAttribute) else { return ["error": "no window"] }
        var queue: [(AXUIElement, Int)] = [(win, 0)]
        var n = 0
        while !queue.isEmpty && n < 3000 {
            let (e, d) = queue.removeFirst()
            n += 1
            if AX.string(e, "AXDOMIdentifier") == domID {
                let err = AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                usleep(200_000)
                return ["ok": err == .success, "err": err.rawValue, "role": AX.string(e, kAXRoleAttribute) ?? ""]
            }
            if d < 30 { for c in AX.children(e) { queue.append((c, d + 1)) } }
        }
        return ["error": "not found", "visited": n]
    }

    private static func focusedInfo() -> [String: Any] {
        guard let app = NSWorkspace.shared.frontmostApplication else { return ["error": "no app"] }
        let el = AX.app(app.processIdentifier)
        guard let f = AX.element(el, kAXFocusedUIElementAttribute) else { return ["error": "no focused element", "app": app.bundleIdentifier ?? ""] }
        var o: [String: Any] = ["app": app.bundleIdentifier ?? "", "role": AX.string(f, kAXRoleAttribute) ?? "",
                                "desc": AX.string(f, kAXDescriptionAttribute) ?? "", "title": AX.string(f, kAXTitleAttribute) ?? "",
                                "dom": AX.string(f, "AXDOMIdentifier") ?? ""]
        if let w = AX.element(el, kAXFocusedWindowAttribute) { o["window"] = AX.string(w, kAXTitleAttribute) ?? "" }
        if let v = AX.string(f, kAXValueAttribute) { o["value"] = String(v.suffix(400)) }
        if let r = AX.range(f, kAXSelectedTextRangeAttribute) { o["selection"] = [r.location, r.length] }
        if let c = Caret.find(pid: app.processIdentifier) { o["caret"] = [c.minX, c.minY, c.width, c.height] }
        o["caretSource"] = Caret.lastSource.value
        return o
    }

    // US keyboard positions, so apps that look at key codes see real keys.
    private static let keys: [Character: (Int, Bool)] = {
        var m: [Character: (Int, Bool)] = [:]
        let letters: [(Character, Int)] = [
            ("a", kVK_ANSI_A), ("b", kVK_ANSI_B), ("c", kVK_ANSI_C), ("d", kVK_ANSI_D), ("e", kVK_ANSI_E), ("f", kVK_ANSI_F),
            ("g", kVK_ANSI_G), ("h", kVK_ANSI_H), ("i", kVK_ANSI_I), ("j", kVK_ANSI_J), ("k", kVK_ANSI_K), ("l", kVK_ANSI_L),
            ("m", kVK_ANSI_M), ("n", kVK_ANSI_N), ("o", kVK_ANSI_O), ("p", kVK_ANSI_P), ("q", kVK_ANSI_Q), ("r", kVK_ANSI_R),
            ("s", kVK_ANSI_S), ("t", kVK_ANSI_T), ("u", kVK_ANSI_U), ("v", kVK_ANSI_V), ("w", kVK_ANSI_W), ("x", kVK_ANSI_X),
            ("y", kVK_ANSI_Y), ("z", kVK_ANSI_Z),
        ]
        for (c, k) in letters {
            m[c] = (k, false)
            m[Character(c.uppercased())] = (k, true)
        }
        let digits = [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        for (i, k) in digits.enumerated() { m[Character(String(i))] = (k, false) }
        let other: [(Character, Int, Bool)] = [
            (" ", kVK_Space, false), (":", kVK_ANSI_Semicolon, true), (";", kVK_ANSI_Semicolon, false),
            ("/", kVK_ANSI_Slash, false), (".", kVK_ANSI_Period, false), (",", kVK_ANSI_Comma, false),
            ("_", kVK_ANSI_Minus, true), ("-", kVK_ANSI_Minus, false), ("+", kVK_ANSI_Equal, true), ("=", kVK_ANSI_Equal, false),
            ("!", kVK_ANSI_1, true), ("?", kVK_ANSI_Slash, true), ("'", kVK_ANSI_Quote, false),
            ("\\", kVK_ANSI_Backslash, false), ("`", kVK_ANSI_Grave, false), ("@", kVK_ANSI_2, true),
        ]
        for (c, k, s) in other { m[c] = (k, s) }
        return m
    }()

    private static let specials: [String: (Int, CGEventFlags)] = [
        "enter": (kVK_Return, []), "tab": (kVK_Tab, []), "up": (kVK_UpArrow, []), "down": (kVK_DownArrow, []),
        "left": (kVK_LeftArrow, []), "right": (kVK_RightArrow, []), "esc": (kVK_Escape, []), "bs": (kVK_Delete, []),
        "cmd-a": (kVK_ANSI_A, .maskCommand), "cmd-n": (kVK_ANSI_N, .maskCommand), "cmd-w": (kVK_ANSI_W, .maskCommand),
        "ctrl-u": (kVK_ANSI_U, .maskControl), "ctrl-c": (kVK_ANSI_C, .maskControl), "cmd-delete": (kVK_Delete, .maskCommand),
        "shift-tab": (kVK_Tab, .maskShift), "cmd-z": (kVK_ANSI_Z, .maskCommand), "cmd-q": (kVK_ANSI_Q, .maskCommand), "cmd-c": (kVK_ANSI_C, .maskCommand), "delete": (kVK_Delete, []),
    ]

    private static func key(_ code: Int, flags: CGEventFlags, char: String?) {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(code), keyDown: down) else { continue }
            e.flags = flags
            if let char {
                let u = Array(char.utf16)
                e.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u)
            }
            e.post(tap: .cghidEventTap)
            usleep(12_000)
        }
    }

    /// Types `text`; `{enter}`, `{tab}`, `{up}`, `{down}`, `{esc}`, `{bs}`, `{cmd-a}`… press keys.
    static func typeText(_ text: String, delay: Double) {
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "{", let close = text[i...].firstIndex(of: "}") {
                let name = String(text[text.index(after: i)..<close])
                if let (code, flags) = specials[name] { key(code, flags: flags, char: nil) }
                i = text.index(after: close)
            } else {
                let c = text[i]
                if let (code, shift) = keys[c] {
                    key(code, flags: shift ? .maskShift : [], char: String(c))
                } else {
                    key(0, flags: [], char: String(c))
                }
                i = text.index(after: i)
            }
            usleep(useconds_t(delay * 1_000_000))
        }
    }

    static func click(_ p: CGPoint) {
        let src = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(60_000)
        CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(40_000)
        CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    }
}
#endif
