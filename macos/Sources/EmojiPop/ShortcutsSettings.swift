// Settings › Your shortcuts: the user's own names for emoji, text snippets and images.

import AppKit
import EmojiPopCore
import SwiftUI
import UniformTypeIdentifiers

/// What the add/edit sheet is working on.
struct ShortcutEditorTarget: Identifiable {
    let id = UUID()
    /// Nil when adding.
    let original: CustomEntry?
    /// From the emoji browser's "Add a name…": the emoji to fill in.
    var prefillEmoji: String? = nil
}

extension SettingsModel {
    var customNames: [String] { settings.custom.map(\.name) }

    func imageExists(_ file: String) -> Bool {
        FileManager.default.fileExists(atPath: SettingsStore.shared.imageURL(file).path)
    }

    /// Adds or replaces an entry. `newImage` is a picked file to copy into the images folder.
    /// Returns an error message, or nil when saved.
    @discardableResult
    func saveCustom(name rawName: String, kind: CustomEntry.Kind?, newImage: URL?, replacing original: CustomEntry?,
                    expand: Bool = false) -> String? {
        let others = customNames.filter { $0 != original?.name }
        let t = settings.triggerChar
        if let problem = CustomShortcuts.nameProblem(rawName, existing: others, trigger: t) { return problem }
        guard let name = CustomShortcuts.normalizeName(rawName, trigger: t) else { return "Enter a shortcode." }
        var finalKind = kind
        if let newImage {
            do {
                finalKind = .image(try CustomShortcuts.importImage(from: newImage, name: name, into: SettingsStore.shared.imagesDir))
            } catch let e as CustomShortcuts.ImportError {
                return e.description
            } catch {
                return "That file couldn't be read."
            }
        }
        guard let finalKind else { return "Choose what it inserts." }
        let entry = CustomEntry(name: name, kind: finalKind, expand: expand)
        var list = settings.custom
        if let original, let i = list.firstIndex(where: { $0.name == original.name }) {
            list[i] = entry
        } else {
            list.append(entry)
        }
        set { $0.custom = list }
        // A replaced image goes away once nothing uses it.
        if case .image(let old)? = original?.kind {
            CustomShortcuts.deleteImageIfUnused(old, entries: list, dir: SettingsStore.shared.imagesDir)
        }
        return nil
    }

    func removeCustom(_ name: String) {
        guard let e = settings.custom.first(where: { $0.name == name }) else { return }
        let list = settings.custom.filter { $0.name != name }
        set { $0.custom = list }
        if case .image(let f) = e.kind {
            CustomShortcuts.deleteImageIfUnused(f, entries: list, dir: SettingsStore.shared.imagesDir)
        }
    }
}

/// An image view that animates GIFs.
struct AnimatedImage: NSViewRepresentable {
    let url: URL?

    func makeNSView(context: Context) -> NSImageView {
        let v = NSImageView()
        v.imageScaling = .scaleProportionallyUpOrDown
        v.animates = true
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return v
    }

    func updateNSView(_ v: NSImageView, context: Context) {
        let path = url?.path
        if v.toolTip != path {
            v.image = path.flatMap { NSImage(contentsOfFile: $0) }
            v.toolTip = path
        }
    }
}

struct ShortcutPreview: View {
    let entry: CustomEntry
    let missing: Bool

    var body: some View {
        Group {
            switch entry.kind {
            case .emoji(let e):
                Text(e).font(.system(size: 20))
            case .text:
                Image(systemName: "text.alignleft").foregroundStyle(.secondary)
            case .image(let f):
                if missing {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                } else {
                    AnimatedImage(url: SettingsStore.shared.imageURL(f))
                }
            }
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
    }
}

struct ShortcutRow: View {
    let entry: CustomEntry
    let missing: Bool
    var trigger: Character = ":"

    private var detail: String {
        switch entry.kind {
        case .emoji(let e): return e
        case .text(let t): return CustomShortcuts.firstLine(t)
        case .image(let f): return missing ? "\(f) (file missing)" : f
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            ShortcutPreview(entry: entry, missing: missing)
            Text("\(trigger)\(entry.name)\(trigger)").fontWeight(.medium)
            if entry.expand {
                Text("Expands")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel("expands as you type")
            }
            Text(detail)
                .foregroundStyle(missing ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

struct ShortcutsTab: View {
    @ObservedObject var model: SettingsModel
    @State private var selection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Your own names for emoji, text snippets and images. They come first in the list; type \(model.settings.trigger)name like any shortcode.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List(selection: $selection) {
                ForEach(model.settings.custom, id: \.name) { e in
                    ShortcutRow(entry: e, missing: { if case .image(let f) = e.kind { return !model.imageExists(f) }; return false }(),
                                trigger: model.settings.triggerChar)
                        .tag(e.name)
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .contextMenu(forSelectionType: String.self) { names in
                if let n = names.first {
                    Button("Edit…") { edit(n) }
                    Button("Remove") { remove(n) }
                }
            } primaryAction: { names in
                if let n = names.first { edit(n) }
            }
            .overlay {
                if model.settings.custom.isEmpty {
                    Text("No shortcuts yet. Click Add… to make one, like :shrug for ¯\\_(ツ)_/¯.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding()
                }
            }
            HStack {
                Button("Add…") { model.editing = ShortcutEditorTarget(original: nil) }
                Button("Edit…") { if let s = selection { edit(s) } }.disabled(selection == nil)
                Button("Remove") { if let s = selection { remove(s) } }.disabled(selection == nil)
                Spacer()
                Button("Browse emoji…") { EmojiBrowser.show() }
            }
            Divider().padding(.vertical, 4)
            Toggle("Use my shortcuts in skipped apps", isOn: Binding(
                get: { model.settings.customInSkipped },
                set: { v in model.set { $0.customInSkipped = v } }))
            Text("In skipped apps and sites, offer only your shortcuts. Built-in emoji stay off there.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .sheet(item: $model.editing) { target in
            ShortcutEditor(model: model, original: target.original, prefillEmoji: target.prefillEmoji)
                .id(target.id)
        }
    }

    private func edit(_ name: String) {
        guard let e = model.settings.custom.first(where: { $0.name == name }) else { return }
        model.editing = ShortcutEditorTarget(original: e)
    }

    private func remove(_ name: String) {
        model.removeCustom(name)
        if selection == name { selection = nil }
    }
}

struct ShortcutEditor: View {
    enum KindChoice: String, CaseIterable, Identifiable {
        case emoji = "Emoji", text = "Text", image = "Image"
        var id: String { rawValue }
    }

    @ObservedObject var model: SettingsModel
    let original: CustomEntry?
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var choice: KindChoice
    @State private var emojiInput: String
    @State private var text: String
    @State private var pickedImage: URL?
    @State private var keptImage: String?
    @State private var expand: Bool
    @State private var error: String?

    init(model: SettingsModel, original: CustomEntry?, prefillEmoji: String? = nil) {
        self.model = model
        self.original = original
        _name = State(initialValue: original?.name ?? "")
        _expand = State(initialValue: original?.expand ?? false)
        switch original?.kind {
        case .emoji(let e)?:
            _choice = State(initialValue: .emoji); _emojiInput = State(initialValue: e); _text = State(initialValue: ""); _keptImage = State(initialValue: nil)
        case .text(let t)?:
            _choice = State(initialValue: .text); _emojiInput = State(initialValue: ""); _text = State(initialValue: t); _keptImage = State(initialValue: nil)
        case .image(let f)?:
            _choice = State(initialValue: .image); _emojiInput = State(initialValue: ""); _text = State(initialValue: ""); _keptImage = State(initialValue: f)
        case nil:
            _choice = State(initialValue: .emoji); _emojiInput = State(initialValue: prefillEmoji ?? ""); _text = State(initialValue: ""); _keptImage = State(initialValue: nil)
        }
    }

    private var trigger: Character { model.settings.triggerChar }

    private var nameProblem: String? {
        CustomShortcuts.nameProblem(name, existing: model.customNames.filter { $0 != original?.name }, trigger: trigger)
    }

    private var resolved: CustomShortcuts.EmojiResolution {
        CustomShortcuts.resolveEmoji(emojiInput, db: EmojiDB.all, trigger: trigger)
    }

    private var imageURL: URL? {
        pickedImage ?? keptImage.map { SettingsStore.shared.imageURL($0) }
    }

    private var keptImageMissing: Bool {
        pickedImage == nil && keptImage.map { !model.imageExists($0) } == true
    }

    private var kind: CustomEntry.Kind? {
        switch choice {
        case .emoji:
            if case .emoji(let e) = resolved { return .emoji(e) }
            return nil
        case .text:
            return text.isEmpty ? nil : .text(text)
        case .image:
            if pickedImage != nil { return nil } // imported on save
            return keptImage.map { .image($0) }
        }
    }

    private var valid: Bool {
        guard nameProblem == nil else { return false }
        return choice == .image ? (pickedImage != nil || (keptImage != nil && !keptImageMissing)) : kind != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(original == nil ? "Add a Shortcut" : "Edit :\(original!.name):").font(.headline)
            Form {
                TextField("Shortcode", text: $name, prompt: Text("lol"))
                if !name.isEmpty, let p = nameProblem {
                    Text(p).font(.caption).foregroundStyle(.red)
                } else if let n = CustomShortcuts.normalizeName(name, trigger: trigger) {
                    Text(expand ? "Type \(trigger)\(n), or just \(n) as a word." : "Type \(trigger)\(n) to use it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Picker("Inserts", selection: $choice) {
                    ForEach(KindChoice.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)

                switch choice {
                case .emoji:
                    HStack {
                        TextField("Emoji", text: $emojiInput, prompt: Text("😂 or joy"))
                        if case .emoji(let e) = resolved {
                            Text(e).font(.system(size: 24)).accessibilityLabel("Inserts \(e)")
                        }
                    }
                    Group {
                        switch resolved {
                        case .emoji, .empty: Text("Type or paste an emoji, or an existing shortcode like joy.").foregroundStyle(.secondary)
                        case .unknownName(let n): Text("No emoji is called \(trigger)\(n)\(trigger).").foregroundStyle(.red)
                        case .invalid: Text("Enter one emoji, or a shortcode like joy.").foregroundStyle(.red)
                        }
                    }
                    .font(.caption)
                case .text:
                    TextEditor(text: $text)
                        .font(.body)
                        .frame(minHeight: 110)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(nsColor: .separatorColor)))
                        .accessibilityLabel("Text")
                    Text("Short single lines are typed; longer or multi-line text is pasted.").font(.caption).foregroundStyle(.secondary)
                case .image:
                    HStack(alignment: .top, spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor))
                            if keptImageMissing {
                                Text("File missing").font(.caption).foregroundStyle(.orange)
                            } else if let u = imageURL {
                                AnimatedImage(url: u).padding(4)
                            } else {
                                Image(systemName: "photo").font(.title).foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 96, height: 96)
                        VStack(alignment: .leading, spacing: 6) {
                            Button("Choose Image…", action: chooseImage)
                            Text(pickedImage?.lastPathComponent ?? keptImage ?? "PNG, JPEG or GIF, up to 10 MB.")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            Text("Pasted into the app. Apps that don't take images get nothing.")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Toggle(isOn: $expand) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Expand as soon as I type the name (no \(trigger == ":" ? "colon" : String(trigger)))")
                        Text("Pick a name you'd never type by accident, like kkem.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            if let error {
                Text(error).foregroundStyle(.red).font(.callout)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .padding(20)
        .frame(width: 460, height: choice == .text ? 560 : choice == .image ? 520 : 440)
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .gif]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a PNG, JPEG or GIF image (up to 10 MB)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        if size > CustomShortcuts.maxImageBytes {
            error = CustomShortcuts.ImportError.tooLarge.description
            return
        }
        error = nil
        pickedImage = url
    }

    private func save() {
        if let e = model.saveCustom(name: name, kind: kind, newImage: choice == .image ? pickedImage : nil, replacing: original, expand: expand) {
            error = e
        } else {
            dismiss()
        }
    }
}
