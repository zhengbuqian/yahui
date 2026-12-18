import CoreGraphics

extension TabTerminalSession {
    /// A view of one terminal (`terminalId`: the peek over the pane area) shown in `area` points at
    /// `cell` points per cell: the whole grid that fits, opened while idle and resized while open. Both
    /// reach the runtime only once the layout is at rest (`rest`), with the size asked for last.
    public func fit(area: CGSize, cell: CGSize) {
        guard terminalId != nil, cell.width > 0, cell.height > 0 else { return }
        let cols = Int(area.width / cell.width), rows = Int(area.height / cell.height)
        // A transient size (the overlay coming in) is no size to send.
        guard cols >= 10, rows >= 3 else { return }
        switch phase {
        case .idle: open(cols: cols, rows: rows)
        case .open, .opening: resize(cols: cols, rows: rows)
        case .ended: break
        }
    }
}
