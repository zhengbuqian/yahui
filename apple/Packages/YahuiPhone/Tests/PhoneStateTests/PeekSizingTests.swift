import AppState
import CoreGraphics
import Testing
@testable import PhoneState

/// The peek's terminal size: its own content area in cells, given once the sheet is at rest; never while it is
/// presented or a finger holds it.
@Suite struct PeekSizingTests {
    let cell = CGSize(width: 8, height: 16)

    @Test func nothingWhileItIsPresentedThenOnceAtRest() {
        var s = PeekSizing()
        #expect(s.moving, "presented: it moves")
        #expect(s.measured(CGSize(width: 400, height: 640), cell: cell) == nil)
        #expect(s.measured(CGSize(width: 400, height: 600), cell: cell) == nil)
        #expect(s.ended(cell: cell) == TerminalCells(cols: 50, rows: 37), "the last area, once")
        #expect(s.ended(cell: cell) == nil)
        #expect(s.measured(CGSize(width: 400, height: 600), cell: cell) == nil, "the same size is not given again")
    }

    /// A finger pulls the sheet and lets it go back: nothing meanwhile; a size that came meanwhile is given after.
    @Test func aFingersPullHoldsIt() {
        var s = PeekSizing()
        _ = s.measured(CGSize(width: 400, height: 600), cell: cell)
        _ = s.ended(cell: cell)
        s.began()
        #expect(s.measured(CGSize(width: 400, height: 300), cell: cell) == nil)
        #expect(s.ended(cell: cell) == TerminalCells(cols: 50, rows: 18))
        // Pulled and let go back with nothing changed: nothing given.
        s.began()
        #expect(s.ended(cell: cell) == nil)
    }

    /// At rest, a new area (the keyboard, a rotation) is given at once; the terminal's view waits for the layout itself.
    @Test func atRestANewAreaIsGiven() {
        var s = PeekSizing()
        _ = s.ended(cell: cell)
        #expect(s.measured(CGSize(width: 800, height: 400), cell: cell) == TerminalCells(cols: 100, rows: 25))
        #expect(s.measured(CGSize(width: 90, height: 400), cell: cell) == nil, "too small to hold a terminal")
    }

    /// The terminal is drawn `side` in from each side of the content area: its columns are those of the inset area.
    @Test func theColumnsAreTheInsetAreas() {
        var s = PeekSizing(side: 14)
        _ = s.ended(cell: cell)
        #expect(s.measured(CGSize(width: 400, height: 600), cell: cell) == TerminalCells(cols: 46, rows: 37), "(400 − 2 × 14) / 8")
        #expect(s.measured(CGSize(width: 120, height: 600), cell: cell) == nil, "92 points left: too small to hold a terminal")
    }
}
