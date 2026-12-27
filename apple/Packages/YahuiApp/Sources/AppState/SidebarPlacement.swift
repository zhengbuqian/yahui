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

    /// The sidebar beside the plates of a window a fold divides left and right (`SidebarHalves`): each has its
    /// side of the fold, whatever the plates' threshold (the other half is as wide as an iPhone's screen, and the
    /// plates fold in it as in any narrow area). Nil where nothing divides so, or the card's side is narrower
    /// than the card: the placement is `placement(window:)`'s.
    public func halves(window: Double, fold: ScreenPlaces.Fold?, rightToLeft: Bool = false) -> SidebarHalves? {
        guard let h = SidebarHalves(fold: fold, window: window, gap: gap, rightToLeft: rightToLeft),
              h.cardWidth >= sidebarWidth - gap else { return nil }
        return h
    }

    /// The pane area's leading inset while the card is `shown` of the way in (0 hidden, 1 in place).
    public static func inset(room: Double, shown: Double) -> Double { room * max(0, min(1, shown)) }
}

/// The sidebar card's form on touch: the placement the window's width gives (`SidebarFit`), or floating, whatever the
/// width (Settings › Appearance › Sidebar › Floating sidebar, `AppPreferences.floatingSidebar`).
///
/// Beside, the plates and the tab row give up the card's room as it comes. Over (a window too narrow for a plate beside
/// it), the card lies over both, with its passing exits: a tap outside it (taken), a workspace picked in it, Esc and ⌘.
/// while it holds the keyboard. Floating, the card lies over the plates the way the inspector's slide-over does, mirrored:
/// the plates keep their frames and the tab row starts where the card ends, as it ends where the inspector's panel
/// starts. It stays while the user works in it and hides when the user acts on the detail (`FloatingSidebarHides`).
public enum SidebarForm: String, Equatable, Sendable {
    case beside
    case over
    case floating

    public init(placement: SidebarPlacement?, floating: Bool) {
        self = floating ? .floating : placement == .beside ? .beside : .over
    }

    /// The card lies over the plates: they keep their frames, and the card has the deeper shadow and its swipe.
    public var liesOver: Bool { self != .beside }
    /// The exits of a card that lies over the plates for a moment: a tap outside it that does nothing else, a workspace
    /// picked in it, and the keyboard held while it shows (Esc and ⌘.).
    public var passing: Bool { self == .over }

    /// The room the plates give up while the card is in place: `room` beside them (the card and its gap, or the card's
    /// half of a fold), none where it lies over them.
    public func platesRoom(_ room: Double) -> Double { self == .beside ? room : 0 }
    /// The room the tab row gives up besides the plates': floating, the card's (beside, the row moves with the plates;
    /// over, the card lies over its start).
    public func tabRowRoom(_ room: Double) -> Double { self == .floating ? room : 0 }
}

/// What hides the floating sidebar by itself; neither is taken from what it reaches (the touch acts, the key is typed).
public enum FloatingSidebarHides {
    /// When a touch hides the card.
    public enum When: Equatable, Sendable {
        case never
        /// As it begins: the plates and the inspector stay where they are as the card goes.
        case now
        /// As it ends: the tab row moves back to the window's edge as the card goes, and a tab or a button that moved
        /// from under the finger would lose the tap.
        case whenItEnds
    }

    /// A touch that begins at `x`, `y` on the window's content hides the card if it is inside the detail (`detail`: the
    /// tab row, the plates, the inspector) and outside each of `kept` (the card, the sidebar's button); on the tab row
    /// (`row`) when it ends. All in the window's coordinates.
    public static func touch(x: Double, y: Double, detail: PaneGeometry.Rect, kept: [PaneGeometry.Rect], row: PaneGeometry.Rect?) -> When {
        func inside(_ r: PaneGeometry.Rect) -> Bool { x >= r.x && x < r.maxX && y >= r.y && y < r.maxY }
        guard inside(detail), !kept.contains(where: inside) else { return .never }
        return row.map(inside) == true ? .whenItEnds : .now
    }

    /// A key press (HID usage `usage`) that goes on to the view holding the keyboard: one typed into a pane (`paneHolds`:
    /// its terminal or its chat holds the keyboard). Not a modifier key alone, and not with ⌘ (a command: Toggle Sidebar
    /// is one).
    public static func key(usage: Int, command: Bool, paneHolds: Bool) -> Bool {
        // Left and right Control, Shift, Option and Command (0xE0–0xE7), and Caps Lock (0x39).
        let modifier = (0xE0...0xE7).contains(usage) || usage == 0x39
        return paneHolds && !command && !modifier
    }
}

/// The sidebar card's width on touch, from the window's width alone: `share` of it in whole points, no narrower than
/// `least` and no wider than `most` (`touch-sidebar-min-width`, `touch-sidebar-width`). A window too narrow for the
/// widest card keeps more of its width for the plates; what the card holds never widens it (its foot's meters take
/// the room it leaves them).
public enum TouchSidebarWidth {
    public static let share = 0.3

    public static func card(window: Double, least: Double, most: Double) -> Double {
        min(most, max(least, (window * share).rounded()))
    }
}

/// The sidebar and the detail on the two sides of a fold that divides the window left and right (the device held
/// as a book, partly open): the card takes the leading side up to the fold's strip, the detail starts where the
/// strip ends, and nothing lies in the strip.
public struct SidebarHalves: Equatable, Sendable {
    /// The card's width: from its gap at the window's edge to the strip.
    public var cardWidth: Double
    /// The room the detail gives up at its leading edge: up to the strip's far side, less the gap the plates keep
    /// from the detail's edge themselves, so they start where the strip ends.
    public var room: Double

    /// Nil unless `fold` divides the window (`active`) left and right.
    public init?(fold: ScreenPlaces.Fold?, window: Double, gap: Double, rightToLeft: Bool = false) {
        guard let fold, fold.active, fold.upright else { return nil }
        let start = rightToLeft ? window - fold.frame.maxX : fold.frame.minX
        let end = rightToLeft ? window - fold.frame.minX : fold.frame.maxX
        guard start > gap, end < window else { return nil }
        cardWidth = start - gap
        room = end - gap
    }
}
