// EmojiPop for macOS: type `:name` anywhere and pick an emoji from a popup at the caret.
//
// Launching it while it's already running opens Settings in the running copy.

import AppKit
import Carbon
import EmojiPopCore

enum AppController {
    static var status: StatusMenu?

    static func setEnabled(_ on: Bool) {
        SettingsStore.shared.update { $0.enabled = on }
        KeyTap.shared.enabled.value = on
        if !on { KeyTap.shared.reset() }
    }

    /// Starts the event tap once macOS allows it; restarts it if Input Monitoring was granted later.
    static func ensureTap() {
        let listen = Permissions.inputMonitoring
        if KeyTap.shared.running {
            if listen && !tapHadListenAccess {
                KeyTap.shared.stop()
                if KeyTap.shared.start() { tapHadListenAccess = true }
            }
            return
        }
        guard Permissions.accessibility else { return }
        if KeyTap.shared.start() { tapHadListenAccess = listen }
    }

    private static var tapHadListenAccess = false
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var permissionTimer: Timer?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Single instance: hand over to the running copy and quit.
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: appBundleID)
            .filter { $0.processIdentifier != getpid() }
        if !others.isEmpty {
            DistributedNotificationCenter.default().postNotificationName(
                .showSettingsRequest, object: nil, userInfo: nil, deliverImmediately: true)
            exit(0)
        }
    }

    /// Menu bar apps have no visible main menu, but its key equivalents still work: this gives
    /// EmojiPop's windows Cut/Copy/Paste/Select All/Undo and Close.
    private func installMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        // EmojiPop lives in the menu bar, so ⌘Q closes the window in front (Settings, the emoji
        // browser) instead of quitting. Quit stays in the menu bar menu and on the Dock icon.
        let closeItem = appMenu.addItem(withTitle: "Close Window", action: #selector(closeFrontWindow(_:)), keyEquivalent: "q")
        closeItem.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit EmojiPop", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = window
        main.addItem(windowItem)
        NSApp.mainMenu = main
    }

    @objc func closeFrontWindow(_ sender: Any?) {
        let front = NSApp.keyWindow ?? NSApp.mainWindow
            ?? NSApp.orderedWindows.first { $0.isVisible && $0.styleMask.contains(.titled) }
        front?.performClose(sender)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installMainMenu()
        _ = EmojiDB.all
        let settings = SettingsStore.shared.value
        KeyTap.shared.enabled.value = settings.enabled
        AppController.status = StatusMenu()
        _ = Popup.shared
        Exclusions.shared.start()

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            KeyTap.shared.reset()
            Exclusions.shared.markDirty()
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                Caret.queue.async { AX.enableAccessibility(for: app) }
            }
        }
        ws.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                AX.forget(pid: app.processIdentifier)
            }
        }
        if let app = NSWorkspace.shared.frontmostApplication {
            Caret.queue.async { AX.enableAccessibility(for: app) }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: .showSettingsRequest, object: nil, queue: .main) { _ in SettingsWindow.show() }

        AppController.ensureTap()
        // Keep checking: access can be granted (or revoked) at any time.
        let t = Timer(timeInterval: 2, repeats: true) { _ in AppController.ensureTap() }
        RunLoop.main.add(t, forMode: .common)
        permissionTimer = t

        Updater.shared.start()
        let firstRun = !settings.welcomed
        if firstRun { SettingsStore.shared.update { $0.welcomed = true } }
        if firstRun || !Permissions.all || !KeyTap.shared.running {
            Onboarding.show() // asks about updates as its last step
        } else {
            if !launchedAtLogin() { SettingsWindow.show() }
            // Upgraders from 0.4.0 and earlier: ask once, a few seconds after launch.
            UpdatePrompt.showIfNeeded()
        }

        #if EMOJIPOP_TESTDRIVER
        TestDriver.start()
        #endif
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Clicking our notification also "reopens" the app; that click only opens the download.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            if Date().timeIntervalSince(Updater.shared.lastNotificationClick) > 2 { SettingsWindow.show() }
        }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        KeyTap.shared.stop()
        SettingsStore.shared.flush()
    }

    /// True when macOS started us as a login item, so we stay in the menu bar quietly.
    private func launchedAtLogin() -> Bool {
        if let event = NSAppleEventManager.shared().currentAppleEvent,
           event.eventID == kAEOpenApplication,
           event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem {
            return true
        }
        // Login items can start before any Apple event arrives; a fresh boot is a good hint too.
        return ProcessInfo.processInfo.systemUptime < 300
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
