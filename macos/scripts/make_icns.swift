// Draws the EmojiPop icon (the same sideways colon-smile on a warm tile as
// scripts/make_icon.py) at every macOS icon size and writes an .icns file.
//   swift macos/scripts/make_icns.swift out/AppIcon.icns
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.icns")
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("EmojiPop-\(UUID().uuidString).iconset")
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

/// Draws on a 1024 canvas using make_icon.py's coordinates (y down), with the tile
/// scaled to Apple's 824pt icon grid.
func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    ctx.translateBy(x: 0, y: 1024)
    ctx.scaleBy(x: 1, y: -1) // y down, like PIL
    // Python tile spans 40...984 (944); macOS tiles span 100...924 (824).
    let s: CGFloat = 824 / 944
    ctx.translateBy(x: 100, y: 100)
    ctx.scaleBy(x: s, y: s)
    ctx.translateBy(x: -40, y: -40)

    let tile = CGPath(roundedRect: CGRect(x: 40, y: 40, width: 944, height: 944), cornerWidth: 230, cornerHeight: 230, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 10), blur: 24, color: NSColor.black.withAlphaComponent(0.25).cgColor)
    ctx.addPath(tile)
    ctx.setFillColor(CGColor(red: 1, green: 196 / 255, blue: 46 / 255, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    let ink = CGColor(red: 58 / 255, green: 38 / 255, blue: 0, alpha: 1)
    ctx.setFillColor(ink)
    let r: CGFloat = 74
    for cy: CGFloat in [380, 644] {
        ctx.fillEllipse(in: CGRect(x: 330 - r, y: cy - r, width: r * 2, height: r * 2))
    }
    let (cx, cy, rad, w): (CGFloat, CGFloat, CGFloat, CGFloat) = (420, 512, 300, 92)
    let a0 = -58 * CGFloat.pi / 180, a1 = 58 * CGFloat.pi / 180
    ctx.setStrokeColor(ink)
    ctx.setLineWidth(w)
    ctx.setLineCap(.round)
    ctx.addArc(center: CGPoint(x: cx, y: cy), radius: rad, startAngle: a0, endAngle: a1, clockwise: false)
    ctx.strokePath()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try! draw(size).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try! draw(size * 2).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try! p.run()
p.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
exit(p.terminationStatus)
