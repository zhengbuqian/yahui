import Foundation

/// When the iPhone's switching gestures give a selection tick (the
/// system's selection feedback): the pane switcher dragged out of the pane
/// button, the tab list pulled down from the tab capsule, the tab capsule's
/// swipes, a tab row carried in the tab list and the new-tab capsule pulled
/// out past the last tab. One rule for all: each gesture is a sequence of
/// targets (a tile, a row, a place, a tab), and arriving on a target other
/// than the last one ticks, the first one too; staying on one never ticks
/// twice, and leaving a target for none does not tick.
public struct SelectionTicks: Equatable, Sendable {
    /// The target now (nil: none).
    public private(set) var target: String?
    /// The ticks so far.
    public private(set) var count = 0

    /// A gesture that begins on `target` (nil: on none): being there gives no tick.
    public init(on target: String? = nil) { self.target = target }

    /// The finger's target is now `target` (nil: none). True: that is a tick.
    @discardableResult
    public mutating func over(_ target: String?) -> Bool {
        defer { self.target = target }
        guard let target, target != self.target else { return false }
        count += 1
        return true
    }
}
