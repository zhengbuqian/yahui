import AppState
import Foundation

/// A tab row of the iPhone's tab list carried to another place (design:
/// Tabs › iPhone 3/3). A long press on a row of the list at rest lifts it;
/// it follows the finger up or down, each row whose middle it passes slides
/// over by one row to make room, and the release sends one `tab.move` when
/// it is over another place than the one it started in. The rule is the
/// touch tab strip's (`TabSlide`), along the list's rows: a row's extent is
/// its height and the spacing after it. The "+" row and the recent
/// workspaces are not rows here, so nothing moves past the last tab. The
/// list may scroll under the row (by itself, near its top or bottom edge):
/// the row stays under the finger. Where the runtime cannot move the tab
/// (`AppModel.canSlideTab`), the row lifts only a little, gives a little, and
/// settles back; the reason is shown.
public struct TabListReorder: Equatable, Sendable {
    /// The carried row along the list.
    public private(set) var slide: TabSlide
    /// The list's scroll offset when the row was lifted.
    public let scrollFrom: Double
    /// Why the row cannot move (nil: it moves).
    public let refusal: String?

    /// Nil when the tab cannot be carried at all (`availability` hidden), is not among `ids`, or a height is
    /// missing. `heights`: the rows' heights in `ids`' order; `spacing`: between two rows; `scroll`: the list's
    /// scroll offset now (0 at its top).
    public init?(tab: String, ids: [String], heights: [Double], spacing: Double, scroll: Double, availability: Availability) {
        guard !availability.isHidden,
              let s = TabSlide(tab: tab, ids: ids, widths: heights.map { $0 + spacing }, movable: availability.isEnabled)
        else { return nil }
        slide = s
        scrollFrom = scroll
        refusal = availability.reason
    }

    /// The carried tab.
    public var tab: String { slide.tab }
    /// The tabs in the order drawn when it was lifted.
    public var ids: [String] { slide.ids }
    public var movable: Bool { slide.movable }
    /// The place it is over (an index of `ids`), as a selection tick's target.
    public var place: String { String(slide.to) }
    /// How far the carried row is drawn from its own place (down: positive).
    public var offset: Double { slide.offset }

    /// The finger is `dy` below where it was when the row lifted, and the list is scrolled to `scroll`: the row
    /// follows the finger (the list's own scroll since the lift is added, so it stays under it). True when its
    /// place changed.
    @discardableResult
    public mutating func move(dy: Double, scroll: Double) -> Bool {
        slide.move(dy + scroll - scrollFrom)
    }

    /// How far the row at `index` of `ids` is drawn from its place: the carried row by `offset`, the rows it
    /// passed by one row up or down, the others not.
    public func shift(_ index: Int) -> Double { slide.shift(index) }

    /// The order with the carried tab where it is now.
    public var order: [String] { slide.order }

    /// What a release sends: nil when it is over the place it started in, or it cannot move (nothing is sent).
    public var commit: TabSlide.Move? { slide.commit }

    /// How fast the list scrolls under a carried row held near its top or bottom edge (points a second;
    /// positive: toward its top, the earlier rows coming in): the finger `y` from the list's top, the list
    /// `height` tall on screen, its rows `content` tall, scrolled to `scroll`. None when the rows fit, or at
    /// that end already.
    public static func scrollSpeed(y: Double, height: Double, content: Double, scroll: Double) -> Double {
        guard content > height + 0.5 else { return 0 }
        let speed = TabSlide.edgeSpeed(x: y, room: height)
        if speed > 0, scroll <= 0 { return 0 }
        if speed < 0, scroll >= content - height { return 0 }
        return speed
    }

    /// The scroll offset `dt` seconds on at `speed` (`scrollSpeed`), within the rows.
    public static func scrolled(_ scroll: Double, speed: Double, dt: Double, height: Double, content: Double) -> Double {
        min(max(scroll - speed * dt, 0), max(0, content - height))
    }
}
