// epctl: sends one JSON command to a test build of EmojiPop and prints the reply.
//   epctl '{"cmd":"state"}'
//   epctl '{"cmd":"type","text":":fir{enter}"}'
// Only test builds (EMOJIPOP_TESTDRIVER) listen; release builds ignore it.

import Foundation

let args = CommandLine.arguments.dropFirst()
guard let json = args.first, var cmd = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
    FileHandle.standardError.write(Data("usage: epctl '<json command>' [timeout seconds]\n".utf8))
    exit(2)
}
let timeout = args.dropFirst().first.flatMap(Double.init) ?? 15
let id = UUID().uuidString
cmd["id"] = id
let payload = String(data: try! JSONSerialization.data(withJSONObject: cmd), encoding: .utf8)!

let center = DistributedNotificationCenter.default()
var done = false
let token = center.addObserver(forName: Notification.Name("me.campanale.EmojiPop.test.reply"), object: nil, queue: nil) { note in
    guard let s = note.object as? String, s.contains(id) else { return }
    print(s)
    done = true
}
center.postNotificationName(Notification.Name("me.campanale.EmojiPop.test.command"), object: payload, userInfo: nil, deliverImmediately: true)
let deadline = Date().addingTimeInterval(timeout)
while !done && Date() < deadline {
    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
}
center.removeObserver(token)
if !done {
    FileHandle.standardError.write(Data("epctl: no reply (is a test build of EmojiPop running?)\n".utf8))
    exit(1)
}
