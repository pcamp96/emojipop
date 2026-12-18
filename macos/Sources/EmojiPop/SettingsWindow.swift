// The Settings window: general options and the list of apps and websites to stay out of.

import AppKit
import EmojiPopCore
import ServiceManagement
import SwiftUI

enum LoginItem {
    static var status: SMAppService.Status { SMAppService.mainApp.status }
    static var isOn: Bool { status == .enabled || status == .requiresApproval }

    static func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            Log.info("login item \(on ? "register" : "unregister") failed: \(error)")
        }
    }
}

/// Six 👋 swatches as a radio group: click, or Tab to the row and use the arrow keys.
struct SkinTonePicker: View {
    @Binding var selection: Int
    @FocusState private var focused: Bool
    static let names = ["Default skin tone (yellow)", "Light skin tone", "Medium-light skin tone", "Medium skin tone",
                        "Medium-dark skin tone", "Dark skin tone"]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<6) { i in
                Button { selection = i } label: {
                    Text(SettingsView.toneSample(i))
                        .font(.system(size: 24))
                        .frame(width: 38, height: 38)
                        .background(RoundedRectangle(cornerRadius: 9).fill(selection == i ? Color.accentColor.opacity(0.18) : .clear))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(selection == i ? Color.accentColor : .clear, lineWidth: 2))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help(SkinTonePicker.names[i])
                .accessibilityLabel(SkinTonePicker.names[i])
                .accessibilityAddTraits(selection == i ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(2)
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.accentColor.opacity(focused ? 0.8 : 0), lineWidth: 3))
        .focusable()
        .focused($focused)
        .onMoveCommand { dir in
            switch dir {
            case .left, .up: selection = max(0, selection - 1)
            case .right, .down: selection = min(5, selection + 1)
            default: break
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Skin tone")
        .accessibilityValue(SkinTonePicker.names[selection])
    }
}

enum SettingsTab: Hashable {
    case general, skipped, shortcuts
}

/// Mirrors the settings store for SwiftUI.
final class SettingsModel: ObservableObject {
    @Published var settings = SettingsStore.shared.value
    @Published var tab = SettingsTab.general
    /// The shortcut add/edit sheet, when open.
    @Published var editing: ShortcutEditorTarget?
    @Published var loginItemOn = LoginItem.isOn
    @Published var loginNeedsApproval = LoginItem.status == .requiresApproval
    @Published var accessibility = Permissions.accessibility
    @Published var inputMonitoring = Permissions.inputMonitoring
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?

    init() {
        observers.append(NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reload()
        })
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refreshStatus() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    deinit {
        timer?.invalidate()
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    func reload() {
        let s = SettingsStore.shared.value
        if s != settings { settings = s }
        refreshStatus()
    }

    func refreshStatus() {
        let on = LoginItem.isOn, approval = LoginItem.status == .requiresApproval
        if on != loginItemOn { loginItemOn = on }
        if approval != loginNeedsApproval { loginNeedsApproval = approval }
        let a = Permissions.accessibility, i = Permissions.inputMonitoring
        if a != accessibility { accessibility = a }
        if i != inputMonitoring { inputMonitoring = i }
    }

    func set(_ change: (inout EmojiPopCore.Settings) -> Void) {
        SettingsStore.shared.update(change)
        settings = SettingsStore.shared.value
    }

    func changedExclusions(_ change: (inout EmojiPopCore.Settings) -> Void) {
        set(change)
        Exclusions.shared.markDirty()
    }

    /// Adds what the user typed; false if it isn't an app or a website.
    @discardableResult
    func add(_ entry: String) -> Bool {
        guard let e = Rules.normalizedEntry(entry), !e.isEmpty else { return false }
        changedExclusions { s in
            if !s.excluded.contains(where: { $0.caseInsensitiveCompare(e) == .orderedSame }) { s.excluded.append(e) }
        }
        return true
    }
}

struct ExclusionRow: View {
    let entry: String
    let remove: () -> Void

    private var info: (title: String, subtitle: String?, icon: NSImage?) {
        switch Rules.parse(entry) {
        case .bundleID(let id):
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
                return (name, entry, NSWorkspace.shared.icon(forFile: url.path))
            }
            return (entry, "App", nil)
        case .appName:
            return (entry, "App", nil)
        case .site:
            return (entry, "Website", nil)
        case nil:
            return (entry, nil, nil)
        }
    }

    var body: some View {
        let i = info
        HStack(spacing: 8) {
            if let icon = i.icon {
                Image(nsImage: icon).resizable().frame(width: 20, height: 20)
            } else {
                Image(systemName: Rules.parse(entry).map { if case .site = $0 { return "globe" } else { return "app" } } ?? "questionmark")
                    .frame(width: 20, height: 20)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(i.title)
                if let s = i.subtitle { Text(s).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Button(action: remove) { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
                .buttonStyle(.borderless)
                .help("Remove \(i.title)")
                .accessibilityLabel("Remove \(i.title)")
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @State private var newEntry = ""
    @State private var invalidEntry = false
    @State private var confirmClear = false

    static let tones = ["Default (yellow)", "Light", "Medium-light", "Medium", "Medium-dark", "Dark"]

    private var runningApps: [NSRunningApplication] {
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() && $0.bundleIdentifier != nil }
            .filter { seen.insert($0.bundleIdentifier!).inserted }
            .sorted { ($0.localizedName ?? "").localizedCaseInsensitiveCompare($1.localizedName ?? "") == .orderedAscending }
    }

    var body: some View {
        TabView(selection: $model.tab) {
            Form {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("EmojiPop").font(.title2.weight(.semibold))
                        Text("Version \(appVersion). Type \(model.settings.trigger) and a few letters in any app.").foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }

            if !(model.accessibility && model.inputMonitoring) {
                Section {
                    Label("EmojiPop needs Accessibility and Input Monitoring access to work.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Button("Allow Access…") { Onboarding.show() }
                }
            }

            Section("General") {
                Toggle("Enabled", isOn: Binding(
                    get: { model.settings.enabled },
                    set: { AppController.setEnabled($0) }))
                Toggle("Start at login", isOn: Binding(
                    get: { model.loginItemOn },
                    set: { LoginItem.set($0); model.refreshStatus() }))
                if model.loginNeedsApproval {
                    HStack {
                        Text("Allow EmojiPop in Login Items to finish.").foregroundStyle(.secondary)
                        Spacer()
                        Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                LabeledContent("Skin tone") {
                    SkinTonePicker(selection: Binding(
                        get: { model.settings.clampedSkinTone },
                        set: { v in model.set { $0.skinTone = v } }))
                }
                Picker("Start suggestions with", selection: Binding(
                    get: { model.settings.trigger },
                    set: { v in model.set { $0.trigger = v } })) {
                    Text(": Colon").tag(":")
                    Text("; Semicolon").tag(";")
                    Text("\\ Backslash").tag("\\")
                    Text("` Backtick").tag("`")
                }
                LabeledContent {
                    HStack(spacing: 10) {
                        Button("Check now") { Updater.shared.checkNow() }
                        Toggle("Check for updates once a day", isOn: Binding(
                            get: { model.settings.updateCheck == true },
                            set: { on in
                                Updater.shared.setEnabled(on, checkNow: false)
                                model.reload()
                                if on { Updater.shared.checkIfDue() }
                            }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                } label: {
                    Text("Check for updates once a day")
                }
                Picker("Show suggestions after", selection: Binding(
                    get: { model.settings.clampedMinChars },
                    set: { v in model.set { $0.minChars = v } })) {
                    Text("1 letter").tag(1)
                    Text("2 letters").tag(2)
                    Text("3 letters").tag(3)
                }
            }

            Section {
                HStack {
                    Button("Clear Usage History…") { confirmClear = true }
                    Spacer()
                    Link("GitHub", destination: githubURL)
                    Text("·").foregroundStyle(.secondary)
                    Link("Website", destination: websiteURL)
                }
            }
            }
            .formStyle(.grouped)
            .tabItem { Text("General") }
            .tag(SettingsTab.general)

            Form {
            Section {
                ForEach(model.settings.excluded, id: \.self) { entry in
                    ExclusionRow(entry: entry) {
                        model.changedExclusions { $0.excluded.removeAll { $0 == entry } }
                    }
                }
                if model.settings.excluded.isEmpty {
                    Text("EmojiPop works everywhere.").foregroundStyle(.secondary)
                }
                HStack {
                    TextField("App or website", text: $newEntry, prompt: Text("Slack, com.example.app or example.com"))
                        .labelsHidden()
                        .onSubmit(addTyped)
                    Button("Add", action: addTyped).disabled(newEntry.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                HStack {
                    Menu("Add Open App") {
                        let apps = runningApps
                        if apps.isEmpty { Text("No other apps are open") }
                        ForEach(apps, id: \.processIdentifier) { app in
                            Button {
                                model.add(app.bundleIdentifier!)
                            } label: {
                                if let icon = app.icon {
                                    Image(nsImage: SettingsView.small(icon))
                                }
                                Text(app.localizedName ?? app.bundleIdentifier!)
                            }
                        }
                    }
                    .fixedSize()
                    Spacer()
                    Button("Restore Defaults") {
                        model.changedExclusions { $0.excluded = EmojiPopCore.Settings.defaultExcluded }
                    }
                }
            } header: {
                Text("Turned off in these apps and websites")
            } footer: {
                Text("For apps and sites that already have their own :emoji: picker.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            }
            .formStyle(.grouped)
            .tabItem { Text("Skipped apps and sites") }
            .tag(SettingsTab.skipped)

            ShortcutsTab(model: model)
                .tabItem { Text("Your shortcuts") }
                .tag(SettingsTab.shortcuts)
        }
        .padding(.top, 8)
        .frame(width: 540)
        .frame(minHeight: 560, idealHeight: 680)
        .alert("Enter an app like Slack or com.example.app, or a website like example.com.", isPresented: $invalidEntry) {
            Button("OK", role: .cancel) {}
        }
        .alert("Forget which emoji you use most?", isPresented: $confirmClear) {
            Button("Clear", role: .destructive) { model.set { $0.usage = [:] } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Suggestions go back to the default order.")
        }
    }

    private func addTyped() {
        let t = newEntry.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        if model.add(t) { newEntry = "" } else { invalidEntry = true }
    }

    static func toneSample(_ tone: Int) -> String {
        guard let i = EmojiData.exact(EmojiDB.all, "wave") else { return "" }
        return EmojiData.withSkinTone(EmojiDB.all[i], tone)
    }

    static func small(_ icon: NSImage) -> NSImage {
        let img = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in
            icon.draw(in: r)
            return true
        }
        return img
    }
}

enum SettingsWindow {
    private static var window: NSWindow?
    private static let model = SettingsModel()

    static func show() {
        model.reload()
        if window == nil {
            let host = NSHostingController(rootView: SettingsView(model: model))
            let w = NSWindow(contentViewController: host)
            w.title = "EmojiPop Settings"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 540, height: 680))
            w.contentMinSize = NSSize(width: 540, height: 480)
            w.center()
            w.setFrameAutosaveName("EmojiPopSettings")
            // While Settings is open, EmojiPop gets a Dock icon; closing Settings removes it.
            NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
                NSApp.setActivationPolicy(.accessory)
            }
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    static var isVisible: Bool { window?.isVisible ?? false }

    static func show(tab: SettingsTab) {
        show()
        model.tab = tab
    }

    static var settingsModel: SettingsModel { model }

    /// Settings › Your shortcuts › Add, with an emoji filled in (from the emoji browser).
    static func showAddShortcut(prefillEmoji: String) {
        show(tab: .shortcuts)
        model.editing = ShortcutEditorTarget(original: nil, prefillEmoji: prefillEmoji)
    }

    static func close() { window?.close() }

    /// Renders the window's content to PNG data (no screen capture permission needed).
    static func pngData() -> Data? {
        window?.contentView.flatMap { renderPNG($0) }
    }
}
