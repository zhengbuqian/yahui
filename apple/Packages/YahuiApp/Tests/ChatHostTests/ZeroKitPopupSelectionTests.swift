import CoreGraphics
import Testing
@testable import ChatHost

/// The `/` and `@` popups list every row and keep one highlighted row for the keys and the pointer: Up and Down
/// move it with wrap-around, past the first screenful too; the pointer moving onto a row highlights it; the list
/// scrolling under a resting pointer does not.
@Suite("ZeroKit popup selection")
struct ZeroKitPopupSelectionTests {
    @Test func downAndUpMoveOneRowAndWrap() {
        #expect(ZeroKitPopupSelection.moved(0, by: 1, count: 12) == 1)
        #expect(ZeroKitPopupSelection.moved(7, by: 1, count: 12) == 8, "past the eighth row")
        #expect(ZeroKitPopupSelection.moved(11, by: 1, count: 12) == 0)
        #expect(ZeroKitPopupSelection.moved(0, by: -1, count: 12) == 11)
        #expect(ZeroKitPopupSelection.moved(5, by: 1, count: 0) == 0)
    }

    @Test func theHighlightedRowIsKeptInsideTheList() {
        #expect(ZeroKitPopupSelection.row(9, count: 4) == 3, "the list narrowed by typing")
        #expect(ZeroKitPopupSelection.row(9, count: 0) == 0)
        #expect(ZeroKitPopupSelection.moved(9, by: 1, count: 4) == 0)
    }

    @Test func thePointerMovingOntoARowHighlightsIt() {
        var p = ZeroKitPopupSelection.Pointer()
        #expect(p.over(row: 3, at: CGPoint(x: 40, y: 300)) == 3)
        #expect(p.over(row: 4, at: CGPoint(x: 40, y: 318)) == 4)
        // Down from there: the keys' row, the pointer still.
        let keys = ZeroKitPopupSelection.moved(4, by: 1, count: 12)
        #expect(keys == 5)
    }

    @Test func theListScrollingUnderARestingPointerKeepsTheKeysRow() {
        var p = ZeroKitPopupSelection.Pointer()
        let at = CGPoint(x: 40, y: 300)
        #expect(p.over(row: 3, at: at) == 3)
        #expect(p.over(row: 6, at: at) == nil, "the rows moved, the pointer did not")
        #expect(p.over(row: 7, at: CGPoint(x: 41, y: 300)) == 7, "then it moves")
    }

    @Test func aPointerThatLeftAndComesBackHighlights() {
        var p = ZeroKitPopupSelection.Pointer()
        let at = CGPoint(x: 40, y: 300)
        _ = p.over(row: 3, at: at)
        p.left()
        #expect(p.over(row: 3, at: at) == 3)
    }
}
