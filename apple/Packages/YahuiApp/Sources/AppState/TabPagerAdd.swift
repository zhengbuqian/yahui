import Foundation

/// The new-tab capsule pulled out past the last tab (design: Tabs ›
/// iPhone): on the last tab, a further swipe toward the next tab pulls a
/// capsule with "+" out of the right edge of the tab capsule's strip,
/// following the finger, with resistance past the point where it is armed.
/// Letting go armed opens a new tab (the tab list's "+" flow); letting go
/// before, or a touch taken away, puts it back and opens nothing. Only on
/// the last tab and only where the runtime offers a new tab; elsewhere the
/// pager's edge is as it was. The pages under the capsule keep their edge
/// (`TabSwipe.displayed`). The finger's way comes from the pager
/// (`TabPagerMotion.pastLast`).
public struct TabPagerAdd: Equatable, Sendable {
    /// What a release does.
    public enum Release: Equatable, Sendable {
        case none
        /// The new-tab flow (the tab list's "+").
        case newTab
    }

    /// The finger's way past the last tab at which the capsule is armed.
    public static let armAt = 72.0
    /// Armed, the finger must come back this far short of `armAt` to disarm it (so it cannot flicker at one line).
    public static let disarmBy = 8.0
    /// Past the armed point the capsule follows the finger with resistance, never more than this further.
    public static let stretch = 36.0

    /// On the last tab, where the runtime offers a new tab.
    public let offered: Bool
    /// Reduce Motion: nothing slides; the capsule fades in when it is armed.
    public let reduceMotion: Bool
    /// The finger's way past the last tab.
    public private(set) var way = 0.0
    /// A release now opens a new tab.
    public private(set) var armed = false

    /// A swipe on the tab capsule that began on the last tab (`lastTab`), where the runtime offers a new
    /// tab (`canAdd`) or not.
    public init(lastTab: Bool, canAdd: Bool, reduceMotion: Bool = false) {
        offered = lastTab && canAdd
        self.reduceMotion = reduceMotion
    }

    /// The finger is `pastLast` past the last tab (`TabPagerMotion.pastLast`).
    public mutating func move(pastLast: Double) {
        guard offered else { return }
        way = max(0, pastLast)
        if way >= Self.armAt {
            armed = true
        } else if way < Self.armAt - Self.disarmBy {
            armed = false
        }
    }

    /// How far the capsule is pulled out: the finger's way, with resistance past the armed point. Reduce
    /// Motion: 0 (it does not slide).
    public var pulled: Double {
        guard offered, !reduceMotion else { return 0 }
        return way <= Self.armAt ? way : Self.armAt + TabSwipe.rubber(way - Self.armAt, Self.stretch)
    }

    /// How much of the capsule is drawn, 0…1: all of it once the finger is past the last tab; Reduce
    /// Motion: only while armed (it fades in there instead of sliding).
    public var shown: Double {
        guard offered else { return 0 }
        if reduceMotion { return armed ? 1 : 0 }
        return way > 0 ? 1 : 0
    }

    /// What letting go does; a touch taken away (`cancelled`) never opens a tab.
    public func release(cancelled: Bool) -> Release {
        !cancelled && armed ? .newTab : .none
    }
}
