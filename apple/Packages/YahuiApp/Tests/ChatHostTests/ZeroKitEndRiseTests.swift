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

    /// A rise may start above the content's start (an offset under 0: content shorter than the view), by the same
    /// curve. The reader taking the view leaves the rows only what lies above the start: on from where it is at the
    /// speed it has, to the start and not to the end, not moving the view; nothing is left at or past the start.
    @Test func theReaderLeavesTheRowsWhatLiesAboveTheStart() throws {
        let d = ZeroKitEndRise.duration
        let short = ZeroKitEndRise(from: -60, to: 0).begun(at: 0)
        #expect(short.movesView && short.offset(at: 0) == -60 && short.offset(at: d) == 0 && short.offset(at: d / 2) > -30)
        let t = 0.05, at = short.offset(at: t), v = short.speed(at: t)
        let rest = try #require(short.rowsOnly(at: t))
        #expect(!rest.movesView && abs(rest.offset(at: t) - at) < 0.001 && abs(rest.speed(at: t) - v) < 0.5 && rest.offset(at: t + 1) == 0,
                "on from where it is at its speed: \(rest.offset(at: t)) for \(at), \(rest.speed(at: t)) for \(v)")
        let over = ZeroKitEndRise(from: -40, to: 50).begun(at: 0)
        let o = try #require(over.rowsOnly(at: 0.02))
        let s = samples(o, from: 0.02, to: 0.02 + d)
        #expect(abs(s[0] - over.offset(at: 0.02)) < 0.001 && abs(o.speed(at: 0.02) - over.speed(at: 0.02)) < 0.5, "no jump: \(s)")
        #expect(zip(s, s.dropFirst()).allSatisfy { $0 <= $1 } && s.allSatisfy { $0 <= 0 } && o.offset(at: 1) == 0 && o.ended(at: 0.02 + d), "to the start, not the end: \(s)")
        #expect(over.rowsOnly(at: 0.2) == nil && ZeroKitEndRise(from: 100, to: 190).begun(at: 0).rowsOnly(at: 0.05) == nil, "nothing left at or past the start")
        let waiting = try #require(ZeroKitEndRise(from: -60, to: 0).rowsOnly(at: 3))
        #expect(!waiting.movesView && waiting.offset(at: 50) == -60 && waiting.begun(at: 0).offset(at: d) == 0, "not begun: from its start once stepped")
    }
}
