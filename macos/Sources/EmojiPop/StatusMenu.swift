// The menu bar icon and its menu: Settings…, Enabled, Quit.

import AppKit

final class StatusMenu: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private let enabledItem = NSMenuItem(title: "Enabled", action: #selector(toggleEnabled), keyEquivalent: "")
    private let permissionItem = NSMenuItem(title: "Allow Access…", action: #selector(showPermissions), keyEquivalent: "")
    private let updateItem = NSMenuItem(title: "Update…", action: #selector(openUpdate), keyEquivalent: "")
    private let updateSeparator = NSMenuItem.separator()

    override init() {
        super.init()
        item.button?.image = StatusMenu.icon()
        item.button?.toolTip = "EmojiPop"
        item.button?.setAccessibilityLabel("EmojiPop")

        let settings = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        let browse = NSMenuItem(title: "Browse emoji…", action: #selector(showBrowser), keyEquivalent: "")
        let quit = NSMenuItem(title: "Quit EmojiPop", action: #selector(quit), keyEquivalent: "q")
        let checkNow = NSMenuItem(title: "Check for updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        for i in [updateItem, permissionItem, settings, browse, enabledItem, checkNow, quit] { i.target = self }
        menu.addItem(updateItem)
        menu.addItem(updateSeparator)
        menu.addItem(permissionItem)
        menu.addItem(settings)
        menu.addItem(browse)
        menu.addItem(enabledItem)
        menu.addItem(.separator())
        menu.addItem(checkNow)
        menu.addItem(quit)
        menu.delegate = self
        item.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        enabledItem.state = SettingsStore.shared.value.enabled ? .on : .off
        permissionItem.isHidden = Permissions.all && KeyTap.shared.running
        if let v = Updater.shared.available {
            updateItem.title = "Update to \(v)…"
            updateItem.isHidden = false
        } else {
            updateItem.isHidden = true
        }
        updateSeparator.isHidden = updateItem.isHidden
    }

    @objc func openUpdate() { Updater.shared.openAvailable() }
    @objc func checkForUpdates() { Updater.shared.checkNow() }

    /// Titles and states of the menu items, for tests.
    func describe() -> [[String: Any]] {
        menuNeedsUpdate(menu)
        return menu.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map { ["title": $0.title, "on": $0.state == .on] }
    }

    /// Chooses a visible menu item by title, as a click would (tests).
    @discardableResult
    func press(_ title: String) -> Bool {
        menuNeedsUpdate(menu)
        guard let i = menu.items.firstIndex(where: { !$0.isHidden && $0.title == title }) else { return false }
        menu.performActionForItem(at: i)
        return true
    }

    @objc func showSettings() { SettingsWindow.show() }
    @objc func showBrowser() { EmojiBrowser.show() }
    @objc func showPermissions() { Onboarding.show() }
    @objc func quit() { NSApp.terminate(nil) }

    @objc func toggleEnabled() {
        AppController.setEnabled(!SettingsStore.shared.value.enabled)
    }

    /// A sideways colon-smile, drawn as a template image so it follows the menu bar's color.
    static func icon() -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.set()
            let tile = NSBezierPath(roundedRect: NSRect(x: 1.5, y: 1.5, width: 15, height: 15), xRadius: 4, yRadius: 4)
            tile.lineWidth = 1.5
            tile.stroke()
            // Eyes (the colon) and the ")" mouth, from the app icon's geometry.
            for cy in [6.6, 11.4] {
                NSBezierPath(ovalIn: NSRect(x: 5.0, y: cy - 1.25, width: 2.5, height: 2.5)).fill()
            }
            let mouth = NSBezierPath()
            mouth.appendArc(withCenter: NSPoint(x: 7.6, y: 9), radius: 5.0, startAngle: -58, endAngle: 58)
            mouth.lineWidth = 1.6
            mouth.lineCapStyle = .round
            mouth.stroke()
            return true
        }
        img.isTemplate = true
        return img
    }
}
