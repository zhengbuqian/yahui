import Testing
@testable import PhoneState

// Where the iPhone's tab list opens: rows 52 pt with 6 pt between them and 8 pt of padding around them (the
// list's own), the current tab's row whole in view.

@Suite struct TabListOpeningTests {
    /// The rows' height with the padding: `rows` rows (the tabs and the "+").
    func content(_ rows: Int) -> Double { 16 + Double(rows) * 52 + Double(rows - 1) * 6 }

    func scroll(_ index: Int?, rows: Int, height: Double) -> Double {
        TabListOpening.scroll(index: index, rowHeight: 52, spacing: 6, padding: 8, content: content(rows), height: height)
    }

    /// Rows that fit are not scrolled, whichever tab is current.
    @Test func rowsThatFitAreNotScrolled() {
        #expect(content(6) == 358)
        for i in 0..<5 { #expect(scroll(i, rows: 6, height: 358) == 0) }
        #expect(scroll(4, rows: 6, height: 400) == 0)
    }

    /// Eleven tabs and the "+" in a list 460 pt tall: the last tab current, the rows scrolled by the least that
    /// shows its row whole with the padding under it (its bottom 8 pt above the list's); the "+" stays below.
    @Test func theLastTabIsScrolledToByTheLeast() {
        let s = scroll(10, rows: 12, height: 460)
        #expect(s == 188)
        let top = 8 + 10 * 58 - s, bottom = top + 52
        #expect(top >= 8 && bottom == 460 - 8, "whole, the padding under it")
        #expect(s < content(12) - 460, "not to the rows' end: the + under it stays out")
        #expect(scroll(7, rows: 12, height: 460) == 14, "a row just past the list's foot: just that far")
    }

    /// A current row already in view where the rows start is not scrolled to.
    @Test func aRowInViewAtTheTopIsNotScrolled() {
        #expect(scroll(0, rows: 12, height: 460) == 0)
        #expect(scroll(6, rows: 12, height: 460) == 0, "its bottom (408) and the padding inside the list")
    }

    /// Within the rows' own scroll; no current row among them: not scrolled; a list shorter than a row: its top.
    @Test func edges() {
        #expect(scroll(30, rows: 12, height: 460) == content(12) - 460, "at most to the rows' end")
        #expect(scroll(nil, rows: 12, height: 460) == 0)
        #expect(scroll(3, rows: 12, height: 40) == 8 + 3 * 58 - 8, "the row's top with the padding above it")
        #expect(scroll(3, rows: 12, height: 0) == 0, "not laid out yet")
    }
}
