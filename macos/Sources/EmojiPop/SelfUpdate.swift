// In-app update on the Mac (design/update-check.md › In-app update): downloads the release DMG, checks the
// app inside is EmojiPop signed with Patrick's Developer ID and notarized by Apple, puts it in place of this
// copy and relaunches. When this copy can't be replaced, or anything fails, the DMG opens in the browser
// instead (what earlier versions always did).

import AppKit
import EmojiPopCore
import Security
import SwiftUI

final class SelfUpdateModel: ObservableObject {
    @Published var version = ""
    @Published var status = ""
    /// nil: no measurable progress (installing).
    @Published var fraction: Double? = 0
    @Published var canCancel = true
}

struct SelfUpdateError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

enum SelfUpdate {
    private(set) static var window: NSWindow?
    static let model = SelfUpdateModel()
    private static var task: Task<Void, Never>?

    #if EMOJIPOP_TESTDRIVER
    /// Test builds can download from a local server.
    static var dmgURLOverride: URL?
    static var lastError = ""
    #endif

    static var isRunning: Bool { task != nil }

    private static func dmgURL(_ v: AppVersion) -> URL {
        #if EMOJIPOP_TESTDRIVER
        if let u = dmgURLOverride { return u }
        #endif
        return UpdateCheck.dmgURL(v)
    }

    /// This copy can replace itself: a normal app folder it can write to, not the disk image or a
    /// translocated copy.
    static var canUpdateInPlace: Bool {
        let app = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let fm = FileManager.default
        return SelfUpdatePlan.pathAllowsUpdate(app.path)
            && fm.isWritableFile(atPath: app.deletingLastPathComponent().path)
            && fm.isWritableFile(atPath: app.path)
    }

    /// "Update now", the Update menu item and the notification all land here. Main thread.
    static func start(_ v: AppVersion) {
        if task != nil { bringToFront(); return }
        guard canUpdateInPlace else {
            Log.info("update: can't replace \(Bundle.main.bundlePath), opening the download")
            Updater.openDownload(v)
            return
        }
        let target = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let url = dmgURL(v)
        model.version = v.description
        model.status = "Downloading…"
        model.fraction = 0
        model.canCancel = true
        showWindow()
        Log.info("update: installing \(v) over \(target.path)")
        task = Task.detached(priority: .userInitiated) {
            do {
                try await install(v, from: url, over: target)
                await MainActor.run { relaunch(target) }
            } catch is CancellationError {
                await MainActor.run { finish() }
            } catch {
                let message = (error as? SelfUpdateError)?.message ?? error.localizedDescription
                await MainActor.run { failed(v, message) }
            }
        }
    }

    // MARK: Steps (off the main thread)

    private static func install(_ v: AppVersion, from url: URL, over target: URL) async throws {
        let fm = FileManager.default
        // A scratch folder on the same volume as the app, so the final swap is a rename.
        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        defer { try? fm.removeItem(at: work) }

        let dmg = work.appendingPathComponent("EmojiPop.dmg")
        try await download(url, to: dmg)
        try Task.checkCancellation()
        await MainActor.run {
            model.status = "Installing…"
            model.fraction = nil
            model.canCancel = false
        }

        let mounts = work.appendingPathComponent("mnt")
        try fm.createDirectory(at: mounts, withIntermediateDirectories: true)
        let plist = try tool("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen",
                                                   "-mountrandom", mounts.path, "-plist"])
        guard let point = SelfUpdatePlan.mountPoint(fromAttachPlist: plist) else {
            throw SelfUpdateError("The download couldn't be opened.")
        }
        let staged = work.appendingPathComponent("EmojiPop.app")
        do {
            _ = try tool("/usr/bin/ditto", [(point as NSString).appendingPathComponent("EmojiPop.app"), staged.path])
        } catch {
            detach(point)
            throw SelfUpdateError("The download doesn't contain EmojiPop.")
        }
        detach(point)

        try verify(staged, expected: v)
        _ = try fm.replaceItemAt(target, withItemAt: staged, backupItemName: nil, options: [])
        Log.info("update: \(v) is in place")
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCredentialStorage = nil
        c.timeoutIntervalForRequest = 30
        c.timeoutIntervalForResource = 10 * 60
        return URLSession(configuration: c, delegate: HTTPSOnlyRedirects(), delegateQueue: nil)
    }()

    private static func download(_ url: URL, to file: URL) async throws {
        #if EMOJIPOP_TESTDRIVER
        let allowed = url.scheme == "https" || url.host == "127.0.0.1"
        #else
        let allowed = url.scheme == "https"
        #endif
        guard allowed else { throw SelfUpdateError("The download address isn't secure.") }
        var req = URLRequest(url: url)
        req.httpShouldHandleCookies = false
        req.setValue(UpdateCheck.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("*", forHTTPHeaderField: "Accept-Language")
        let (bytes, response) = try await session.bytes(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw SelfUpdateError("The download isn't available yet. Try again in a few minutes.")
        }
        let total = response.expectedContentLength
        if total > SelfUpdatePlan.maxDownloadBytes { throw SelfUpdateError("The download is too big.") }
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let out = try FileHandle(forWritingTo: file)
        defer { try? out.close() }
        var buffer = Data()
        buffer.reserveCapacity(1 << 16)
        var written: Int64 = 0
        func flush() throws {
            try out.write(contentsOf: buffer)
            written += Int64(buffer.count)
            buffer.removeAll(keepingCapacity: true)
            if written > SelfUpdatePlan.maxDownloadBytes { throw SelfUpdateError("The download is too big.") }
        }
        for try await b in bytes {
            buffer.append(b)
            if buffer.count >= 1 << 16 {
                try Task.checkCancellation()
                try flush()
                if total > 0 {
                    let f = Double(written) / Double(total)
                    await MainActor.run { model.fraction = min(f, 1) }
                }
            }
        }
        try flush()
        await MainActor.run { model.fraction = 1 }
    }

    /// The staged app must be EmojiPop, signed with Patrick's Developer ID, notarized, and the version
    /// that was announced.
    private static func verify(_ app: URL, expected v: AppVersion) throws {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(SelfUpdatePlan.codeRequirement(bundleID: appBundleID) as CFString, [],
                                             &requirement) == errSecSuccess, let requirement else {
            throw SelfUpdateError("The download couldn't be checked.")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        let status = SecStaticCodeCheckValidity(code, flags, requirement)
        guard status == errSecSuccess else {
            Log.info("update: signature check failed (\(status))")
            throw SelfUpdateError("The download isn't signed by EmojiPop's developer.")
        }
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard let s = info?["CFBundleShortVersionString"] as? String, AppVersion(s) == v else {
            throw SelfUpdateError("The download isn't EmojiPop \(v).")
        }
    }

    /// Runs a system tool and returns what it printed; throws if it fails.
    private static func tool(_ path: String, _ args: [String]) throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw SelfUpdateError("\((path as NSString).lastPathComponent) failed (\(p.terminationStatus)).")
        }
        return data
    }

    private static func detach(_ point: String) {
        if (try? tool("/usr/bin/hdiutil", ["detach", point, "-quiet"])) == nil {
            _ = try? tool("/usr/bin/hdiutil", ["detach", point, "-quiet", "-force"])
        }
    }

    // MARK: Finishing (main thread)

    /// Starts the new copy once this one has quit (the new one would otherwise hand over to this one).
    private static func relaunch(_ app: URL) {
        model.status = "Restarting…"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; exec /usr/bin/open \"$2\"",
                       "emojipop-relaunch", String(getpid()), app.path]
        do {
            try p.run()
        } catch {
            // The new version is in place either way; it starts next time.
            Log.info("update: couldn't schedule the relaunch: \(error)")
        }
        NSApp.terminate(nil)
    }

    private static func failed(_ v: AppVersion, _ message: String) {
        Log.info("update: failed: \(message)")
        #if EMOJIPOP_TESTDRIVER
        lastError = message
        #endif
        finish()
        UpdateAlert.show(title: "Couldn't update EmojiPop", text: "\(message) You can download EmojiPop \(v) instead.",
                         buttons: ["Download", "Cancel"]) { button in
            if button == 0 { Updater.openDownload(v) }
        }
    }

    private static func finish() {
        task = nil
        window?.close()
        window = nil
    }

    static func cancel() {
        guard model.canCancel else { return }
        task?.cancel()
    }

    private static func showWindow() {
        let w = NSWindow(contentViewController: NSHostingController(rootView: SelfUpdateView(model: model) { cancel() }))
        w.title = ""
        // Not closable: Cancel works while downloading, and installing takes a moment.
        w.styleMask = [.titled]
        w.isReleasedWhenClosed = false
        w.level = .floating
        w.center()
        window = w
        bringToFront()
    }

    private static func bringToFront() {
        guard let w = window else { return }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}

/// Follows redirects (GitHub sends downloads to its file host) only to HTTPS.
private final class HTTPSOnlyRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url?.scheme == "https" ? request : nil)
    }
}

struct SelfUpdateView: View {
    @ObservedObject var model: SelfUpdateModel
    let cancel: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text("Updating EmojiPop to \(model.version)").font(.headline)
                if let f = model.fraction {
                    ProgressView(value: f)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
                Text(model.status).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Cancel", action: cancel).keyboardShortcut(.cancelAction).disabled(!model.canCancel)
                }
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}
