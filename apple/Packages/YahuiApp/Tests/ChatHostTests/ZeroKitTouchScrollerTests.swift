import Foundation
import Testing
@testable import ChatHost

@Suite("ZeroKit touch scroller")
struct ZeroKitTouchScrollerTests {
    private static let lam = ZeroKitTouchScroller.decay

    /// Advances from `start` to `end` in frames of `1 / hz` s and returns the position at `end`.
    private func run(_ s: inout ZeroKitTouchScroller, from start: Double, to end: Double, hz: Double) -> Float {
        var t = start
        while t < end - 1e-9 {
            t = min(end, t + 1 / hz)
            s.advance(to: t)
        }
        return s.position
    }

    @Test func contentFollowsTheFingerOneToOneFromTheFirstMovePastTheSlop() {
        var s = ZeroKitTouchScroller(position: 500, maxOffset: 2000, viewportLength: 800)
        // The recogniser reports the pan 12 pt after touch-down: tracking starts there, nothing jumps.
        s.beginTracking(fingerY: 312, now: 0, offset: 500)
        #expect(s.position == 500)
        s.track(fingerY: 300)
        #expect(s.position == 512)
        s.track(fingerY: 412)
        #expect(s.position == 400)
        #expect(s.phase == .tracking)
    }

    @Test func releaseDeceleratesAtTheNormalRateInClosedFormWhateverTheFrameRate() {
        var a = ZeroKitTouchScroller(position: 500, maxOffset: 100_000, viewportLength: 800)
        a.beginTracking(fingerY: 0, now: 0, offset: 500)
        a.release(velocity: 1500, now: 1.0)
        var b = a
        let at60 = run(&a, from: 1.0, to: 1.8, hz: 60)
        let at120 = run(&b, from: 1.0, to: 1.8, hz: 120)
        let expected = 500 + 1500 / Self.lam * (1 - pow(0.998, 800))
        #expect(abs(Double(at60) - expected) < 0.01)
        #expect(abs(Double(at120) - expected) < 0.01)
        #expect(abs(Double(a.velocity(at: 1.1)) - 1500 * pow(0.998, 100)) < 0.01)

        // A fling that reaches the end and springs back: the same position at the same time too.
        var c = ZeroKitTouchScroller(position: 900, maxOffset: 1000, viewportLength: 800)
        c.beginTracking(fingerY: 0, now: 0, offset: 900)
        c.release(velocity: 2500, now: 0)
        var d = c
        let c60 = run(&c, from: 0, to: 0.3, hz: 60)
        let d120 = run(&d, from: 0, to: 0.3, hz: 120)
        #expect(c.phase == .springing && d.phase == .springing)
        #expect(abs(c60 - d120) < 0.01)
    }

    /// A finger that stops a motion holds it on the pixel grid, where the end of a motion rests (the content is put
    /// there at rest): its lift moves nothing. Without a grid it holds where the motion was.
    @Test func aCaughtMotionIsHeldOnThePixelGridAndStaysThereAfterTheLift() {
        var s = ZeroKitTouchScroller(position: 500, maxOffset: 100_000, viewportLength: 800)
        s.beginTracking(fingerY: 0, now: 0, offset: 500)
        s.release(velocity: 3000, now: 0)
        var plain = s
        plain.advance(to: 0.2031)
        let moving = plain.position
        #expect((moving * 3).rounded() / 3 != moving, "the motion is between pixels then: \(moving)")
        let stopped = s.touchDown(now: 0.2031, offset: 0, scale: 3)
        #expect(stopped)
        #expect(s.phase == .held)
        #expect(abs(s.position - moving) <= 1.0 / 6 + 0.0001)
        #expect(s.position == (s.position * 3).rounded() / 3, "on the grid: \(s.position)")
        let held = s.position
        s.liftWithoutTracking(now: 0.5)
        #expect(s.phase == .idle)
        #expect(s.position == held)
        let stoppedPlain = plain.touchDown(now: 0.2031, offset: 0)
        #expect(stoppedPlain)
        #expect(plain.position == moving)
    }

    @Test func aTouchDuringDecelerationStopsItAtOnceAndIsNotATap() {
        var s = ZeroKitTouchScroller(position: 500, maxOffset: 100_000, viewportLength: 800)
        s.beginTracking(fingerY: 0, now: 0, offset: 500)
        s.release(velocity: 3000, now: 0)
        s.advance(to: 0.2)
        let caught = s.position
        let stopped = s.touchDown(now: 0.2, offset: 0)
        #expect(stopped)
        #expect(s.phase == .held)
        s.advance(to: 0.6)
        #expect(s.position == caught)
        s.liftWithoutTracking(now: 0.7)
        #expect(s.phase == .idle)
        #expect(s.position == caught)
        // A touch on content at rest stops nothing: it may be a tap.
        let stoppedAtRest = s.touchDown(now: 1.0, offset: caught)
        #expect(!stoppedAtRest)
    }

    @Test func dragPastAnEndIsResistedAndSpringsBack() {
        var s = ZeroKitTouchScroller(position: 0, maxOffset: 1000, viewportLength: 800)
        s.beginTracking(fingerY: 0, now: 0, offset: 0)
        s.track(fingerY: 100)
        let resisted = 800 * 0.55 * 100 / (800 + 0.55 * 100)
        #expect(abs(Double(s.position) + resisted) < 0.001)
        s.release(velocity: 0, now: 0)
        #expect(s.phase == .springing)
        var t = 0.0
        while s.isMoving && t < 3 {
            t += 1.0 / 120
            s.advance(to: t)
            #expect(s.position <= 0)
        }
        #expect(s.phase == .idle)
        #expect(s.position == 0)

        // Past the end too.
        var e = ZeroKitTouchScroller(position: 1000, maxOffset: 1000, viewportLength: 800)
        e.beginTracking(fingerY: 0, now: 0, offset: 1000)
        e.track(fingerY: -100)
        #expect(abs(Double(e.position) - (1000 + resisted)) < 0.001)
    }

    @Test func aFlingIntoAnEndOvershootsInProportionToItsSpeedAndSettlesThere() {
        func peak(_ v: Float) -> (overshoot: Float, hitSpeed: Double, rest: Float) {
            var s = ZeroKitTouchScroller(position: 900, maxOffset: 1000, viewportLength: 800)
            s.beginTracking(fingerY: 0, now: 0, offset: 900)
            s.release(velocity: v, now: 0)
            let lam = Self.lam
            let left = 1 - 100 * lam / Double(v)
            let hitSpeed = Double(v) * left
            var top: Float = 0
            var t = 0.0
            while s.isActive && t < 4 {
                t += 1.0 / 240
                s.advance(to: t)
                top = max(top, s.position - 1000)
            }
            return (top, hitSpeed, s.position)
        }
        let slow = peak(1200)
        let fast = peak(3000)
        #expect(slow.overshoot > 1 && fast.overshoot > slow.overshoot)
        let ratio = Double(fast.overshoot / slow.overshoot)
        #expect(abs(ratio - fast.hitSpeed / slow.hitSpeed) < 0.05 * ratio)
        #expect(slow.rest == 1000 && fast.rest == 1000)
    }

    /// `scroll(to:)` moves the content by itself: at once at full speed toward the target, slowing to a stop on it
    /// within the duration, the same position at the same time whatever the frame rate. A finger coming down stops it
    /// where it is (not a tap), and it stays there.
    @Test func anAnimatedScrollReachesItsTargetAndATouchStopsIt() {
        var s = ZeroKitTouchScroller(position: 3000, maxOffset: 5000, viewportLength: 800)
        s.scroll(to: 0, from: 3000, now: 1)
        #expect(s.phase == .animating)
        #expect(s.isMoving)
        #expect(s.velocity(at: 1) < -10_000, "full speed at once: \(s.velocity(at: 1))")
        var b = s
        let at60 = run(&s, from: 1, to: 1.2, hz: 60)
        let at120 = run(&b, from: 1, to: 1.2, hz: 120)
        #expect(abs(at60 - at120) < 0.01)
        #expect(at60 > 0 && at60 < 1000, "most of the way after 0.2 s: \(at60)")
        #expect(abs(s.velocity(at: 1.2)) < abs(s.velocity(at: 1)), "slowing")
        let end = run(&s, from: 1.2, to: 1 + ZeroKitTouchScroller.scrollDuration + 0.01, hz: 120)
        #expect(end == 0)
        #expect(s.phase == .idle)

        // Caught on the way: held where it was, on the pixel grid, and it does not move on after the lift.
        var c = ZeroKitTouchScroller(position: 3000, maxOffset: 5000, viewportLength: 800)
        c.scroll(to: 0, from: 3000, now: 1)
        var free = c
        free.advance(to: 1.1)
        let stopped = c.touchDown(now: 1.1, offset: 0, scale: 3)
        #expect(stopped)
        #expect(c.phase == .held)
        #expect(abs(c.position - free.position) <= 1.0 / 6 + 0.0001)
        let held = c.position
        c.advance(to: 1.6)
        c.liftWithoutTracking(now: 1.7)
        c.advance(to: 2)
        #expect(c.phase == .idle)
        #expect(c.position == held)

        // Already there: nothing moves. Past the end: to the end.
        var d = ZeroKitTouchScroller(position: 0, maxOffset: 5000, viewportLength: 800)
        d.scroll(to: 0, from: 0, now: 1)
        #expect(d.phase == .idle && d.position == 0)
        d.scroll(to: 9000, from: 0, now: 1)
        _ = run(&d, from: 1, to: 2, hz: 120)
        #expect(d.position == 5000)
    }

    @Test func contentMovingUnderADecelerationKeepsItsVelocity() {
        var a = ZeroKitTouchScroller(position: 500, maxOffset: 100_000, viewportLength: 800)
        a.beginTracking(fingerY: 0, now: 0, offset: 500)
        a.release(velocity: 1500, now: 0)
        var b = a
        a.advance(to: 0.1)
        b.advance(to: 0.1)
        let before = a.velocity(at: 0.1)
        a.shift(by: 300)
        #expect(a.position == b.position + 300)
        #expect(a.velocity(at: 0.1) == before)
        #expect(a.phase == .decelerating)
        a.advance(to: 0.4)
        b.advance(to: 0.4)
        #expect(abs(a.position - (b.position + 300)) < 0.01)
    }
}
