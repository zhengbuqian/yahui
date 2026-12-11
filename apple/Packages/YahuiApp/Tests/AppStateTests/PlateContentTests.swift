import Foundation
import Testing
@testable import AppState

/// What a plate shows under its header when it is shorter than its place (the keyboard up): content that
/// does not fit the room is not drawn, the focused plate's shows its bottom part, and a terminal shows whole
/// rows down to the cursor's row.
@Suite("Plate content")
struct PlateContentTests {
    /// A plate given its header line only (room 0) draws nothing under it, focused or not; a chat whose
    /// message box needs 92 pt (the box and the plate's bottom inset) is learnt from its layout there and is
    /// not drawn in a 60 pt room either (no glimpse of a cut box), unless its plate is the focused one. In
    /// 92 pt or more it is drawn again. (Before: the content kept its height, pushed the header out of the
    /// plate and was drawn over the next plate's header.)
    @Test func contentThatDoesNotFitItsRoomIsNotDrawn() {
        var chat = TouchLayout.ContentRoom()
        #expect(chat.shown(in: 300, focused: false), "nothing learnt yet: drawn")
        #expect(!chat.shown(in: 0, focused: false), "the header line alone")
        #expect(!chat.shown(in: 0, focused: true))
        chat.measured(92, in: 0)
        #expect(chat.least == 92)
        #expect(!chat.shown(in: 60, focused: false), "a box cut in half is not drawn")
        #expect(chat.shown(in: 60, focused: true), "the focused plate's box, its bottom part in view")
        #expect(chat.shown(in: 92, focused: false))
        #expect(chat.shown(in: 200, focused: false))
        // Laid out in a room it fits, the content is the room's height: what it needs is no more than that.
        chat.measured(200, in: 200)
        #expect(chat.least == 92, "a larger room says nothing new")
        chat.measured(80, in: 80)
        #expect(chat.least == 80, "it fitted in 80 (its box got shorter)")
        #expect(chat.shown(in: 80, focused: false))
    }

    /// A plate that shrinks but whose content still fits stays drawn (no frame without it as the keyboard
    /// comes up): its earlier, larger heights are not what it needs. A terminal fits any room.
    @Test func contentThatStillFitsStaysDrawnAsThePlateShrinks() {
        var terminal = TouchLayout.ContentRoom()
        terminal.measured(681, in: 681)
        #expect(terminal.shown(in: 152, focused: false))
        terminal.measured(152, in: 152)
        #expect(terminal.shown(in: 81, focused: false))
        #expect(terminal.least == 0)
    }

    /// The focused shell plate over the keyboard: 102.5 pt shown of a grid of 12 rows 19 pt high (228 pt). Five
    /// whole rows fit; the 7.5 pt left stay empty above them. With the prompt on the first row (a new shell) the
    /// first five rows; with the cursor further down the five ending at its row; after `seq 1 40` (the cursor on
    /// the last row) the last five; with the cursor hidden the last five too. (Before: the terminal was moved up
    /// by points, 125.5 after `seq 1 40`, so the first row shown was cut in half under the header.)
    @Test func aTerminalOverTheKeyboardShowsWholeRowsDownToTheCursor() {
        func shown(_ cursor: Int?) -> TouchLayout.TerminalRows? {
            TouchLayout.terminalRows(room: 102.5, cell: 19, cursorRow: cursor, rows: 12)
        }
        #expect(shown(0) == TouchLayout.TerminalRows(rows: 0..<5, topInset: 7.5), "the prompt on the first row")
        #expect(shown(6) == TouchLayout.TerminalRows(rows: 2..<7, topInset: 7.5), "down to the cursor's row")
        #expect(shown(11) == TouchLayout.TerminalRows(rows: 7..<12, topInset: 7.5), "the cursor on the last row")
        #expect(shown(nil) == TouchLayout.TerminalRows(rows: 7..<12, topInset: 7.5), "the cursor hidden: the grid's last rows")
        #expect(shown(30) == TouchLayout.TerminalRows(rows: 7..<12, topInset: 7.5), "a cursor read below the grid")
        for c in [0, 6, 11, nil] {
            let s = shown(c)
            #expect(s.map { $0.topInset + Double($0.rows.count) * 19 } == 102.5, "whole rows and the room's rest above them")
        }
        #expect(TouchLayout.terminalRows(room: 95, cell: 19, cursorRow: 11, rows: 12)
                == TouchLayout.TerminalRows(rows: 7..<12, topInset: 0), "a room of whole rows: nothing left over")
        #expect(TouchLayout.terminalRows(room: 10, cell: 19, cursorRow: 0, rows: 12)?.rows.isEmpty == true,
                "less than a row: no row shown")
    }

    /// A grid that fits its room shows as it is; one taller than its plate with the keyboard down (a grid larger
    /// than the plate until Herdr's new size arrives) shows whole rows down to the cursor's row too.
    @Test func aGridTallerThanItsPlateShowsWholeRows() {
        #expect(TouchLayout.terminalRows(room: 228, cell: 19, cursorRow: 11, rows: 12) == nil, "the grid fits")
        #expect(TouchLayout.terminalRows(room: 227.6, cell: 19, cursorRow: 11, rows: 12) == nil, "within half a point")
        #expect(TouchLayout.terminalRows(room: 227, cell: 19, cursorRow: 11, rows: 12)
                == TouchLayout.TerminalRows(rows: 1..<12, topInset: 18))
        #expect(TouchLayout.terminalRows(room: 300, cell: 19, cursorRow: 3, rows: 20)
                == TouchLayout.TerminalRows(rows: 0..<15, topInset: 15))
        #expect(TouchLayout.terminalRows(room: 300, cell: 19, cursorRow: 19, rows: 20)
                == TouchLayout.TerminalRows(rows: 5..<20, topInset: 15))
    }
}
