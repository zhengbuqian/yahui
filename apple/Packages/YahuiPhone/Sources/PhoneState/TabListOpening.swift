import Foundation

/// Where the iPhone's tab list opens (by a tap or pulled out of the tab capsule): with more tabs than its room
/// shows, its rows are scrolled by the least that shows the current tab's row whole, the list's padding beside it;
/// rows that fit are not scrolled.
public enum TabListOpening {
    /// The rows' scroll offset at open (0: at their top). `index`: the current tab's row among the rows (nil: not
    /// among them); each row `rowHeight` tall, `spacing` between two, `padding` around them all; the rows `content`
    /// tall (padding included) in a list `height` tall on screen. A list shorter than a row shows the row's top.
    public static func scroll(index: Int?, rowHeight: Double, spacing: Double, padding: Double,
                              content: Double, height: Double) -> Double {
        guard let index, index >= 0, content > height, height > 0 else { return 0 }
        let top = padding + Double(index) * (rowHeight + spacing)
        let least = min(top + rowHeight + padding - height, top - padding)
        return min(max(least, 0), content - height)
    }
}
