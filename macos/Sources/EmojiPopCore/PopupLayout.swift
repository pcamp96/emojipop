// Where the popup goes: below the caret, or above it when there's no room,
// and always inside the screen's visible area. AppKit coordinates (y up).

import CoreGraphics

public enum PopupLayout {
    public static let width: CGFloat = 300
    public static let row: CGFloat = 34
    public static let pad: CGFloat = 5
    static let gap: CGFloat = 6

    public static func frame(caret a: CGRect, rows: Int, visible work: CGRect) -> CGRect {
        let w = width
        let h = CGFloat(rows) * row + pad * 2
        var x = a.minX - 8
        var y = a.minY - gap - h // below the caret
        if y < work.minY { y = a.maxY + gap } // no room: above it
        x = min(max(x, work.minX), max(work.maxX - w, work.minX))
        y = min(max(y, work.minY), max(work.maxY - h, work.minY))
        return CGRect(x: x, y: y, width: w, height: h)
    }
}
