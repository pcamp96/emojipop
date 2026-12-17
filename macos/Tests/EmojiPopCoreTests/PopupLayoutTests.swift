import XCTest
@testable import EmojiPopCore

final class PopupLayoutTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)

    func testBelowCaret() {
        let caret = CGRect(x: 400, y: 600, width: 1, height: 16)
        let f = PopupLayout.frame(caret: caret, rows: 7, visible: screen)
        XCTAssertEqual(f.minX, 392)
        XCTAssertEqual(f.maxY, 594) // 6pt under the caret's bottom
        XCTAssertEqual(f.height, 7 * 34 + 10)
    }

    func testFlipsAboveNearBottom() {
        let caret = CGRect(x: 400, y: 40, width: 1, height: 16)
        let f = PopupLayout.frame(caret: caret, rows: 7, visible: screen)
        XCTAssertEqual(f.minY, 62) // above the caret's top
    }

    func testStaysOnScreenAtRightEdge() {
        let caret = CGRect(x: 1430, y: 600, width: 1, height: 16)
        let f = PopupLayout.frame(caret: caret, rows: 3, visible: screen)
        XCTAssertEqual(f.maxX, 1440)
    }

    func testSecondScreenToTheLeft() {
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let f = PopupLayout.frame(caret: CGRect(x: -1915, y: 500, width: 1, height: 16), rows: 2, visible: left)
        XCTAssertEqual(f.minX, -1920)
    }
}
