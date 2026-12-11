import Foundation

/// Where the inspector goes on touch (iPad at regular width, the iPhone Duo laid flat): a column
/// beside the plates, or a glass panel sliding over them from the right edge.
public enum InspectorPlacement: String, Equatable, Sendable {
    case column
    case slideOver
}

/// The rule that picks the inspector's placement from the window's width.
///
/// It is a column while two plates at the fold threshold still fit beside it (and beside the
/// sidebar when shown); otherwise it slides over. Opening it never hides the sidebar or folds a
/// pane: as a column each plate gets at least the threshold's columns. Only a slide-over needs
/// `roomColumns` more columns per plate to become a column again, so a window resized near the line
/// does not flip it back and forth; the caller gives the current placement only while the window
/// is being resized (nil otherwise: opening it, the sidebar shown or hidden, a rotation).
public struct InspectorFit: Equatable, Sendable {
    /// The fold threshold's width in terminal columns.
    public var foldColumns: Int
    /// The extra columns per plate a slide-over needs to become a column.
    public var roomColumns: Int
    /// One terminal cell's width at the pane font, in points.
    public var cellWidth: Double
    /// A plate's inset around its terminal grid, on each side.
    public var plateInset: Double
    /// The gap between plates, and between a plate and the window's or a column's edge.
    public var gap: Double
    /// The inspector's width, as a column and as a slide-over.
    public var inspectorWidth: Double

    public init(foldColumns: Int = TouchLayout.FoldThreshold.touch.cols, roomColumns: Int = 4, cellWidth: Double,
                plateInset: Double, gap: Double, inspectorWidth: Double) {
        self.foldColumns = foldColumns; self.roomColumns = roomColumns; self.cellWidth = cellWidth
        self.plateInset = plateInset; self.gap = gap; self.inspectorWidth = inspectorWidth
    }

    /// The pane area two plates of `columns` columns need side by side: the plates, the gap between
    /// them and the gap on each side.
    public func paneArea(columns: Int) -> Double {
        2 * (Double(columns) * cellWidth + 2 * plateInset) + 3 * gap
    }

    /// The placement in a window `window` points wide with a sidebar `sidebar` points wide (0 when
    /// hidden), given the current placement while the window is being resized (else nil).
    public func placement(window: Double, sidebar: Double, current: InspectorPlacement?) -> InspectorPlacement {
        let left = window - sidebar - inspectorWidth
        let columns = current == .slideOver ? foldColumns + roomColumns : foldColumns
        return left >= paneArea(columns: columns) ? .column : .slideOver
    }
}

extension WindowState {
    /// A file opened in the window's viewer (`FilePanelStore.opened`) while the inspector is placed
    /// `inspector` (touch; nil while it is hidden, and on the Mac). A slide-over closes, as it would
    /// lie over the viewer (the system's overlaid sidebar closes on a pick the same way); a column
    /// stays. Keep Open on a row is not a file opened (`FilePanelStore.keepOpen`).
    public func fileOpened(inspector: InspectorPlacement?) {
        if inspector == .slideOver { inspectorVisible = false }
    }
}
