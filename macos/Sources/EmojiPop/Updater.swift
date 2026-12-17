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
        Task {
            let found = await fetch(url)
            await MainActor.run {
                self.checking = false
                if let found { self.handle(found) }
            }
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
            notify(v)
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
            DispatchQueue.main.async { Updater.openDownload(v) }
        }
        completionHandler()
    }

    /// Opens the DMG for `v` in the default browser. The URL is built from the version only.
    static func openDownload(_ v: AppVersion) {
        NSWorkspace.shared.open(UpdateCheck.dmgURL(v))
    }

    func openAvailable() {
        if let v = available { Updater.openDownload(v) }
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
