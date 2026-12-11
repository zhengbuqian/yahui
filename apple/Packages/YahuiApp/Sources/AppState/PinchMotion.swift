import Foundation

/// A two-finger pinch on a plate of the touch grid (or the file viewer), without UI. The plate goes
/// with the fingers from where it is drawn (its place in the layout, or alone over the pane area)
/// toward the other: a pinch out takes it toward alone, a pinch in toward its place. On release it
/// completes when it went past half way (counting the release's speed, `TabSwipe.projection`) or on
/// a flick toward the other side, and springs back otherwise; a pinch during the spring catches it
/// where it is. A plate that cannot change resists: it gives a little and comes back; one whose change
/// is refused when it arrives springs back. `PlatePinch` (PaneLayout) runs it on a display link; the spring is
/// `TabSwipe.spring`. Progress: 0 at its place, 1 alone.
public struct PinchMotion: Equatable, Sendable {
    /// Where a plate is drawn.
    public enum Side: Equatable, Sendable {
        /// At its place in the layout (progress 0).
        case layout
        /// Alone over the pane area: maximized (progress 1).
        case alone

        public var progress: Double { self == .alone ? 1 : 0 }
        public var other: Side { self == .alone ? .layout : .alone }
    }

    public enum Phase: Equatable, Sendable {
        case idle
        /// Under the fingers.
        case tracking
        /// The spring runs toward a side; a pinch catches it.
        case settling(to: Side)
        /// Arrived at a side whose change was refused (`fail` sends it back).
        case holding(Side)
    }

    // The pinch's own numbers; the spring and the release's projection are `TabSwipe`'s.

    /// The pinch scale that takes a plate all the way is how much the plate grows along the side that
    /// grows most (fingers twice as far apart: a half-width plate at full width), kept in this range
    /// so a plate near the area's size and a small one both take a pinch of a usable size.
    public static let travelRange = 1.6...3.0
    /// How far past either end the fingers take a plate (progress), rubber-banded.
    public static let overshoot = 0.08
    /// How far a plate that cannot change gives (progress), rubber-banded.
    public static let give = 0.05
    /// A release at least this fast (progress per second) the way the fingers moved since the pinch
    /// began, by more than `flickDistance`, goes that way: a flick.
    public static let flick = 1.5
    public static let flickDistance = 0.02
    /// The fastest a release starts the spring (progress per second).
    static let maxVelocity = 8.0
    /// Progress is sprung in these units so `TabSwipe.arrived`'s tolerances, in points, apply (a plate
    /// travels about this far).
    static let unit = 1000.0

    /// 0 at its place … 1 alone; a little past either end under the fingers and in the spring.
    public private(set) var progress = 0.0
    public private(set) var phase: Phase = .idle
    /// Where the plate was drawn when the pinch began: what stays until a change is made.
    public private(set) var start: Side = .layout
    /// It cannot change: it gives a little and comes back.
    public private(set) var resists = false
    /// The pinch scale that takes it all the way (`travel(from:to:)`).
    public private(set) var travel = 2.0
    /// Reduce Motion: nothing follows the fingers; a release that completes is at the other side at once.
    public var reduceMotion = false
    /// Pinches that caught the spring (diagnostics).
    public private(set) var catches = 0

    /// Progress where this pinch's fingers started (on a catch, where the spring was), and where they are now.
    private var base = 0.0
    private var raw = 0.0
    private var velocity = 0.0

    public init() {}

    /// The pinch scale that takes a plate from a rect of `from` to one of `to` (widths and heights).
    public static func travel(from: (width: Double, height: Double), to: (width: Double, height: Double)) -> Double {
        let grow = max(ratio(from.width, to.width), ratio(from.height, to.height))
        return min(max(grow, travelRange.lowerBound), travelRange.upperBound)
    }

    private static func ratio(_ a: Double, _ b: Double) -> Double {
        guard a > 0, b > 0 else { return 1 }
        return max(a, b) / min(a, b)
    }

    public var isIdle: Bool { phase == .idle }

    /// The spring runs (a pinch on the same plate catches it).
    public var settling: Bool {
        if case .settling = phase { return true }
        return false
    }

    /// Two fingers on a plate drawn at `start` began to pinch; `travel` is the scale that takes it all
    /// the way, `resists` says it cannot change. A running spring stops where it is and the pinch goes
    /// on from there with the plate's start, travel and resistance.
    public mutating func begin(start: Side, travel: Double, resists: Bool) {
        if settling {
            catches += 1
        } else {
            self.start = start
            self.travel = max(travel, Self.travelRange.lowerBound)
            self.resists = resists
            progress = start.progress
        }
        velocity = 0
        base = unshown(progress)
        raw = base
        phase = .tracking
    }

    /// The fingers' scale now (1 where they came down).
    public mutating func change(scale: Double) {
        guard phase == .tracking else { return }
        raw = base + Foundation.log(max(scale, 0.01)) / Foundation.log(travel)
        guard !reduceMotion else { return }
        progress = shown(raw)
    }

    /// The fingers lifted, the scale `scale` and changing at `scaleVelocity` per second. Returns where
    /// the plate goes (the other side: the pinch completes) and starts the spring there; with Reduce
    /// Motion it is there at once (the next `step` arrives).
    @discardableResult
    public mutating func end(scale: Double, scaleVelocity: Double) -> Side {
        guard phase == .tracking else { return start }
        let v = scale > 0 ? scaleVelocity / (scale * Foundation.log(travel)) : 0
        let to = resists ? start : settle(velocity: v)
        phase = .settling(to: to)
        if reduceMotion {
            progress = to.progress
            velocity = 0
        } else {
            velocity = min(max(v, -Self.maxVelocity), Self.maxVelocity)
        }
        return to
    }

    /// The pinch was cancelled (the system took the touches): back to where it started.
    public mutating func cancel() {
        guard phase == .tracking else { return }
        phase = .settling(to: start)
        velocity = 0
        if reduceMotion { progress = start.progress }
    }

    /// Where a release goes. A flick (fast, the way the fingers moved since this pinch began, by more
    /// than `flickDistance`) goes that way, so a pinch that caught the spring and flicked back springs
    /// back; otherwise past half way, counting the velocity's projection.
    private func settle(velocity v: Double) -> Side {
        let toward = start.other
        let moved = raw - base
        if abs(v) > Self.flick, abs(moved) > Self.flickDistance, v * moved > 0 {
            return (v > 0) == (toward == .alone) ? toward : start
        }
        let way = toward == .alone ? 1.0 : -1.0
        let projected = raw + v * TabSwipe.projection
        return (projected - start.progress) * way > 0.5 ? toward : start
    }

    /// One frame of the spring, `dt` seconds on: the side it arrived at, or nil while it runs (or nothing runs).
    public mutating func step(dt: Double) -> Side? {
        guard case .settling(let to) = phase else { return nil }
        let target = to.progress * Self.unit
        let r = TabSwipe.spring(x: progress * Self.unit, v: velocity * Self.unit, target: target, dt: dt)
        if TabSwipe.arrived(x: r.x, v: r.v, target: target) {
            progress = to.progress
            velocity = 0
            phase = .idle
            return to
        }
        progress = r.x / Self.unit
        velocity = r.v / Self.unit
        return nil
    }

    /// Arrived at `side`: held there until `fail()`.
    public mutating func hold(at side: Side) {
        progress = side.progress
        velocity = 0
        phase = .holding(side)
    }

    /// The change was refused: the plate springs back to where the pinch started.
    public mutating func fail() {
        guard case .holding = phase else { return }
        phase = .settling(to: start)
        velocity = 0
        if reduceMotion { progress = start.progress }
    }

    /// Nothing is held or moving any more (the plate went away, the hold ran out).
    public mutating func reset() {
        phase = .idle
        velocity = 0
        progress = start.progress
    }

    /// Progress shown for the fingers' `raw`: free between the ends and rubber-banded past them; a
    /// plate that resists only gives.
    private func shown(_ raw: Double) -> Double {
        if resists {
            let d = raw - start.progress
            return start.progress + (d < 0 ? -1 : 1) * TabSwipe.rubber(abs(d), Self.give)
        }
        if raw > 1 { return 1 + TabSwipe.rubber(raw - 1, Self.overshoot) }
        if raw < 0 { return -TabSwipe.rubber(-raw, Self.overshoot) }
        return raw
    }

    /// The fingers' progress that shows `p` (a pinch catching the spring takes the plate where it is).
    private func unshown(_ p: Double) -> Double {
        if resists {
            let d = p - start.progress
            return start.progress + (d < 0 ? -1 : 1) * TabSwipe.unrubber(abs(d), Self.give)
        }
        if p > 1 { return 1 + TabSwipe.unrubber(p - 1, Self.overshoot) }
        if p < 0 { return -TabSwipe.unrubber(-p, Self.overshoot) }
        return p
    }
}

/// What a pinch that starts on a plate does (`PlatePinch` asks when two fingers begin to pinch).
public enum PinchStart: Equatable, Sendable {
    /// Nothing: the plate has no maximize (a one-pane tab, a viewer with no file).
    case ignored
    /// The plate resists and says why (Maximize disabled: offline, read-only…).
    case resists(String)
    /// The plate goes with the fingers.
    case moves

    public init(_ availability: Availability) {
        switch availability {
        case .hidden: self = .ignored
        case .disabled(let reason): self = .resists(reason)
        case .enabled: self = .moves
        }
    }
}
