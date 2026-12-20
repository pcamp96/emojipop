// Browse emoji: every emoji EmojiPop knows with its names, searchable, and a way to
// hide emoji from suggestions or suggest them first (design/emoji-browser.md).

import AppKit
import EmojiPopCore

enum EmojiBrowser {
    private(set) static var controller: BrowserController?

    /// Opens the window, or brings it to the front.
    static func show() {
        if controller == nil { controller = BrowserController() }
        NSApp.activate(ignoringOtherApps: true)
        controller?.present()
    }

    static var isVisible: Bool { controller?.window.isVisible ?? false }
}

/// A section of the grid: a category heading (nil for search results) and db indices.
struct BrowserSection {
    var title: String?
    var items: [Int]
}

final class BrowserController: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate, NSCollectionViewDelegateFlowLayout,
    NSSearchFieldDelegate, NSWindowDelegate {
    static let allTitle = "All"
    static let hiddenTitle = "Hidden"
    static let preferredTitle = "Suggested first"

    let window: NSWindow
    let searchField = NSSearchField()
    let categoryPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let countLabel = NSTextField(labelWithString: "")
    let collection = BrowserCollectionView()
    private let scroll = NSScrollView()
    let emptyLabel = NSTextField(labelWithString: "")

    // Details pane.
    let bigEmoji = NSTextField(labelWithString: "")
    let descriptionLabel = NSTextField(wrappingLabelWithString: "")
    let namesLabel = NSTextField(wrappingLabelWithString: "")
    let tagsLabel = NSTextField(wrappingLabelWithString: "")
    let copyButton = NSButton(title: "Copy emoji", target: nil, action: nil)
    let hideButton = NSButton(title: "Hide from suggestions", target: nil, action: nil)
    let preferButton = NSButton(title: "Suggest first", target: nil, action: nil)
    let addNameButton = NSButton(title: "Add a name…", target: nil, action: nil)
    let copiedLabel = NSTextField(labelWithString: "Copied")
    private var detailsStack = NSStackView()

    // Footer.
    let footerLabel = NSTextField(labelWithString: "")
    let showAllButton = NSButton(title: "Show all again", target: nil, action: nil)

    private(set) var sections: [BrowserSection] = []
    private(set) var selected: Int?
    private var settings = SettingsStore.shared.value
    private var observer: NSObjectProtocol?
    private let categories = EmojiData.categories(EmojiDB.all)

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Browse emoji"
        window.minSize = NSSize(width: 620, height: 440)
        window.isReleasedWhenClosed = false
        window.delegate = self
        collection.controller = self
        build()
        window.center()
        window.setFrameAutosaveName("EmojiPopBrowser")
        observer = NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.settingsChanged()
        }
        reload()
    }

    func present() {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(searchField)
    }

    // MARK: Layout

    private func build() {
        let content = NSView()
        window.contentView = content

        searchField.placeholderString = "Search emoji"
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        searchField.setAccessibilityLabel("Search emoji")

        categoryPopup.addItems(withTitles: [BrowserController.allTitle] + categories
            + [BrowserController.preferredTitle, BrowserController.hiddenTitle])
        categoryPopup.menu?.insertItem(.separator(), at: 1)
        categoryPopup.menu?.insertItem(.separator(), at: categoryPopup.numberOfItems - 2)
        categoryPopup.target = self
        categoryPopup.action = #selector(categoryChanged)
        categoryPopup.setAccessibilityLabel("Category")

        countLabel.textColor = .secondaryLabelColor
        countLabel.alignment = .right

        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: 44, height: 44)
        layout.minimumInteritemSpacing = 0
        layout.minimumLineSpacing = 0
        layout.sectionInset = NSEdgeInsets(top: 2, left: 8, bottom: 10, right: 8)
        collection.collectionViewLayout = layout
        collection.dataSource = self
        collection.delegate = self
        collection.isSelectable = true
        collection.allowsMultipleSelection = false
        collection.allowsEmptySelection = true
        collection.backgroundColors = [.clear]
        collection.register(EmojiCell.self, forItemWithIdentifier: EmojiCell.id)
        collection.register(BrowserHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                            withIdentifier: BrowserHeader.id)
        collection.setAccessibilityLabel("Emoji")
        scroll.documentView = collection
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true

        let gridBox = NSBox()
        gridBox.boxType = .custom
        gridBox.borderColor = .separatorColor
        gridBox.borderWidth = 1
        gridBox.cornerRadius = 8
        gridBox.fillColor = .controlBackgroundColor
        gridBox.contentViewMargins = .zero
        let gridContent = NSView()
        gridBox.contentView = gridContent
        for v in [scroll, emptyLabel] { v.translatesAutoresizingMaskIntoConstraints = false; gridContent.addSubview(v) }

        // Details.
        bigEmoji.font = .systemFont(ofSize: 56)
        bigEmoji.alignment = .center
        bigEmoji.setAccessibilityElement(false)
        descriptionLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        descriptionLabel.alignment = .center
        namesLabel.alignment = .center
        namesLabel.isSelectable = true
        tagsLabel.textColor = .secondaryLabelColor
        tagsLabel.alignment = .center
        copiedLabel.textColor = .secondaryLabelColor
        copiedLabel.alignment = .center
        copiedLabel.isHidden = true
        for (b, sel) in [(copyButton, #selector(copySelected)), (hideButton, #selector(toggleHidden)),
                       (preferButton, #selector(togglePreferred)), (addNameButton, #selector(addName))] {
            b.target = self
            b.action = sel
            b.bezelStyle = .rounded
            b.controlSize = .large
        }
        copyButton.keyEquivalent = "\r"
        detailsStack = NSStackView(views: [bigEmoji, descriptionLabel, namesLabel, tagsLabel, copyButton, copiedLabel, preferButton, hideButton, addNameButton])
        detailsStack.orientation = .vertical
        detailsStack.alignment = .centerX
        detailsStack.spacing = 8
        detailsStack.setCustomSpacing(14, after: tagsLabel)
        detailsStack.setCustomSpacing(2, after: copyButton)
        for v in [copyButton, preferButton, hideButton, addNameButton] { v.widthAnchor.constraint(equalToConstant: 190).isActive = true }
        for v in [descriptionLabel, namesLabel, tagsLabel] { v.preferredMaxLayoutWidth = 190 }

        // Footer.
        footerLabel.textColor = .secondaryLabelColor
        showAllButton.target = self
        showAllButton.action = #selector(showAllAgain)
        showAllButton.bezelStyle = .rounded

        for v in [searchField, categoryPopup, countLabel, gridBox, detailsStack, footerLabel, showAllButton] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        let m: CGFloat = 16
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: content.topAnchor, constant: m),
            searchField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: m),
            searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
            categoryPopup.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
            categoryPopup.leadingAnchor.constraint(equalTo: searchField.trailingAnchor, constant: 10),
            categoryPopup.widthAnchor.constraint(equalToConstant: 170),
            countLabel.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
            countLabel.leadingAnchor.constraint(greaterThanOrEqualTo: categoryPopup.trailingAnchor, constant: 10),
            countLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -m),
            searchField.widthAnchor.constraint(equalTo: content.widthAnchor, multiplier: 0.38),

            gridBox.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 12),
            gridBox.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: m),
            gridBox.bottomAnchor.constraint(equalTo: footerLabel.topAnchor, constant: -10),
            gridBox.trailingAnchor.constraint(equalTo: detailsStack.leadingAnchor, constant: -14),

            scroll.topAnchor.constraint(equalTo: gridContent.topAnchor, constant: 1),
            scroll.leadingAnchor.constraint(equalTo: gridContent.leadingAnchor, constant: 1),
            scroll.trailingAnchor.constraint(equalTo: gridContent.trailingAnchor, constant: -1),
            scroll.bottomAnchor.constraint(equalTo: gridContent.bottomAnchor, constant: -1),
            emptyLabel.centerXAnchor.constraint(equalTo: gridContent.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: gridContent.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: gridContent.widthAnchor, constant: -20),

            detailsStack.topAnchor.constraint(equalTo: gridBox.topAnchor, constant: 8),
            detailsStack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -m),
            detailsStack.widthAnchor.constraint(equalToConstant: 200),

            footerLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: m),
            footerLabel.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            showAllButton.centerYAnchor.constraint(equalTo: footerLabel.centerYAnchor),
            showAllButton.leadingAnchor.constraint(equalTo: footerLabel.trailingAnchor, constant: 10),
        ])
        window.initialFirstResponder = searchField
    }

    // MARK: Data

    var query: String { searchField.stringValue }
    var category: String { categoryPopup.titleOfSelectedItem ?? BrowserController.allTitle }
    private var hiddenSet: Set<String> { Set(settings.hidden) }
    private var preferredSet: Set<String> { Set(settings.preferred) }
    private var trigger: Character { settings.triggerChar }

    func reload() {
        let db = EmojiDB.all
        let hidden = hiddenSet
        let preferred = preferredSet
        let q = query.trimmingCharacters(in: .whitespaces)
        func inCategory(_ i: Int) -> Bool {
            switch category {
            case BrowserController.allTitle: return true
            case BrowserController.hiddenTitle: return hidden.contains(db[i].name)
            case BrowserController.preferredTitle: return preferred.contains(db[i].name)
            default: return db[i].category == category
            }
        }
        if q.trimmingCharacters(in: CharacterSet(charactersIn: ":" + String(trigger))).isEmpty {
            if category == BrowserController.allTitle {
                sections = categories.map { c in BrowserSection(title: c, items: db.indices.filter { db[$0].category == c }) }
            } else {
                sections = [BrowserSection(title: category, items: db.indices.filter(inCategory))]
            }
        } else {
            // The trigger character is ignored like colons.
            let cleaned = q.replacingOccurrences(of: String(trigger), with: " ")
            sections = [BrowserSection(title: nil, items: EmojiData.browse(db, cleaned).filter(inCategory))]
        }
        sections.removeAll { $0.items.isEmpty }
        let total = sections.reduce(0) { $0 + $1.items.count }
        let searching = !(q.trimmingCharacters(in: CharacterSet(charactersIn: ":" + String(trigger))).isEmpty)
        let n = NumberFormatter.localizedString(from: NSNumber(value: total), number: .decimal)
        countLabel.stringValue = searching ? (total == 1 ? "1 result" : "\(n) results") : "\(n) emoji"
        emptyLabel.isHidden = total > 0
        emptyLabel.stringValue = searching ? "No emoji match “\(q)”."
            : category == BrowserController.preferredTitle ? "No emoji are suggested first." : "No hidden emoji."
        collection.reloadData()
        // The first cell is selected when results change.
        if total > 0 {
            let first = IndexPath(item: 0, section: 0)
            collection.selectionIndexPaths = [first]
            collection.scrollToItems(at: [first], scrollPosition: .top)
            selected = sections[0].items[0]
        } else {
            selected = nil
        }
        updateDetails()
        updateFooter()
    }

    private func settingsChanged() {
        let new = SettingsStore.shared.value
        let changed = new.hidden != settings.hidden || new.preferred != settings.preferred || new.skinTone != settings.skinTone || new.trigger != settings.trigger
        settings = new
        guard changed else { return }
        if category == BrowserController.hiddenTitle || category == BrowserController.preferredTitle {
            let keep = selected
            reload()
            if let keep, let p = indexPath(of: keep) { select(p) }
        } else {
            collection.reloadItems(at: collection.indexPathsForVisibleItems())
            updateDetails()
            updateFooter()
        }
    }

    func indexPath(of dbIndex: Int) -> IndexPath? {
        for (s, sec) in sections.enumerated() {
            if let i = sec.items.firstIndex(of: dbIndex) { return IndexPath(item: i, section: s) }
        }
        return nil
    }

    func select(_ p: IndexPath) {
        collection.selectionIndexPaths = [p]
        collection.scrollToItems(at: [p], scrollPosition: .nearestHorizontalEdge)
        selected = sections[p.section].items[p.item]
        updateDetails()
    }

    func glyph(_ i: Int) -> String { EmojiData.withSkinTone(EmojiDB.all[i], settings.clampedSkinTone) }
    func isHidden(_ i: Int) -> Bool { hiddenSet.contains(EmojiDB.all[i].name) }
    func isPreferred(_ i: Int) -> Bool { preferredSet.contains(EmojiDB.all[i].name) }
    func label(_ name: String) -> String { "\(trigger)\(name)\(trigger)" }

    private func updateDetails() {
        let has = selected != nil
        for v in [copyButton, preferButton, hideButton, addNameButton] { v.isEnabled = has }
        guard let i = selected else {
            bigEmoji.stringValue = ""
            descriptionLabel.stringValue = ""
            namesLabel.stringValue = ""
            tagsLabel.stringValue = ""
            return
        }
        let e = EmojiDB.all[i]
        bigEmoji.stringValue = glyph(i)
        bigEmoji.alphaValue = isHidden(i) ? 0.35 : 1
        descriptionLabel.stringValue = e.description.prefix(1).uppercased() + e.description.dropFirst()
        let names = NSMutableAttributedString()
        for (n, a) in e.aliases.enumerated() {
            if n > 0 { names.append(NSAttributedString(string: "  ")) }
            names.append(NSAttributedString(string: label(a), attributes: [
                .font: n == 0 ? NSFont.systemFont(ofSize: 13, weight: .semibold) : NSFont.systemFont(ofSize: 13),
                .foregroundColor: n == 0 ? NSColor.labelColor : NSColor.secondaryLabelColor,
            ]))
        }
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        names.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: names.length))
        namesLabel.attributedStringValue = names
        tagsLabel.stringValue = e.tags.joined(separator: ", ")
        tagsLabel.isHidden = e.tags.isEmpty
        hideButton.title = isHidden(i) ? "Show in suggestions" : "Hide from suggestions"
        preferButton.title = isPreferred(i) ? "Don't suggest first" : "Suggest first"
        preferButton.toolTip = "When what you type is the start of one of its names, it comes before the other matches."
    }

    private func updateFooter() {
        let n = settings.hidden.filter { name in EmojiDB.all.contains { $0.name == name } }.count
        footerLabel.stringValue = n > 0 ? "Hidden emoji are never suggested. \(n) hidden" : "Hidden emoji are never suggested."
        showAllButton.isHidden = n == 0
    }

    var hiddenCount: Int { settings.hidden.filter { name in EmojiDB.all.contains { $0.name == name } }.count }

    // MARK: Actions

    @objc func copySelected() {
        guard let i = selected else { return }
        // A user action: the clipboard is not restored.
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(glyph(i), forType: .string)
        copiedLabel.isHidden = false
        NSAccessibility.post(element: copiedLabel, notification: .announcementRequested,
                             userInfo: [.announcement: "Copied", .priority: NSAccessibilityPriorityLevel.high.rawValue])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.copiedLabel.isHidden = true }
    }

    @objc func toggleHidden() {
        guard let i = selected else { return }
        let name = EmojiDB.all[i].name
        let hide = !isHidden(i)
        SettingsStore.shared.update { $0.setHidden(name, hide) }
    }

    @objc func togglePreferred() {
        guard let i = selected else { return }
        let name = EmojiDB.all[i].name
        let on = !isPreferred(i)
        SettingsStore.shared.update { $0.setPreferred(name, on) }
    }

    @objc func addName() {
        guard let i = selected else { return }
        SettingsWindow.showAddShortcut(prefillEmoji: glyph(i))
    }

    @objc func showAllAgain() {
        let n = hiddenCount
        guard n > 0 else { return }
        let alert = NSAlert()
        alert.messageText = "Show all \(n) hidden emoji again?"
        alert.addButton(withTitle: "Show All")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { SettingsStore.shared.update { $0.hidden = [] } }
        }
    }

    @objc func categoryChanged() { reload() }

    /// Esc: clear the search first, then close.
    func escape() {
        if !searchField.stringValue.isEmpty {
            searchField.stringValue = ""
            reload()
            window.makeFirstResponder(searchField)
        } else {
            window.performClose(nil)
        }
    }

    // MARK: Search field

    func controlTextDidChange(_ obj: Notification) { reload() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.moveDown(_:)):
            window.makeFirstResponder(collection)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            copySelected()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            escape()
            return true
        default:
            return false
        }
    }

    // MARK: Collection view

    func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        sections[section].items.count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: EmojiCell.id, for: indexPath) as! EmojiCell
        let i = sections[indexPath.section].items[indexPath.item]
        let e = EmojiDB.all[i]
        item.configure(glyph: glyph(i), hidden: isHidden(i), preferred: isPreferred(i), description: e.description, name: label(e.name), controller: self)
        item.isSelected = collectionView.selectionIndexPaths.contains(indexPath)
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                        at indexPath: IndexPath) -> NSView {
        let v = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: BrowserHeader.id, for: indexPath) as! BrowserHeader
        v.label.stringValue = sections[indexPath.section].title ?? ""
        return v
    }

    func collectionView(_ collectionView: NSCollectionView, layout: NSCollectionViewLayout, referenceSizeForHeaderInSection section: Int) -> NSSize {
        sections[section].title == nil ? NSSize(width: 0, height: 6) : NSSize(width: collectionView.bounds.width, height: 30)
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        guard let p = indexPaths.first else { return }
        selected = sections[p.section].items[p.item]
        updateDetails()
    }

    // MARK: Window

    func windowWillClose(_ notification: Notification) {
        searchField.stringValue = ""
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if collection.numberOfSections == 0 { reload() }
    }
}

/// Grid keys: Return copies, Delete hides/shows, Cmd+C copies, Esc clears the search or closes.
final class BrowserCollectionView: NSCollectionView {
    weak var controller: BrowserController?

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case 36, 76: controller?.copySelected()
        case 51, 117: controller?.toggleHidden()
        case 53: controller?.escape()
        default: super.keyDown(with: event)
        }
    }

    @objc func copy(_ sender: Any?) { controller?.copySelected() }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok, selectionIndexPaths.isEmpty, numberOfSections > 0, numberOfItems(inSection: 0) > 0 {
            controller?.select(IndexPath(item: 0, section: 0))
        }
        return ok
    }
}

final class BrowserHeader: NSView, NSCollectionViewElement {
    static let id = NSUserInterfaceItemIdentifier("BrowserHeader")
    let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setAccessibilityRole(.staticText)
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class EmojiCell: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("EmojiCell")
    private var cell: EmojiCellView { view as! EmojiCellView }

    override func loadView() { view = EmojiCellView(frame: NSRect(x: 0, y: 0, width: 44, height: 44)) }

    func configure(glyph: String, hidden: Bool, preferred: Bool, description: String, name: String, controller: BrowserController) {
        cell.glyph = glyph
        cell.hiddenEmoji = hidden
        cell.preferredEmoji = preferred
        cell.controller = controller
        cell.toolTip = name
        let state = hidden ? ", hidden" : preferred ? ", suggested first" : ""
        cell.setAccessibilityLabel("\(description), \(name)\(state)")
        cell.needsDisplay = true
    }

    override var isSelected: Bool {
        didSet {
            cell.selectedCell = isSelected
            cell.setAccessibilitySelected(isSelected)
            cell.needsDisplay = true
        }
    }
}

final class EmojiCellView: NSView {
    var glyph = ""
    var hiddenEmoji = false
    var preferredEmoji = false
    var selectedCell = false
    weak var controller: BrowserController?
    private static let font = NSFont.systemFont(ofSize: 30)
    private static let mark: NSImage? = NSImage(systemSymbolName: "eye.slash.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.secondaryLabelColor])))
    private static let star: NSImage? = NSImage(systemSymbolName: "star.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.systemYellow])))

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 2, dy: 2)
        if selectedCell {
            NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
            NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7).fill()
            NSColor.controlAccentColor.setStroke()
            let ring = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
            ring.lineWidth = window?.firstResponder === superview ? 2.5 : 1.5
            ring.stroke()
        }
        let s = NSAttributedString(string: glyph, attributes: [.font: EmojiCellView.font])
        let size = s.size()
        let p = NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2)
        if hiddenEmoji {
            NSGraphicsContext.current?.cgContext.setAlpha(0.35)
            s.draw(at: p)
            NSGraphicsContext.current?.cgContext.setAlpha(1)
            EmojiCellView.mark?.draw(in: NSRect(x: bounds.maxX - 15, y: 4, width: 11, height: 11))
        } else {
            s.draw(at: p)
            if preferredEmoji { EmojiCellView.star?.draw(in: NSRect(x: bounds.maxX - 15, y: 4, width: 11, height: 11)) }
        }
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if event.clickCount == 2 { controller?.copySelected() }
    }
}
