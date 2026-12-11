import Foundation

/// The room the sidebar takes from the pane area when shown (the inspector's rule and the peek
/// panel read it). The Mac: the column's width when last measured at rest; until then the one it
/// is expected to open at. Touch: from `SidebarFit` (0 over the plates). A width measured while
/// the column slides is a frame of the slide, not kept.
public struct SidebarColumnWidth: Equatable, Sendable {
    /// The sidebar visibility the column last came to rest at.
    public private(set) var settledVisible: Bool
    public private(set) var width: Double?

    public init(sidebarVisible: Bool, width: Double? = nil) {
        settledVisible = sidebarVisible
        self.width = width
    }

    /// The column is moving: the visibility asked differs from the settled one.
    public func moving(visible: Bool) -> Bool { visible != settledVisible }

    /// The Mac: the column measured `sidebar` wide; kept while it is shown at rest.
    public mutating func measured(_ sidebar: Double, visible: Bool) {
        guard !moving(visible: visible), visible, sidebar > 0 else { return }
        width = sidebar
    }

    /// Touch: the room it takes (`SidebarFit.room`). From the window's width, not measured: kept at
    /// once, hidden or moving too.
    public mutating func takes(_ room: Double) {
        guard room >= 0 else { return }
        width = room
    }

    /// The slide is over.
    public mutating func settle(visible: Bool) { settledVisible = visible }
}

/// The collapsed sidebar shown for a moment as its own panel over the panes, from the window's
/// left edge (not a column of the split view: the panes never resize, the column never shows).
///
/// The pointer resting at the edge (`edgeWidth`, `dwell`) slides it in; the pointer leaving it
/// slides it out after `grace`; so does Esc. A row picked in it keeps it (the pointer is there:
/// the panel leaves when the pointer does). A context menu or a rename field
/// opened from it keeps it. Toggle Sidebar hides it and expands the real sidebar. The view runs
/// the timers this returns; a stale timer's event carries an old `timer` number and is ignored.
public struct SidebarPeek: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case hidden
        /// The pointer is at the edge: the dwell runs.
        case armed
        case shown
        /// The pointer left the panel: the grace runs.
        case leaving
    }

    /// What keeps the panel while the pointer is away.
    public enum Hold: Hashable, Sendable { case menu, rename }

    public enum Event: Equatable, Sendable {
        case enteredEdge
        case leftEdge
        /// `buttonDown`: a drag passing the edge (a divider, a selection) never opens it.
        case dwellElapsed(timer: Int, buttonDown: Bool)
        case enteredPanel
        case leftPanel
        case graceElapsed(timer: Int)
        /// A row picked in the panel: the pointer is in it, so it stays (a running grace ends).
        case rowPicked
        /// `atEdge`: the pointer is still in the edge strip (it must leave before it opens again).
        case escape(atEdge: Bool)
        case hold(Hold, Bool)
        /// The real sidebar shows (Toggle Sidebar), or the setting is turned off.
        case reset
    }

    /// A timer the view starts; it sends the matching event with `timer` after the delay.
    public enum Effect: Equatable, Sendable {
        case none
        case startDwell(timer: Int)
        case startGrace(timer: Int)
    }

    public static let edgeWidth: Double = 6
    public static let dwell: Duration = .milliseconds(150)
    public static let grace: Duration = .milliseconds(250)
    public static let slide: TimeInterval = 0.15

    public private(set) var phase: Phase = .hidden
    public private(set) var holds: Set<Hold> = []
    public private(set) var pointerInside = false
    /// Dismissed (Esc, a picked row) with the pointer at the edge: uncovered, the strip sees it
    /// there at once; it opens again only after the pointer has left the edge.
    public private(set) var waitsForLeave = false
    private var timer = 0

    public init() {}

    public var visible: Bool { phase == .shown || phase == .leaving }

    /// Applies `event`; returns the timer to start and whether the event was taken (Esc is then not passed on).
    @discardableResult
    public mutating func send(_ event: Event) -> (effect: Effect, handled: Bool) {
        switch event {
        case .enteredEdge:
            guard phase == .hidden, !waitsForLeave else { return (.none, false) }
            phase = .armed
            timer += 1
            return (.startDwell(timer: timer), true)
        case .leftEdge:
            waitsForLeave = false
            guard phase == .armed else { return (.none, false) }
            phase = .hidden
            return (.none, true)
        case .dwellElapsed(let t, let down):
            guard phase == .armed, t == timer else { return (.none, false) }
            phase = down ? .hidden : .shown
            pointerInside = !down
            return (.none, true)
        case .enteredPanel:
            pointerInside = true
            guard phase == .leaving else { return (.none, false) }
            phase = .shown
            return (.none, true)
        case .leftPanel:
            pointerInside = false
            return startGraceIfFree()
        case .graceElapsed(let t):
            guard phase == .leaving, t == timer else { return (.none, false) }
            hide()
            return (.none, true)
        case .rowPicked:
            guard visible else { return (.none, false) }
            pointerInside = true
            if phase == .leaving { phase = .shown; timer += 1 }
            return (.none, false)
        case .escape(let atEdge):
            guard visible, holds.isEmpty else { return (.none, false) }
            hide()
            waitsForLeave = atEdge
            return (.none, true)
        case .hold(let h, let on):
            if on {
                // Only what opens from it holds it (a menu over the panes does not).
                guard visible else { return (.none, false) }
                holds.insert(h)
                if phase == .leaving { phase = .shown; timer += 1 }
                return (.none, true)
            }
            guard holds.remove(h) != nil else { return (.none, false) }
            return startGraceIfFree()
        case .reset:
            hide()
            waitsForLeave = false
            return (.none, true)
        }
    }

    private mutating func startGraceIfFree() -> (effect: Effect, handled: Bool) {
        guard phase == .shown, holds.isEmpty, !pointerInside else { return (.none, false) }
        phase = .leaving
        timer += 1
        return (.startGrace(timer: timer), true)
    }

    private mutating func hide() {
        phase = .hidden
        holds = []
        pointerInside = false
        timer += 1
    }
}
