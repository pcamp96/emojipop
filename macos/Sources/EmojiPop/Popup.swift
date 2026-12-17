// The suggestion popup: a floating panel that never takes focus, placed at the caret.

import AppKit
import EmojiPopCore

private final class PopupPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class Popup {
    static let shared = Popup()

    // Layout, in points (same as the Windows popup's DIPs).
    static let width = PopupLayout.width
    static let row = PopupLayout.row
    static let pad = PopupLayout.pad

    private let panel: NSPanel
    private let rows = PopupRowsView()
    private(set) var snap = Snapshot()
    private var anchor: CGRect?
    private var anchorToken: UInt64 = 0
    private var askedToken: UInt64 = 0
    /// Quartz rect of the caret the popup is placed at (nil: the mouse), for tests.
    private(set) var lastAnchor: CGRect?

    var isShown: Bool { panel.isVisible }
    var frame: NSRect { panel.frame }

    private init() {
        panel = PopupPanel(
            contentRect: NSRect(x: 0, y: 0, width: Popup.width, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true)
        panel.level = .popUpMenu
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let effect = NSVisualEffectView()
        effect.material = .menu
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 9
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 0.5
        effect.layer?.borderColor = NSColor.separatorColor.cgColor
        rows.autoresizingMask = [.width, .height]
        effect.addSubview(rows)
        panel.contentView = effect
    }

    func update(_ s: Snapshot) {
        snap = s
        guard s.visible else { hide(); return }
        if anchorToken != s.token {
            if askedToken != s.token {
                askedToken = s.token
                let token = s.token
                guard let app = NSWorkspace.shared.frontmostApplication else { return }
                Caret.ask(pid: app.processIdentifier) { [weak self] r in
                    guard let self, self.askedToken == token else { return }
                    self.anchor = r
                    self.anchorToken = token
                    self.update(self.snap)
                }
            }
            return
        }
        show()
    }

    func hide() {
        if panel.isVisible { panel.orderOut(nil) }
        KeyTap.shared.popupRect.value = nil
    }

    private func show() {
        let quartzAnchor: CGRect
        if let a = anchor {
            quartzAnchor = a
            lastAnchor = a
        } else {
            let m = NSEvent.mouseLocation
            quartzAnchor = ScreenCoords.toQuartz(NSRect(x: m.x, y: m.y - 20, width: 1, height: 20))
            lastAnchor = nil
        }
        let a = ScreenCoords.toAppKit(quartzAnchor)
        let screen = NSScreen.screens.first { NSMouseInRect(NSPoint(x: a.minX, y: a.midY), $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens[0]
        let work = screen.visibleFrame
        let f = PopupLayout.frame(caret: a, rows: snap.rows.count, visible: work)
        rows.snap = snap
        rows.needsDisplay = true
        if let v = panel.contentView {
            v.effectiveAppearance.performAsCurrentDrawingAppearance {
                v.layer?.borderColor = NSColor.separatorColor.cgColor
            }
        }
        panel.setFrame(f, display: true)
        if !panel.isVisible { panel.orderFrontRegardless() }
        KeyTap.shared.popupRect.value = ScreenCoords.toQuartz(f)
    }

    /// Renders the popup to PNG data (no screen capture permission needed).
    func pngData() -> Data? {
        // The real panel is translucent; draw it over the menu background color.
        panel.contentView.flatMap { renderPNG($0, background: NSColor(name: nil) { a in
            a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.96, alpha: 1)
        }) }
    }
}

/// Draws the rows: emoji, then `:alias:` with the typed part emphasized.
final class PopupRowsView: NSView {
    var snap = Snapshot()

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let db = EmojiDB.all
        let tone = SettingsStore.shared.value.clampedSkinTone
        let pad = Popup.pad, rowH = Popup.row
        let emojiFont = NSFont.systemFont(ofSize: 19)
        let labelFont = NSFont.systemFont(ofSize: 14)
        let boldFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail

        for (i, idx) in snap.rows.enumerated() where idx < db.count {
            let top = pad + CGFloat(i) * rowH
            if i == snap.sel {
                NSColor.labelColor.withAlphaComponent(0.09).setFill()
                NSBezierPath(roundedRect: NSRect(x: pad, y: top, width: bounds.width - pad * 2, height: rowH),
                             xRadius: 5, yRadius: 5).fill()
                NSColor.controlAccentColor.setFill()
                NSBezierPath(roundedRect: NSRect(x: pad, y: top + 9, width: 3, height: rowH - 18),
                             xRadius: 1.5, yRadius: 1.5).fill()
            }
            let e = db[idx]
            let glyph = NSAttributedString(string: EmojiData.withSkinTone(e, tone), attributes: [.font: emojiFont])
            let gs = glyph.size()
            glyph.draw(at: NSPoint(x: pad + 12 + (28 - gs.width) / 2, y: top + (rowH - gs.height) / 2))

            // Show the alias that matched what was typed, with the typed part emphasized.
            let q = snap.query
            let alias = e.aliases.first { $0.contains(q) } ?? e.name
            let label = ":\(alias):"
            let text = NSMutableAttributedString(string: label, attributes: [
                .font: labelFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para,
            ])
            if !q.isEmpty, let r = label.range(of: q) {
                text.addAttributes([.font: boldFont, .foregroundColor: NSColor.labelColor], range: NSRange(r, in: label))
            }
            let left = pad + 48
            let lh = text.size().height
            text.draw(with: NSRect(x: left, y: top + (rowH - lh) / 2, width: bounds.width - left - pad - 8, height: lh),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let y = p.y - Popup.pad
        guard y >= 0 else { return }
        let row = Int(y / Popup.row)
        if row < snap.rows.count { KeyTap.shared.pick(row) }
    }
}
