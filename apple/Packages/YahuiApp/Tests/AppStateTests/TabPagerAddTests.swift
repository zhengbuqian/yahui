import Foundation
import Testing
@testable import AppState

// The new-tab capsule pulled out past the last tab (`TabPagerAdd`): how far it is drawn, when it is armed, what a
// release does; and the finger's way past the last tab that drives it (`TabPagerMotion.pastLast`). Width 400.

@Suite struct TabPagerAddTests {
    /// A swipe that began on the last tab where the runtime offers a new tab, moved through `ways`.
    func pulled(_ ways: [Double], lastTab: Bool = true, canAdd: Bool = true, reduceMotion: Bool = false) -> TabPagerAdd {
        var a = TabPagerAdd(lastTab: lastTab, canAdd: canAdd, reduceMotion: reduceMotion)
        for w in ways { a.move(pastLast: w) }
        return a
    }

    /// Not on the last tab: nothing is drawn, nothing is armed, a release opens nothing (the pager's own edge).
    @Test func notOnTheLastTab() {
        let a = pulled([40, 200], lastTab: false)
        #expect(!a.offered && !a.armed && a.pulled == 0 && a.shown == 0)
        #expect(a.release(cancelled: false) == .none)
    }

    /// The runtime offers no new tab: the same.
    @Test func withoutTheCapability() {
        let a = pulled([40, 200], canAdd: false)
        #expect(!a.offered && !a.armed && a.pulled == 0 && a.shown == 0)
        #expect(a.release(cancelled: false) == .none)
    }

    /// Short of the armed point the capsule follows the finger; a release puts it back and opens nothing.
    @Test func belowTheArmedPoint() {
        let a = pulled([10, 40])
        #expect(a.pulled == 40 && a.shown == 1 && !a.armed)
        #expect(a.release(cancelled: false) == .none)
        #expect(pulled([0]).shown == 0, "at the last tab's own place: not drawn")
    }

    /// At the armed point it is armed; past it the capsule follows with resistance; a release opens a new tab.
    @Test func pastTheArmedPoint() {
        let at = pulled([TabPagerAdd.armAt])
        #expect(at.armed && at.pulled == TabPagerAdd.armAt)
        let far = pulled([TabPagerAdd.armAt, 200])
        #expect(far.armed && far.pulled > TabPagerAdd.armAt && far.pulled < TabPagerAdd.armAt + TabPagerAdd.stretch,
                "resisted: \(far.pulled)")
        #expect(far.release(cancelled: false) == .newTab)
    }

    /// Armed, the finger comes back: still armed just under the point (no flicker), disarmed further back, and a
    /// release there opens nothing.
    @Test func backBeforeTheArmedPointDisarms() {
        let near = pulled([100, TabPagerAdd.armAt - TabPagerAdd.disarmBy + 2])
        #expect(near.armed)
        let back = pulled([100, TabPagerAdd.armAt - TabPagerAdd.disarmBy - 2])
        #expect(!back.armed && back.release(cancelled: false) == .none)
    }

    /// A touch taken away opens nothing, armed or not.
    @Test func aCancelledTouchOpensNothing() {
        #expect(pulled([200]).release(cancelled: true) == .none)
        #expect(pulled([30]).release(cancelled: true) == .none)
    }

    /// Reduce Motion: nothing slides; the capsule is drawn only once armed (it fades in there).
    @Test func reduceMotion() {
        let short = pulled([40], reduceMotion: true)
        #expect(short.pulled == 0 && short.shown == 0 && !short.armed)
        let long = pulled([40, 120], reduceMotion: true)
        #expect(long.pulled == 0 && long.shown == 1 && long.armed)
        #expect(long.release(cancelled: false) == .newTab)
    }

    /// The finger's way past the last tab, from the pager: only on the last tab, only while the finger is down,
    /// with Reduce Motion too (nothing slides, the finger still moves).
    @Test func theWayPastTheLastTab() {
        var m = TabPagerMotion(width: 400)
        m.begin(hasPrevious: true, hasNext: false)
        m.change(-100)
        #expect(m.pastLast == 100)
        m.change(30)
        #expect(m.pastLast == 0, "toward the previous tab: not past the last")
        m.change(-50)
        #expect(m.pastLast == 50)
        let settle = m.end(velocity: -1400)
        #expect(settle == nil, "no next tab: the pager stays")
        #expect(m.pastLast == 0, "lifted")

        var other = TabPagerMotion(width: 400)
        other.begin(hasPrevious: false, hasNext: true)
        other.change(-100)
        #expect(other.pastLast == 0, "a tab with a next one")

        var still = TabPagerMotion(width: 400)
        still.reduceMotion = true
        still.begin(hasPrevious: true, hasNext: false)
        still.change(-120)
        #expect(still.offset == 0 && still.pastLast == 120)
        _ = still.end(velocity: 0)
        #expect(still.pastLast == 0)
    }

    /// A swipe onto the last tab, caught while it settles: the way counts from the last tab's own place, not from
    /// where the finger came down.
    @Test func aCaughtSettleCountsFromTheLastTab() {
        var m = TabPagerMotion(width: 400)
        m.begin(hasPrevious: true, hasNext: true)
        m.change(-300)
        let settle = m.end(velocity: -1400)
        #expect(settle == .next)
        #expect(m.offset == 100, "the last tab's page still to the right")
        m.begin(hasPrevious: true, hasNext: false)
        m.change(-60)
        #expect(m.pastLast == 0, "not yet back at its place")
        m.change(-160)
        #expect(m.pastLast == 60)
    }
}
