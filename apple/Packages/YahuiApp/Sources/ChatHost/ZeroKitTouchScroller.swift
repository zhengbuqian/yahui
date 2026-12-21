import Foundation

/// Touch scrolling along one axis, in content offset (0: the start of the content; `maxOffset`: its end).
///
/// - Tracking: the content follows the finger 1:1 from the point where tracking began (the pan recogniser's
///   slop is already behind it, so nothing jumps).
/// - Release: the motion decelerates at the system's normal rate (velocity × 0.998 per millisecond), in closed
///   form: the position at a time is exact whatever the frame rate.
/// - A finger coming down stops the motion at once (`touchDown`); the motion stays where it stopped.
/// - Past an end a drag is resisted (offset = d·c·x / (d + c·x), c = 0.55, d = the viewport's length); a release
///   there springs back, and a fling that reaches an end overshoots in proportion to its speed and springs back.
/// - `shift(by:)` moves the content under a running motion (rows measured or loaded above the reading position)
///   without changing its velocity.
/// - `scroll(to:now:)` moves the content to an offset in `scrollDuration`, fast at first and slowing to a stop there
///   (the status bar's scroll to the top); a finger coming down stops it as it stops a fling.
///
/// The positions are along one axis: the finger's y for a vertical scroller, its x for a sideways one.
public struct ZeroKitTouchScroller: Sendable {
    public enum Phase: Equatable, Sendable {
        /// At rest within the ends.
        case idle
        /// A finger stopped the motion; it stays until the finger moves or lifts.
        case held
        /// Follows the finger.
        case tracking
        case decelerating
        /// Returning to an end.
        case springing
        /// Moving to an offset by itself (`scroll(to:now:)`).
        case animating
    }

    /// The fraction of its velocity a released motion keeps per millisecond.
    public static let decelerationRatePerMs: Double = 0.998
    /// The resistance of a drag past an end.
    public static let rubberBandConstant: Double = 0.55
    /// The angular frequency (1/s) of the critically damped spring that returns the content to an end.
    public static let springOmega: Double = 11
    /// A motion that would still travel less than this (pt) ends where it is.
    public static let restDistance: Double = 0.25
    /// How long `scroll(to:now:)` takes.
    public static let scrollDuration: Double = 0.45
    /// The decay constant of the deceleration (1/s): v(t) = v0·e^(−decay·t).
    public static var decay: Double { -log(decelerationRatePerMs) * 1000 }

    public private(set) var phase: Phase = .idle
    public private(set) var position: Float
    public private(set) var maxOffset: Float
    public private(set) var viewportLength: Float

    // Tracking: the unresisted position and where it and the finger were when tracking began.
    private var raw: Double = 0
    private var rawStart: Double = 0
    private var fingerStart: Double = 0
    // Deceleration and spring: start time, start position or distance from the end, start velocity.
    private var t0: Double = 0
    private var x0: Double = 0
    private var v0: Double = 0
    private var s0: Double = 0
    /// The spring returns to the end (`maxOffset`) when true, else to the start (0).
    private var springToEnd = false
    /// Where `scroll(to:now:)` goes.
    private var target: Double = 0

    public init(position: Float = 0, maxOffset: Float = 0, viewportLength: Float = 1) {
        self.position = position
        self.maxOffset = max(0, maxOffset)
        self.viewportLength = max(1, viewportLength)
    }

    /// The scroller owns the position (a finger is down or a motion runs).
    public var isActive: Bool { phase != .idle }
    public var isMoving: Bool { phase == .decelerating || phase == .springing || phase == .animating }

    /// The content's velocity at `now` (pt/s, positive toward the end).
    public func velocity(at now: Double) -> Float {
        switch phase {
        case .decelerating:
            return Float(v0 * exp(-Self.decay * max(0, now - t0)))
        case .springing:
            let tau = max(0, now - t0), w = Self.springOmega, b = v0 + w * s0
            return Float((b - w * (s0 + b * tau)) * exp(-w * tau))
        case .animating:
            let u = max(0, now - t0) / Self.scrollDuration
            guard u < 1 else { return 0 }
            return Float((target - x0) * 3 * (1 - u) * (1 - u) / Self.scrollDuration)
        default:
            return 0
        }
    }

    public mutating func setExtents(maxOffset: Float, viewportLength: Float) {
        self.maxOffset = max(0, maxOffset)
        self.viewportLength = max(1, viewportLength)
        if phase == .tracking { position = Float(visual(raw)) }
    }

    /// A finger came down. While idle the scroller takes `offset` (the position others last set). A running
    /// motion stops where it is (`held`), within the ends on the pixel grid of `scale` (pixels per point; 0: no
    /// grid), where the end of a motion comes to rest: the content does not move again when the finger lifts.
    /// Returns true then: that touch is not a tap.
    @discardableResult
    public mutating func touchDown(now: Double, offset: Float, scale: Float = 0) -> Bool {
        switch phase {
        case .idle:
            position = offset
            return false
        case .decelerating, .springing, .animating:
            advance(to: now)
            phase = .held
            if scale > 0, position >= 0, position <= maxOffset {
                position = max(0, min(maxOffset, (position * scale).rounded() / scale))
            }
            return true
        case .held, .tracking:
            return false
        }
    }

    /// The finger began to drag at `fingerY` (past the recogniser's slop).
    public mutating func beginTracking(fingerY: Float, now: Double, offset: Float) {
        if phase == .idle { position = offset }
        if isMoving { advance(to: now) }
        raw = rawFromVisual(Double(position))
        rawStart = raw
        fingerStart = Double(fingerY)
        phase = .tracking
    }

    /// The finger is at `fingerY`: the content moves with it (the finger moving down shows earlier content).
    public mutating func track(fingerY: Float) {
        guard phase == .tracking else { return }
        raw = rawStart - (Double(fingerY) - fingerStart)
        position = Float(visual(raw))
    }

    /// The finger lifted while tracking, the content moving at `velocity` (pt/s, positive toward the end).
    public mutating func release(velocity: Float, now: Double) {
        let p = Double(position), v = Double(velocity), m = Double(maxOffset)
        if p < 0 {
            startSpring(toEnd: false, distance: p, velocity: min(v, 0), at: now)
        } else if p > m {
            startSpring(toEnd: true, distance: p - m, velocity: max(v, 0), at: now)
        } else if abs(v) / Self.decay < Self.restDistance {
            phase = .idle
        } else {
            phase = .decelerating
            t0 = now
            x0 = p
            v0 = v
        }
    }

    /// The finger that stopped a motion lifted without dragging: past an end the content springs back.
    public mutating func liftWithoutTracking(now: Double) {
        guard phase == .held else { return }
        release(velocity: 0, now: now)
    }

    /// The content moved by `delta` under the scroller (rows above the reading position changed height): the
    /// position moves with it and a running deceleration keeps its velocity. A spring stays with its end.
    public mutating func shift(by delta: Float) {
        let d = Double(delta)
        switch phase {
        case .tracking:
            rawStart += d
            raw += d
            position = Float(visual(raw))
        case .decelerating:
            x0 += d
            position += delta
        case .held, .idle:
            position += delta
        case .springing:
            break
        case .animating:
            x0 += d
            target += d
            position += delta
        }
    }

    /// Moves the content from `offset` to `to` (within the ends) by itself, starting at `now`: at once at full speed,
    /// slowing to a stop there (an ease-out over `scrollDuration`). Nothing happens when it is there already.
    public mutating func scroll(to destination: Float, from offset: Float, now: Double) {
        let goal = Double(min(max(destination, 0), maxOffset))
        if phase == .idle || phase == .held { position = offset } else if isMoving { advance(to: now) }
        guard abs(Double(position) - goal) >= Self.restDistance else {
            position = Float(goal)
            phase = .idle
            return
        }
        phase = .animating
        t0 = now
        x0 = Double(position)
        target = goal
    }

    /// Ends whatever runs, within the ends.
    public mutating func stop() {
        phase = .idle
        position = min(max(position, 0), maxOffset)
    }

    /// Moves a running motion to time `now`. Returns true while it still moves.
    @discardableResult
    public mutating func advance(to now: Double) -> Bool {
        switch phase {
        case .decelerating:
            let lam = Self.decay, m = Double(maxOffset)
            let tau = max(0, now - t0)
            let x = x0 + v0 / lam * (1 - exp(-lam * tau))
            if x < 0 || x > m {
                let toEnd = x > m
                let edge = toEnd ? m : 0
                if x0 < 0 || x0 > m {
                    // Started past an end (the end moved): spring from where it is now.
                    startSpring(toEnd: toEnd, distance: x - edge, velocity: v0 * exp(-lam * tau), at: now)
                } else {
                    // e^(−λ·t) when the motion reached the end; the spring starts then, not at this frame.
                    let left = 1 - (edge - x0) * lam / v0
                    let tHit = left > 0 ? min(tau, -log(left) / lam) : tau
                    startSpring(toEnd: toEnd, distance: 0, velocity: v0 * exp(-lam * tHit), at: t0 + tHit)
                }
                return advance(to: now)
            }
            if abs(v0 * exp(-lam * tau)) / lam < Self.restDistance {
                position = Float(min(max(x0 + v0 / lam, 0), m))
                phase = .idle
                return false
            }
            position = Float(x)
            return true
        case .springing:
            let tau = max(0, now - t0), w = Self.springOmega, b = v0 + w * s0
            let s = (s0 + b * tau) * exp(-w * tau)
            let ds = (b - w * (s0 + b * tau)) * exp(-w * tau)
            let edge = springToEnd ? Double(maxOffset) : 0
            if abs(s) < Self.restDistance && abs(ds) < 8 {
                position = Float(edge)
                phase = .idle
                return false
            }
            position = Float(edge + s)
            return true
        case .animating:
            let u = max(0, now - t0) / Self.scrollDuration
            if u >= 1 {
                position = Float(target)
                phase = .idle
                return false
            }
            let e = 1 - (1 - u) * (1 - u) * (1 - u)
            position = Float(x0 + (target - x0) * e)
            return true
        case .idle, .held, .tracking:
            return false
        }
    }

    private mutating func startSpring(toEnd: Bool, distance: Double, velocity: Double, at time: Double) {
        phase = .springing
        springToEnd = toEnd
        s0 = distance
        v0 = velocity
        t0 = time
        position = Float((toEnd ? Double(maxOffset) : 0) + distance)
    }

    // MARK: - Rubber band

    /// How far past an end a drag of `x` past it shows the content.
    public static func rubberBand(_ x: Double, viewportLength d: Double) -> Double {
        let c = rubberBandConstant
        return d * c * x / (d + c * x)
    }

    private func visual(_ r: Double) -> Double {
        let m = Double(maxOffset), d = Double(viewportLength)
        if r < 0 { return -Self.rubberBand(-r, viewportLength: d) }
        if r > m { return m + Self.rubberBand(r - m, viewportLength: d) }
        return r
    }

    private func rawFromVisual(_ p: Double) -> Double {
        let m = Double(maxOffset), d = Double(viewportLength), c = Self.rubberBandConstant
        func unband(_ y: Double) -> Double {
            let y = min(y, d * 0.999)
            return d * y / (c * (d - y))
        }
        if p < 0 { return -unband(-p) }
        if p > m { return m + unband(p - m) }
        return p
    }
}
