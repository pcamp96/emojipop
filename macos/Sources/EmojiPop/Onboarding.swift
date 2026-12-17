// First-run window: explains what EmojiPop does and walks through the two
// permissions it needs. It notices when access is granted; no relaunch needed.

import AppKit
import SwiftUI

final class OnboardingModel: ObservableObject {
    @Published var accessibility = Permissions.accessibility
    @Published var inputMonitoring = Permissions.inputMonitoring
    @Published var tapRunning = KeyTap.shared.running
    /// The answer to "Get told about updates?" (nil until answered).
    @Published var updateCheck = SettingsStore.shared.value.updateCheck
    private var timer: Timer?

    func answerUpdates(_ yes: Bool) {
        guard SettingsStore.shared.value.updateCheck == nil else { return }
        Updater.shared.setEnabled(yes, checkNow: true)
        updateCheck = yes
    }

    var ready: Bool { accessibility && inputMonitoring && tapRunning }

    func startPolling() {
        timer?.invalidate()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        refresh()
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        AppController.ensureTap()
        let a = Permissions.accessibility, i = Permissions.inputMonitoring, t = KeyTap.shared.running
        if a != accessibility { accessibility = a }
        if i != inputMonitoring { inputMonitoring = i }
        if t != tapRunning { tapRunning = t }
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 20))
                .foregroundStyle(granted ? Color.green : Color.secondary)
                .accessibilityLabel(granted ? "\(title) allowed" : "\(title) not allowed")
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if granted {
                Text("Allowed").foregroundStyle(.secondary)
            } else {
                Button("Open Settings", action: action)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome to EmojiPop").font(.title2.weight(.semibold))
                    Text("Type a colon and a few letters in any app, like :fire, then press Return or Tab.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("To see what you type and insert emoji, macOS asks you to allow two things. EmojiPop never sends what you type anywhere, and it can't see what you type in password fields.")
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 14) {
                PermissionRow(
                    title: "Accessibility",
                    detail: "Finds the text cursor so the list appears next to it, and types the emoji you pick.",
                    granted: model.accessibility
                ) {
                    Permissions.requestAccessibility()
                    Permissions.openAccessibilityPane()
                }
                Divider()
                PermissionRow(
                    title: "Input Monitoring",
                    detail: "Lets EmojiPop notice the letters you type after a colon.",
                    granted: model.inputMonitoring
                ) {
                    Permissions.requestInputMonitoring()
                    Permissions.openInputMonitoringPane()
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor)))

            // Last step: the update question, asked once.
            Group {
                if let on = model.updateCheck {
                    Label(on ? "EmojiPop will check for updates once a day." : "EmojiPop won't check for updates. You can turn it on in Settings.",
                          systemImage: on ? "arrow.down.circle" : "minus.circle")
                        .foregroundStyle(.secondary)
                } else {
                    UpdateQuestion { model.answerUpdates($0) }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor)))
                }
            }

            HStack {
                if model.ready {
                    Label("You're all set. EmojiPop lives in the menu bar.", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                } else {
                    Text("Turn EmojiPop on in each list. This window updates by itself.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if model.updateCheck != nil {
                    Button(model.ready ? "Done" : "Later", action: done)
                        .keyboardShortcut(model.ready ? .defaultAction : .cancelAction)
                } else {
                    Button(model.ready ? "Done" : "Later", action: done)
                }
            }
        }
        .padding(24)
        .frame(width: 520)
    }
}

enum Onboarding {
    private static var window: NSWindow?
    private static let model = OnboardingModel()

    static func show() {
        model.updateCheck = SettingsStore.shared.value.updateCheck
        model.startPolling()
        if window == nil {
            let host = NSHostingController(rootView: OnboardingView(model: model) { Onboarding.close() })
            let w = NSWindow(contentViewController: host)
            w.title = "EmojiPop"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
                model.stopPolling()
                // Closing without answering counts as No thanks.
                model.answerUpdates(false)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    static func close() {
        window?.close()
    }

    static var isVisible: Bool { window?.isVisible ?? false }

    static func pngData() -> Data? {
        window?.contentView.flatMap { renderPNG($0) }
    }
}
