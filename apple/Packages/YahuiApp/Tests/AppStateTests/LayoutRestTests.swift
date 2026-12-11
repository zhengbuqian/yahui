import Foundation
import Testing
@testable import AppState

/// A clock the tests move by hand: what `LayoutRest` schedules runs only in `advance`, in time order.
@MainActor final class ManualClock {
    private var now: Duration = .zero
    private var due: [(at: Duration, n: Int, body: @MainActor () -> Void)] = []
    private var count = 0

    var schedule: LayoutRest.Schedule {
        { delay, body in
            self.count += 1
            self.due.append((self.now + delay, self.count, body))
        }
    }

    /// Runs what is due within `d` from now (and what that schedules within it).
    func advance(_ d: Duration = .zero) {
        let end = now + d
        while let i = due.indices.filter({ due[$0].at <= end }).min(by: { (due[$0].at, due[$0].n) < (due[$1].at, due[$1].n) }) {
            let item = due.remove(at: i)
            now = max(now, item.at)
            item.body()
        }
        now = end
    }
}

@Suite("The layout at rest") @MainActor
struct LayoutRestTests {
    final class Owner {}
    @MainActor final class Button { var down = true }

    @Test func atRestAReportRunsOnTheNextTurn() {
        let clock = ManualClock()
        let rest = LayoutRest(schedule: clock.schedule)
        let owner = Owner()
        var ran = 0
        rest.report(owner) { ran += 1 }
        #expect(ran == 0, "not inside the layout pass that asked")
        clock.advance()
        #expect(ran == 1)
        clock.advance(.seconds(1))
        #expect(ran == 1, "once")
    }

    /// A hold taken later in the same turn (the motion seen after the size in one layout pass) still counts.
    @Test func aHoldTakenInTheSameTurnCounts() {
        let clock = ManualClock()
        let rest = LayoutRest(schedule: clock.schedule)
        let owner = Owner()
        var ran = 0
        rest.report(owner) { ran += 1 }
        let h = rest.hold()
        clock.advance()
        #expect(ran == 0)
        h.release()
        clock.advance()
        #expect(ran == 1)
    }

    /// Holds nest and overlap: an open one, a timed one, another open one; the reports run once, after the last.
    @Test func holdsNestAndOverlap() {
        let clock = ManualClock()
        let rest = LayoutRest(schedule: clock.schedule)
        let owner = Owner()
        var ran = 0
        let a = rest.hold()
        rest.hold(.plates, for: .milliseconds(300))
        let b = rest.hold()
        rest.report(owner) { ran += 1 }
        a.release()
        clock.advance(.milliseconds(100))
        #expect(ran == 0 && !rest.atRest)
        clock.advance(.milliseconds(300))
        #expect(ran == 0 && rest.holdCount == 1, "the timed hold ended; b still holds")
        b.release()
        #expect(rest.atRest)
        clock.advance()
        #expect(ran == 1)
    }

    /// The newest report of an owner replaces the one waiting: one report after the motion, with the last size.
    @Test func oneReportPerOwnerAfterTheLastRelease() {
        let clock = ManualClock()
        let rest = LayoutRest(schedule: clock.schedule)
        let a = Owner(), b = Owner()
        var sent: [String] = []
        let h = rest.hold()
        for w in [100, 120, 140] { rest.report(a) { sent.append("a\(w)") } }
        rest.report(b) { sent.append("b") }
        rest.report(a) { sent.append("a160") }
        clock.advance(.seconds(1))
        #expect(sent.isEmpty, "nothing while held")
        h.release()
        clock.advance()
        #expect(sent == ["a160", "b"], "each owner once, in the order they first asked")
        #expect(rest.waitingReports == 0)
    }

    /// A timed hold renews while its condition holds (a pointer button still down) and ends with it.
    @Test func aTimedHoldRenewsWhileItsConditionHolds() {
        let clock = ManualClock()
        let rest = LayoutRest(schedule: clock.schedule)
        let owner = Owner()
        let button = Button()
        var ran = 0
        rest.hold(.paneArea, for: .milliseconds(120), while: { button.down })
        rest.report(owner) { ran += 1 }
        clock.advance(.seconds(2))
        #expect(ran == 0 && !rest.atRest, "held while the button is down")
        button.down = false
        clock.advance(.milliseconds(120))
        #expect(rest.atRest && ran == 1, "it ends at its next check with the button up")
    }

    /// A motion held on every frame (a size measured during a resize) is one hold, ending `duration`
    /// after the last frame.
    @Test func framesHoldUntilTheyStop() {
        let clock = ManualClock()
        let rest = LayoutRest(schedule: clock.schedule)
        let owner = Owner()
        var ran = 0
        for _ in 0..<10 {
            rest.hold(.paneArea, for: LayoutRest.settle)
            rest.report(owner) { ran += 1 }
            #expect(rest.holdCount == 1)
            clock.advance(.milliseconds(16))
        }
        #expect(ran == 0)
        clock.advance(LayoutRest.settle - .milliseconds(17))
        #expect(ran == 0, "the time runs from the last frame")
        clock.advance(.milliseconds(1))
        #expect(ran == 1 && rest.atRest)
    }

    /// Different motions overlap as separate holds.
    @Test func differentMotionsAreSeparateHolds() {
        let clock = ManualClock()
        let rest = LayoutRest(schedule: clock.schedule)
        rest.hold(.plates, for: .milliseconds(500))
        rest.hold(.keyboard, for: .milliseconds(250))
        #expect(rest.holdCount == 2)
        clock.advance(.milliseconds(250))
        #expect(rest.holdCount == 1)
        clock.advance(.milliseconds(250))
        #expect(rest.atRest)
    }

    /// Release is once: a second release (a cancel after the end) does not end another motion's hold.
    @Test func releaseIsOnce() {
        let clock = ManualClock()
        let rest = LayoutRest(schedule: clock.schedule)
        let a = rest.hold()
        let b = rest.hold()
        a.release()
        a.release()
        #expect(!rest.atRest && rest.holdCount == 1)
        b.release()
        #expect(rest.atRest)
    }

    /// A hold cannot outlive what keeps it: dropped (the view or the object running the motion went
    /// away), it is released.
    @Test func aDroppedHoldIsReleased() {
        let clock = ManualClock()
        let rest = LayoutRest(schedule: clock.schedule)
        let owner = Owner()
        var ran = 0
        var h: LayoutHold? = rest.hold()
        rest.report(owner) { ran += 1 }
        #expect(h != nil && !rest.atRest)
        h = nil
        #expect(rest.atRest)
        clock.advance()
        #expect(ran == 1)
    }

    /// A cancelled motion releases its hold: `held` keeps one while on and lets it go when off.
    @Test func heldFollowsTheMotion() {
        let clock = ManualClock()
        let rest = LayoutRest(schedule: clock.schedule)
        var h = rest.held(nil, while: true)
        let first = h
        h = rest.held(h, while: true)
        #expect(h === first && rest.holdCount == 1, "one hold for one motion")
        h = rest.held(h, while: false)
        #expect(h == nil && rest.atRest)
        #expect(rest.held(nil, while: false) == nil && rest.atRest)
    }

    /// A report whose owner closed is dropped (`cancel`); one whose owner went away never runs.
    @Test func cancelledAndOrphanedReportsDoNotRun() {
        let clock = ManualClock()
        let rest = LayoutRest(schedule: clock.schedule)
        let kept = Owner()
        var gone: Owner? = Owner()
        var sent: [String] = []
        let h = rest.hold()
        rest.report(kept) { sent.append("kept") }
        rest.report(gone!) { sent.append("gone") }
        rest.cancel(kept)
        gone = nil
        h.release()
        clock.advance()
        #expect(sent.isEmpty)
    }

    /// Reduce Motion: nothing animates, so a zero-length hold holds nothing and the size goes at once.
    @Test func aZeroLengthHoldHoldsNothing() {
        let clock = ManualClock()
        let rest = LayoutRest(schedule: clock.schedule)
        let owner = Owner()
        var ran = 0
        rest.hold(.plates, for: .zero)
        #expect(rest.atRest)
        rest.report(owner) { ran += 1 }
        clock.advance()
        #expect(ran == 1)
    }

    /// The flush checks again: a hold taken between the release and the next turn keeps the reports waiting.
    @Test func aHoldBeforeTheFlushKeepsThemWaiting() {
        let clock = ManualClock()
        let rest = LayoutRest(schedule: clock.schedule)
        let owner = Owner()
        var ran = 0
        let a = rest.hold()
        rest.report(owner) { ran += 1 }
        a.release()
        let b = rest.hold()
        clock.advance()
        #expect(ran == 0 && rest.waitingReports == 1)
        b.release()
        clock.advance()
        #expect(ran == 1)
    }
}
