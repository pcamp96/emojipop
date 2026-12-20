// The opt-in update check (design/update-check.md): asks once, then fetches one
// small static file at most once a day. Nothing about the user is sent.

import AppKit
import EmojiPopCore
import SwiftUI
import UserNotifications

extension Notification.Name {
    /// Posted on the main thread when a newer version was found.
    static let updateAvailable = Notification.Name("EmojiPopUpdateAvailable")
}

final class Updater: NSObject, UNUserNotificationCenterDelegate, URLSessionTaskDelegate {
    static let shared = Updater()

    /// The newer version found this run, shown in the menu for as long as the app runs.
    private(set) var available: AppVersion?
    private var timer: Timer?
    private var checking = false
    /// The automatic check in flight, so a manual check can wait for it.
    private var autoTask: Task<AppVersion?, Never>?
    /// A manual check is running: another click does nothing.
    private(set) var manualRunning = false
    /// When a notification was last clicked; the click also sends a "reopen", which shouldn't open Settings.
    private(set) var lastNotificationClick = Date.distantPast

    #if EMOJIPOP_TESTDRIVER
    /// Test builds can point the check at a local server.
    var feedURL = UpdateCheck.feedURL
    #else
    let feedURL = UpdateCheck.feedURL
    #endif

    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCredentialStorage = nil
        c.timeoutIntervalForRequest = 15
        c.timeoutIntervalForResource = 15
        c.httpAdditionalHeaders = ["User-Agent": UpdateCheck.userAgent]
        return URLSession(configuration: c)
    }()

    static var runningVersion: AppVersion? { AppVersion(appVersion) }

    /// Call once at launch.
    func start() {
        UNUserNotificationCenter.current().delegate = self
        // A newer version found on an earlier day keeps its menu item after a relaunch (no request needed).
        let s = SettingsStore.shared.value
        if s.updateCheck == true, let seen = AppVersion(s.notifiedVersion), let running = Updater.runningVersion, seen > running {
            available = seen
        }
        // First look about a minute after launch, then every few hours; each look checks the 24 h rule.
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.checkIfDue() }
        let t = Timer(timeInterval: 3 * 60 * 60, repeats: true) { [weak self] _ in self?.checkIfDue() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Checks if the user said yes and the last attempt was at least 24 hours ago.
    func checkIfDue() {
        let s = SettingsStore.shared.value
        guard s.updateCheck == true,
              UpdateCheck.isDue(lastCheck: s.lastUpdateCheck, now: Int64(Date().timeIntervalSince1970)) else { return }
        check()
    }

    /// The user's answer to "Get told about updates?". Yes runs a first check right away.
    func setEnabled(_ on: Bool, checkNow: Bool) {
        SettingsStore.shared.update { $0.updateCheck = on }
        if on && checkNow { check() }
    }

    private func check() {
        guard !checking else { return }
        checking = true
        // Recorded first, so a failing network is never retried more than once a day.
        SettingsStore.shared.update { $0.lastUpdateCheck = Int64(Date().timeIntervalSince1970) }
        let url = feedURL
        let task = Task { await self.fetch(url) }
        autoTask = task
        Task {
            let found = await task.value
            await MainActor.run {
                self.checking = false
                self.autoTask = nil
                if let found { self.handle(found) }
            }
        }
    }

    // MARK: Checking by hand

    /// "Check for updates…": one request, whatever `update_check` says (it's never changed).
    /// Always answers in an alert. Main thread.
    func checkNow() {
        // Running, or its answer still on screen: a second click does nothing (the open alert comes forward).
        guard !manualRunning else { UpdateAlert.bringToFront(); return }
        manualRunning = true
        let s = SettingsStore.shared.value
        // With daily checks on, this counts as the day's check.
        if s.updateCheck == true { SettingsStore.shared.update { $0.lastUpdateCheck = Int64(Date().timeIntervalSince1970) } }
        let running = autoTask
        let url = feedURL
        Task {
            let found: AppVersion?
            if let running {
                // An automatic check is already on its way: wait for it (up to 20 s) instead of failing.
                found = await Updater.waitFor(running, seconds: 20)
            } else {
                found = await self.fetch(url)
            }
            await MainActor.run {
                self.answer(ManualCheckResult.from(feed: found, running: Updater.runningVersion))
            }
        }
    }

    private static func waitFor(_ task: Task<AppVersion?, Never>, seconds: Double) async -> AppVersion? {
        await withTaskGroup(of: AppVersion??.self) { group in
            group.addTask { .some(await task.value) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return .none
            }
            let first = await group.next() ?? .none
            group.cancelAll()
            return first ?? nil
        }
    }

    /// The answer to a manual check, in an alert brought to the front. It isn't app-modal, so
    /// the popup keeps working while it's open.
    private func answer(_ result: ManualCheckResult) {
        let running = Updater.runningVersion?.description ?? appVersion
        switch result {
        case .found(let v):
            // The menu gets "Update to …", and no notification follows for this version.
            if let r = Updater.runningVersion, v > r {
                available = v
                NotificationCenter.default.post(name: .updateAvailable, object: nil)
            }
            SettingsStore.shared.update { $0.notifiedVersion = v.description }
            UpdateAlert.show(title: "EmojiPop \(v) is available", text: "You have \(running).",
                             buttons: ["Update now", "Later"]) { button in
                self.manualRunning = false
                if button == 0 { SelfUpdate.start(v) }
            }
        case .latest:
            UpdateAlert.show(title: "You're up to date", text: "EmojiPop \(running) is the latest version.",
                             buttons: ["OK"]) { _ in self.manualRunning = false }
        case .failed:
            UpdateAlert.show(title: "Couldn't check for updates", text: "Check your internet connection and try again.",
                             buttons: ["OK"]) { _ in self.manualRunning = false }
        }
    }

    /// GET the feed; nil on any error. Reads at most 4 KB.
    private func fetch(_ url: URL) async -> AppVersion? {
        #if EMOJIPOP_TESTDRIVER
        let allowed = url.scheme == "https" || url.host == "127.0.0.1"
        #else
        let allowed = url.scheme == "https"
        #endif
        guard allowed else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 15
        req.httpShouldHandleCookies = false
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        req.setValue(UpdateCheck.userAgent, forHTTPHeaderField: "User-Agent")
        // URLSession would add the system language; send a fixed value instead.
        req.setValue("*", forHTTPHeaderField: "Accept-Language")
        do {
            let (bytes, response) = try await session.bytes(for: req, delegate: self)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            var data = Data()
            for try await b in bytes {
                data.append(b)
                if data.count > UpdateCheck.maxBytes { bytes.task.cancel(); return nil }
            }
            return UpdateCheck.parseFeed(data)
        } catch {
            return nil
        }
    }

    /// Redirects only to HTTPS.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url?.scheme == "https" ? request : nil)
    }

    private func handle(_ v: AppVersion) {
        guard let running = Updater.runningVersion, v > running else { return }
        available = v
        NotificationCenter.default.post(name: .updateAvailable, object: nil)
        Log.info("update available: \(v)")
        if SettingsStore.shared.value.notifiedVersion != v.description {
            SettingsStore.shared.update { $0.notifiedVersion = v.description }
            // A manual check waiting on this one answers in its alert instead.
            if !manualRunning { notify(v) }
        }
    }

    // MARK: Notification

    private func notify(_ v: AppVersion) {
        let center = UNUserNotificationCenter.current()
        // Permission is asked only now; if it's denied, the menu item is enough.
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "EmojiPop \(v) is available."
            content.body = "Click to update."
            content.userInfo = ["version": v.description]
            center.add(UNNotificationRequest(identifier: "update-\(v)", content: content, trigger: nil))
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        DispatchQueue.main.async { self.lastNotificationClick = Date() }
        if let s = response.notification.request.content.userInfo["version"] as? String, let v = AppVersion(s) {
            DispatchQueue.main.async { SelfUpdate.start(v) }
        }
        completionHandler()
    }

    /// Opens the DMG for `v` in the default browser: the fallback when EmojiPop can't update itself
    /// (SelfUpdate). The URL is built from the version only.
    static func openDownload(_ v: AppVersion) {
        NSWorkspace.shared.open(UpdateCheck.dmgURL(v))
    }

    func openAvailable() {
        if let v = available { SelfUpdate.start(v) }
    }
}

// MARK: Asking once

enum UpdatePromptText {
    static let title = "Get told about updates?"
    static let body = "EmojiPop can check emojipop.campanale.me once a day for a new version. Only that one small file is fetched. Nothing about you or what you type is sent. You can change this any time in Settings."
    static let yes = "Check once a day"
    static let no = "No thanks"
}

/// The question's buttons, shared by the welcome window and the upgrade dialog.
struct UpdateQuestion: View {
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(UpdatePromptText.title).font(.headline)
            Text(UpdatePromptText.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(UpdatePromptText.no) { answer(false) }.keyboardShortcut(.cancelAction)
                Button(UpdatePromptText.yes) { answer(true) }.keyboardShortcut(.defaultAction)
            }
        }
    }
}

/// The small dialog upgraders see once, a few seconds after launch. Closing it counts as No.
enum UpdatePrompt {
    private static var window: NSWindow?
    private static var answered = false

    static func showIfNeeded(after delay: TimeInterval = 3) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard SettingsStore.shared.value.updateCheck == nil, window == nil, !Onboarding.isVisible else { return }
            show()
        }
    }

    static func show() {
        answered = false
        let view = HStack(alignment: .top, spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
            UpdateQuestion { yes in finish(yes) }
        }
        .padding(20)
        .frame(width: 440)
        let w = NSWindow(contentViewController: NSHostingController(rootView: view))
        w.title = "EmojiPop"
        w.styleMask = [.titled, .closable]
        w.isReleasedWhenClosed = false
        w.level = .floating
        w.center()
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            if !answered { record(false) }
            window = nil
        }
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    private static func finish(_ yes: Bool) {
        record(yes)
        window?.close()
    }

    private static func record(_ yes: Bool) {
        guard !answered else { return }
        answered = true
        Updater.shared.setEnabled(yes, checkNow: true)
    }

    static var isVisible: Bool { window?.isVisible ?? false }
}


/// A small alert-style window: icon, title, text, buttons (the first is the default; Esc or
/// closing picks the last).
enum UpdateAlert {
    private(set) static var window: NSWindow?
    private(set) static var current: (title: String, text: String, buttons: [String])?
    private static var handler: ((Int) -> Void)?

    static func show(title: String, text: String, buttons: [String], then: ((Int) -> Void)? = nil) {
        if let open = current { close(picking: open.buttons.count - 1) }
        current = (title, text, buttons)
        handler = then
        let view = VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.headline)
                    Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                ForEach(Array(buttons.enumerated()).reversed(), id: \.offset) { i, b in
                    if i == 0 {
                        Button(b) { close(picking: 0) }.keyboardShortcut(.defaultAction)
                    } else {
                        Button(b) { close(picking: i) }.keyboardShortcut(.cancelAction)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 380)
        let w = NSWindow(contentViewController: NSHostingController(rootView: view))
        w.title = ""
        w.styleMask = [.titled, .closable]
        w.isReleasedWhenClosed = false
        w.level = .floating
        w.center()
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            // Closing the window counts as the last button (Later / OK).
            if window === w { finish(picking: buttons.count - 1) }
        }
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        NSAccessibility.post(element: w, notification: .announcementRequested,
                             userInfo: [.announcement: "\(title). \(text)", .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private static func finish(picking i: Int?) {
        let h = handler
        handler = nil
        current = nil
        window = nil
        if let i { h?(i) }
    }

    /// Closes the alert as if `i` was clicked (nil: no action).
    static func close(picking i: Int?) {
        guard let w = window else { return }
        finish(picking: i)
        w.close()
    }

    static var isOpen: Bool { window?.isVisible ?? false }

    static func bringToFront() {
        guard let w = window else { return }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}