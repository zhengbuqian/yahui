import Foundation
import Testing
@testable import ChatHost

@Suite("The rise to the end after a send")
struct ZeroKitEndRiseTests {
    /// Samples of the offset every 1/120 s from `t0` to `t1`.
    private func samples(_ r: ZeroKitEndRise, from t0: Double, to t1: Double) -> [Float] {
        stride(from: t0, through: t1, by: 1.0 / 120).map { r.offset(at: $0) }
    }

    /// Not stepped yet it shows its start, whatever the time; begun, it eases from its start to its end in
    /// `duration`, only growing, never past the end, at rest at the end.
    @Test func itBeginsAtItsFirstStepAndEasesOutToTheEnd() {
        let made = ZeroKitEndRise(from: 100, to: 190)
        #expect(made.offset(at: 50) == 100 && !made.ended(at: 1e6), "not begun: at its start")
        let r = made.begun(at: 0)
        #expect(r.begun(at: 20) == r, "begun once")
        let s = samples(r, from: 0, to: ZeroKitEndRise.duration)
        #expect(s.first == 100 && r.offset(at: ZeroKitEndRise.duration) == 190)
        #expect(zip(s, s.dropFirst()).allSatisfy { $0 <= $1 } && s.allSatisfy { $0 <= 190 }, "\(s)")
        #expect(r.offset(at: ZeroKitEndRise.duration / 2) > 145, "an ease-out: past half way at half the time")
        #expect(r.ended(at: ZeroKitEndRise.duration) && !r.ended(at: ZeroKitEndRise.duration - 0.01))
        #expect(r.speed(at: ZeroKitEndRise.duration) == 0)
    }

    /// The end growing during the motion: it goes on from where it is at the speed it has, to the new end, only
    /// growing and never past it; an end where it is ends it; a rise not begun takes the new end.
    @Test func aGrowingEndRetargetsItWithoutAJump() throws {
        let r = ZeroKitEndRise(from: 0, to: 90).begun(at: 0)
        let t = 0.1, at = r.offset(at: t), v = r.speed(at: t)
        let next = try #require(r.retargeted(180, now: t))
        #expect(abs(next.offset(at: t) - at) < 0.001, "no jump")
        #expect(abs(next.speed(at: t) - v) < 0.5, "the same speed: \(next.speed(at: t)) for \(v)")
        let s = samples(next, from: t, to: t + ZeroKitEndRise.duration)
        #expect(zip(s, s.dropFirst()).allSatisfy { $0 <= $1 } && s.allSatisfy { $0 <= 180 } && next.offset(at: t + 1) == 180, "\(s)")
        #expect(next.ended(at: t + ZeroKitEndRise.duration + 1e-6))
        #expect(r.retargeted(at, now: t) == nil, "an end where it is ends it")
        let waiting = ZeroKitEndRise(from: 0, to: 90).retargeted(130, now: 5)
        #expect(waiting?.offset(at: 99) == 0 && waiting?.begun(at: 0).offset(at: ZeroKitEndRise.duration) == 130)
    }

    /// The same motion settles: down from its start to its end in `duration` by the same ease-out, never past it. A
    /// lower end during it goes on at the speed it has; an end back above where it is turns it from there with no jump,
    /// and so does an end below a rise's place.
    @Test func itSettlesTheSameWayAndTurnsWithoutAJump() throws {
        let d = ZeroKitEndRise.duration
        let s = ZeroKitEndRise(from: 190, to: 100).begun(at: 0)
        let x = samples(s, from: 0, to: d)
        #expect(x.first == 190 && s.offset(at: d) == 100 && s.ended(at: d))
        #expect(zip(x, x.dropFirst()).allSatisfy { $0 >= $1 } && x.allSatisfy { $0 >= 100 }, "\(x)")
        #expect(s.offset(at: d / 2) < 145, "an ease-out: past half way at half the time")
        let t = 0.1, at = s.offset(at: t), v = s.speed(at: t)
        let lower = try #require(s.retargeted(80, now: t))
        #expect(abs(lower.offset(at: t) - at) < 0.001 && abs(lower.speed(at: t) - v) < 0.5, "on at its speed: \(lower.speed(at: t)) for \(v)")
        let y = samples(lower, from: t, to: t + d)
        #expect(zip(y, y.dropFirst()).allSatisfy { $0 >= $1 } && y.allSatisfy { $0 >= 80 } && lower.offset(at: t + 1) == 80, "\(y)")
        let back = try #require(s.retargeted(at + 30, now: t))
        let z = samples(back, from: t, to: t + d)
        #expect(abs(back.offset(at: t) - at) < 0.001 && zip(z, z.dropFirst()).allSatisfy { $0 <= $1 } && back.offset(at: t + 1) == at + 30, "turned up from where it is: \(z)")
        let r = ZeroKitEndRise(from: 0, to: 90).begun(at: 0)
        let ra = r.offset(at: t)
        let short = try #require(r.retargeted(ra - 20, now: t))
        #expect(abs(short.offset(at: t) - ra) < 0.001 && short.offset(at: t + 1) == ra - 20, "a rise whose end falls below it settles from where it is")
    }
}
