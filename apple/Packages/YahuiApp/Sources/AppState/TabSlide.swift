import Foundation

/// The selected tab moved along the touch tab strip by a finger (design:
/// Touch › Tabs): the capsule follows the finger along the strip, each tab
/// whose middle the capsule's centre passes slides over to make room, and the
/// release sends one `tab.move` when the slot it is over is not the one it
/// started in. A tab that cannot move gives a little and springs back.
/// Points along the strip; `dx` is the finger's way from where it came down,
/// less the strip's own scroll since then, so the capsule stays under it.
public struct TabSlide: Equatable, Sendable {
    /// The `tab.move` a release sends: `tab` before `before` (nil: the end).
    public struct Move: Equatable, Sendable {
        public var tab: String
        public var before: String?

        public init(tab: String, before: String?) { self.tab = tab; self.before = before }
    }

    /// The tabs in the order drawn when the finger came down, and their widths.
    public let ids: [String]
    public let widths: [Double]
    /// The slot the carried tab started in.
    public let from: Int
    /// False: `tab.move` cannot run now; it gives a little and goes nowhere.
    public let movable: Bool
    /// How far the capsule is drawn from its slot.
    public private(set) var offset = 0.0
    /// The slot it is over.
    public private(set) var to: Int

    /// A refused capsule follows this share of the finger's way, at most `maxGive` points.
    public static let give = 0.15
    public static let maxGive = 24.0
    /// Past the first or last slot the capsule follows this share of the finger's way (a rubber band).
    public static let rubber = 0.55

    /// Nil when `tab` is not among `ids` or a width is missing.
    public init?(tab: String, ids: [String], widths: [Double], movable: Bool) {
        guard let from = ids.firstIndex(of: tab), widths.count == ids.count else { return nil }
        self.ids = ids
        self.widths = widths
        self.from = from
        self.movable = movable
        to = from
    }

    public var tab: String { ids[from] }

    /// The finger is `dx` along the strip: the capsule follows it, the slot follows the capsule; with the
    /// finger off the strip (`inside` false), the slot it started in, so a release there sends nothing.
    /// True when the slot changed (a selection tick).
    @discardableResult
    public mutating func move(_ dx: Double, inside: Bool = true) -> Bool {
        guard movable else {
            offset = max(-Self.maxGive, min(Self.maxGive, dx * Self.give))
            return false
        }
        let lo = -widths[..<from].reduce(0, +), hi = widths[(from + 1)...].reduce(0, +)
        offset = dx < lo ? lo + (dx - lo) * Self.rubber : dx > hi ? hi + (dx - hi) * Self.rubber : dx
        let slot = inside ? Self.slot(from: from, dx: offset, widths: widths) : from
        guard slot != to else { return false }
        to = slot
        return true
    }

    /// The slot a capsule `dx` from slot `from` is over: past every tab whose middle its centre passed.
    public static func slot(from: Int, dx: Double, widths: [Double]) -> Int {
        guard widths.indices.contains(from) else { return from }
        var to = from
        // From the capsule's centre to the next tab's middle.
        var reach = widths[from] / 2
        if dx > 0 {
            while to + 1 < widths.count, dx > reach + widths[to + 1] / 2 {
                reach += widths[to + 1]
                to += 1
            }
        } else if dx < 0 {
            while to > 0, -dx > reach + widths[to - 1] / 2 {
                reach += widths[to - 1]
                to -= 1
            }
        }
        return to
    }

    /// How far the tab at `index` (of `ids`) slides to make room: the tabs passed take the carried
    /// tab's place, each by its width; the others stay. The carried tab itself: `offset`.
    public func shift(_ index: Int) -> Double {
        if index == from { return offset }
        if from < to, index > from, index <= to { return -widths[from] }
        if to < from, index >= to, index < from { return widths[from] }
        return 0
    }

    /// The order with the carried tab in the slot it is over.
    public var order: [String] {
        var out = ids
        out.insert(out.remove(at: from), at: to)
        return out
    }

    /// What a release sends: nil when it is over the slot it started in (nothing changes).
    public var commit: Move? {
        guard movable, to != from else { return nil }
        let out = order
        return Move(tab: ids[from], before: to + 1 < out.count ? out[to + 1] : nil)
    }

    /// How fast the strip scrolls under a capsule held near one of its ends: the finger `x` from the
    /// strip's visible start, `room` wide; within `edge` of an end, faster the nearer, up to `top`
    /// points a second. Positive: the strip moves toward its end (its earlier tabs come in).
    public static func edgeSpeed(x: Double, room: Double, edge: Double = 44, top: Double = 500) -> Double {
        guard room > 2 * edge else { return 0 }
        if x < edge { return top * min(1, (edge - x) / edge) }
        if x > room - edge { return -top * min(1, (x - (room - edge)) / edge) }
        return 0
    }
}

/// A tab order a release committed (a capsule moved along the strip, by
/// touch or the pointer), drawn until the catalog brings it, the way
/// `RatioDrag` holds a ratio: an older order from the catalog is not drawn
/// meanwhile. A command that failed or was refused lets it go (its toast says
/// why), and so does `settle` after the command ended without the catalog
/// bringing it; then the catalog's order is drawn again.
public struct TabOrderHold: Equatable, Sendable {
    /// The order drawn while held.
    public private(set) var order: [String]?
    /// Each hold's number: a late answer for an earlier hold lets nothing go.
    public private(set) var number = 0

    /// How long after its command ended a hold the catalog did not bring is kept.
    public static let settle: Duration = .seconds(3)

    public init() {}

    /// Holds `order`; returns its number.
    @discardableResult
    public mutating func hold(_ order: [String]) -> Int {
        number += 1
        self.order = order
        return number
    }

    /// The order to draw for the catalog's `ids`: the held one while it holds the same tabs.
    public func shown(_ ids: [String]) -> [String] {
        guard let order, order.count == ids.count, Set(order) == Set(ids) else { return ids }
        return order
    }

    /// The catalog brought `ids`: the hold ends when they are its order, or other tabs.
    public mutating func catalog(_ ids: [String]) {
        guard let order else { return }
        if ids == order || Set(ids) != Set(order) { self.order = nil }
    }

    /// Hold `number` lets go: its command failed or was refused, or `settle` passed.
    public mutating func release(_ number: Int) {
        if number == self.number { order = nil }
    }
}

extension AppModel {
    /// Whether the touch strip's drag may move `tabId`: enabled when `tab.move` can run on it now
    /// (one tab alone too: it has nowhere to go); otherwise disabled with the reason, which the
    /// strip shows under the tab (a runtime without `tab.move`: it does not support it).
    public func canSlideTab(_ machineId: String, _ tabId: String) -> Availability {
        guard let (t, _) = tabContext(machineId, tabId) else { return .hidden }
        let a = availability("tab.move", machineId: machineId, runtimeId: t.runtimeId, target: target(.tab, tabId, machineId))
        if a.isHidden { return .disabled(L10n.t("reason.notSupported")) }
        return a
    }
}
