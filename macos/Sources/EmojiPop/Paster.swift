// Pastes a snippet or an image: saves the clipboard, puts the content on it,
// sends Cmd+V (tagged like our other injected keys), then puts the clipboard back.

import AppKit
import Carbon
import UniformTypeIdentifiers

enum Paster {
    /// How long the app gets to read the clipboard before it's restored.
    static let restoreDelay: TimeInterval = 0.5

    static func paste(text: String) {
        perform { pb in pb.setString(text, forType: .string) }
    }

    /// Safari's editor inserts nothing when a file URL is on the pasteboard, but takes the raw
    /// image data (GIFs stay animated), so the file URL is left out there.
    static let noFileURLApps: Set<String> = ["com.apple.safari", "com.apple.safaritechnologypreview", "com.kagi.kagimacos"]

    /// The file URL, the raw file under its own type (keeps GIFs animated where the app
    /// takes it), and a TIFF of the first frame for apps that only take a bitmap.
    static func paste(image url: URL) {
        guard let data = try? Data(contentsOf: url) else {
            Log.info("image missing: \(url.lastPathComponent)")
            return
        }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier?.lowercased() ?? ""
        let withURL = !noFileURLApps.contains(front)
        perform { pb in pb.writeObjects([imageItem(url: url, data: data, fileURL: withURL)]) }
    }

    static func imageItem(url: URL, data: Data, fileURL: Bool = true) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        if fileURL { item.setString(url.absoluteString, forType: .fileURL) }
        let ext = url.pathExtension.lowercased()
        let type: UTType = ext == "gif" ? .gif : ext == "png" ? .png : .jpeg
        item.setData(data, forType: NSPasteboard.PasteboardType(type.identifier))
        if let rep = NSBitmapImageRep(data: data), let tiff = rep.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        return item
    }

    /// The key that types `char` in the current keyboard layout (V isn't in the same place on Dvorak).
    static func keyCode(for char: String) -> CGKeyCode? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw -> CGKeyCode? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            for code in 0..<128 {
                var dead: UInt32 = 0
                var chars = [UniChar](repeating: 0, count: 4)
                var len = 0
                let err = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                                         OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &len, &chars)
                if err == noErr, len == 1, String(utf16CodeUnits: chars, count: 1) == char { return CGKeyCode(code) }
            }
            return nil
        }
    }

    #if EMOJIPOP_TESTDRIVER
    /// Test hook: paste a hand-built item to compare what apps accept.
    static func pasteForTest(_ item: NSPasteboardItem) { perform { $0.writeObjects([item]) } }
    #endif

    /// Main thread only.
    private static func perform(_ write: (NSPasteboard) -> Void) {
        // Never paste into a password field.
        guard !IsSecureEventInputEnabled() else { return }
        let pb = NSPasteboard.general
        let saved: [[(NSPasteboard.PasteboardType, Data)]] = (pb.pasteboardItems ?? []).map { item in
            item.types.compactMap { t in item.data(forType: t).map { (t, $0) } }
        }
        pb.clearContents()
        write(pb)
        let ours = pb.changeCount

        let src = CGEventSource(stateID: .privateState)
        src?.userData = KeyTap.magic
        let vKey = keyCode(for: "v") ?? CGKeyCode(kVK_ANSI_V)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: vKey, keyDown: down)
            KeyTap.post(e, flags: .maskCommand)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + restoreDelay) {
            // Something else was copied meanwhile: leave it.
            guard pb.changeCount == ours else { return }
            pb.clearContents()
            let items: [NSPasteboardItem] = saved.compactMap { pairs in
                guard !pairs.isEmpty else { return nil }
                let item = NSPasteboardItem()
                for (t, d) in pairs { item.setData(d, forType: t) }
                return item
            }
            if !items.isEmpty { pb.writeObjects(items) }
        }
    }
}
