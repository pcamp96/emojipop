import Foundation
@testable import EmojiPopCore

/// The repo's data/emoji.json, shared with the Windows app.
let sharedDB: [Emoji] = {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("data/emoji.json")
    return try! EmojiData.load(Data(contentsOf: url))
}()
