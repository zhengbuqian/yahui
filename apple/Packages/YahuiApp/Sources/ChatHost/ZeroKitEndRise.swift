import Foundation

/// The view's motion to the conversation's end while it follows the end: it rises when an own send's bubble, or a
/// send's line, is added there (the new rows come up from behind what lies over the bottom, the message box), and it
/// settles when the end shrinks (the turn's line leaves: the rows above come down to the new end from where they
/// were). Either way the offset moves to the new end by an ease-out of `duration`, with no overshoot. It begins at the
/// first frame stepped after it was made (a layout may run long after the last frame). A change of the end during the
/// motion retargets it from where it is: on in the same direction at the speed it has (no jump, no restart from the
/// beginning; a motion that already moves faster than a fresh ease-out of the rest would start ends sooner, so its
/// speed never drops at once), or back the other way by a fresh ease-out from where it is. Pure: the controller steps
/// it with the frame's time and stops it at the reader's own touch or scroll.
struct ZeroKitEndRise: Equatable {
    static let duration: Double = 0.28

    private(set) var from: Float
    private(set) var to: Float
    /// The curve's slope at its start (offset per unit of the curve's time, over the distance): 3 for a fresh ease-out,
    /// less where a retarget carries on a slower motion.
    private var slope: Float = 3
    /// When it began (nil: not stepped yet; it shows `from`).
    private(set) var start: Double?
    private var length: Double = Self.duration

    /// A motion from `from` to `to` that begins at its first step (`begun(at:)`).
    init(from: Float, to: Float) {
        self.from = from
        self.to = to
    }

    /// Begun at `now`, if it had not begun.
    func begun(at now: Double) -> ZeroKitEndRise {
        guard start == nil else { return self }
        var r = self
        r.start = now
        return r
    }

    private func progress(_ now: Double) -> Float {
        guard let start else { return 0 }
        return Float(min(1, max(0, (now - start) / length)))
    }

    /// The offset at `now`: a cubic from `from` to `to` that leaves at `slope` and arrives at rest.
    func offset(at now: Double) -> Float {
        let u = progress(now), m = slope
        let p = (m - 2) * u * u * u + (3 - 2 * m) * u * u + m * u
        return from + (to - from) * p
    }

    /// The offset's speed at `now` (points per second).
    func speed(at now: Double) -> Float {
        let u = progress(now), m = slope
        guard start != nil, u < 1 else { return 0 }
        let dp = 3 * (m - 2) * u * u + 2 * (3 - 2 * m) * u + m
        return (to - from) * dp / Float(length)
    }

    func ended(at now: Double) -> Bool { start.map { now - $0 >= length } ?? false }

    /// The end moved to `end` at `now`: the motion goes on to it from where it is (not begun: it goes there from where
    /// it starts). Further in the direction it moves, at the speed it has; the other way, by a fresh ease-out. An end
    /// where the motion is now ends it there (nil).
    func retargeted(_ end: Float, now: Double) -> ZeroKitEndRise? {
        guard end != to else { return self }
        let at = offset(at: now), v = speed(at: now)
        let distance = end - at
        guard abs(distance) > 0.25 else { return nil }
        var next = ZeroKitEndRise(from: at, to: end)
        guard start != nil else { return next }
        next.start = now
        if v * distance > 0 {
            // A slope above 3 would overshoot: a faster motion takes less time for the rest instead.
            next.length = min(Self.duration, Double(3 * distance / v))
            next.slope = v * Float(next.length) / distance
        }
        return next
    }
}
