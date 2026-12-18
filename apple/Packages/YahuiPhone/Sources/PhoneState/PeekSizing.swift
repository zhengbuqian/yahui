import AppState
import CoreGraphics

/// The peek's terminal size on iPhone and iPad (the sheet that shows a live unplaced terminal): its content area
/// less `side` at each side (where the terminal is drawn) in cells (`PaneGeometry.phoneTerminalCells`), given to
/// the terminal once the sheet is at rest. While the sheet moves (presented, dismissed, or held by a finger that
/// may take it down) nothing is given; once it rests, the last area measured is given if it is not the size given
/// last. The terminal's view then waits for the layout (`LayoutRest`: the keyboard, a rotation) as every terminal does.
public struct PeekSizing: Equatable, Sendable {
    /// The terminal's inset at each side of the content area.
    public let side: Double
    /// The sheet moves: from its presentation until it has appeared, and from a finger's pull until it is back.
    public private(set) var moving = true
    /// The content area measured last.
    public private(set) var area: CGSize?
    /// The size given to the terminal last.
    public private(set) var given: TerminalCells?

    public init(side: Double = 0) { self.side = side }

    /// The content area measured: the size to give now (at rest, a new size), else nil.
    public mutating func measured(_ area: CGSize, cell: CGSize) -> TerminalCells? {
        self.area = area
        return due(cell: cell)
    }

    /// The sheet starts to move (it is presented, or a finger starts to take it down).
    public mutating func began() { moving = true }

    /// The sheet is at rest (it appeared, or the finger let it go back): the size to give now, else nil.
    public mutating func ended(cell: CGSize) -> TerminalCells? {
        moving = false
        return due(cell: cell)
    }

    /// An area that holds a terminal (as the pane screen's: more than 100 × 60 points).
    static func holdsTerminal(_ a: CGSize) -> Bool { a.width > 100 && a.height > 60 }

    private mutating func due(cell: CGSize) -> TerminalCells? {
        guard !moving, let area else { return nil }
        let drawn = CGSize(width: max(0, area.width - 2 * CGFloat(side)), height: area.height)
        guard Self.holdsTerminal(drawn) else { return nil }
        let cells = PaneGeometry.phoneTerminalCells(width: drawn.width, height: drawn.height, cellWidth: cell.width, cellHeight: cell.height)
        guard cells != given else { return nil }
        given = cells
        return cells
    }
}
