import Foundation

/// Where the sidebar goes on touch (iPad at regular width, the iPhone Duo laid flat): a column
/// beside the plates, which give it its room, or a card lying over them, which leaves them as
/// they are.
public enum SidebarPlacement: String, Equatable, Sendable {
    case beside
    case over
}

/// The rule that picks the sidebar's placement from the window's width.
///
/// Beside the plates while one plate at the fold threshold still fits beside it, with the gap on
/// each side of the plate; otherwise over them (portrait, a narrow window), so showing it neither
/// folds a pane nor squeezes the plates under the threshold. Decided before the inspector's
/// placement, whose rule takes the room the sidebar takes (`InspectorFit`).
public struct SidebarFit: Equatable, Sendable {
    /// The fold threshold's width in terminal columns.
    public var foldColumns: Int
    /// One terminal cell's width at the pane font, in points.
    public var cellWidth: Double
    /// A plate's inset around its terminal grid, on each side.
    public var plateInset: Double
    /// The gap between plates, and between a plate and the window's or a column's edge.
    public var gap: Double
    /// The room the sidebar takes beside the plates: its card and the gap between it and the
    /// window's edge.
    public var sidebarWidth: Double

    public init(foldColumns: Int = TouchLayout.FoldThreshold.touch.cols, cellWidth: Double, plateInset: Double, gap: Double,
                sidebarWidth: Double) {
        self.foldColumns = foldColumns; self.cellWidth = cellWidth; self.plateInset = plateInset
        self.gap = gap; self.sidebarWidth = sidebarWidth
    }

    /// The pane area one plate at the fold threshold needs: the plate and the gap on each side.
    public var plateArea: Double { Double(foldColumns) * cellWidth + 2 * plateInset + 2 * gap }

    /// The placement in a window `window` points wide.
    public func placement(window: Double) -> SidebarPlacement {
        window - sidebarWidth >= plateArea ? .beside : .over
    }

    /// The room the sidebar takes from the pane area when shown: its width beside the plates,
    /// nothing over them.
    public func room(_ placement: SidebarPlacement) -> Double { placement == .beside ? sidebarWidth : 0 }

    /// The pane area's leading inset while the card is `shown` of the way in (0 hidden, 1 in place).
    public static func inset(room: Double, shown: Double) -> Double { room * max(0, min(1, shown)) }
}
