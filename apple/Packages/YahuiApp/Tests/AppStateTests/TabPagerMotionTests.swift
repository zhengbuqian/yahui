import Foundation
import Testing
@testable import AppState

// The tab pager's motion (drag the tab capsule): the tab changes on release, the pages rebased on it where
// they are on screen, so a swipe during the settle moves on from the new tab. Width 400, tabs 0…4.

@Suite struct TabPagerMotionTests {
    let w = 400.0

    /// A pager over five tabs: the shown one, and the changes the motion asks for.
    struct Pager {
        var m: TabPagerMotion
        var shown = 0
        let count = 5
        init(width: Double) { m = TabPagerMotion(width: width) }

        mutating func touch() { m.begin(hasPrevious: shown > 0, hasNext: shown < count - 1) }
        mutating func apply(_ s: TabSwipe.Settle?) {
            if s == .next { shown += 1 } else if s == .previous { shown -= 1 }
        }
        mutating func release(_ v: Double) { apply(m.end(velocity: v)) }
        /// A short fast swipe toward the next tab (or the previous one).
        mutating func flick(next: Bool = true) {
            touch()
            m.change(next ? -60 : 60)
            release(next ? -1400 : 1400)
        }
        /// `n` frames of the settle, 1/60 s each; true once at rest.
        @discardableResult mutating func frames(_ n: Int) -> Bool {
            for _ in 0..<n {
                if m.step(dt: 1.0 / 60) { return true }
            }
            return !m.moving
        }
        mutating func settle() { _ = frames(600) }
    }

    @Test func aFlickChangesTabOnReleaseWithoutAJump() {
        var p = Pager(width: w)
        p.touch()
        p.m.change(-60)
        // The next page's place on screen: one page right of the pages' offset.
        let nextPage = w + p.m.offset
        p.release(-1400)
        #expect(p.shown == 1 && p.m.commits == 1, "the tab changes on release")
        #expect(abs(p.m.offset - nextPage) < 0.001, "the page that came in stays where it was: \(p.m.offset)")
        #expect(p.m.settling && p.m.moving)
        p.settle()
        #expect(p.m.offset == 0 && !p.m.moving && !p.m.settling && p.m.commits == 1)
    }

    /// Fast swipes, one after another: each moves on one tab, without waiting for the settle.
    @Test func swipesDuringTheSettleMoveOnFromTheNewTab() {
        var p = Pager(width: w)
        for i in 0..<3 {
            if i > 0 { p.frames(3) }
            p.flick()
            // One page per swipe: the shown one never more than a page away.
            #expect(abs(p.m.offset) <= w, "flick \(i + 1): \(p.m.offset)")
        }
        p.settle()
        #expect(p.shown == 3, "three swipes, three tabs: \(p.shown)")
        #expect(p.m.commits == 3 && p.m.catches == 2)
        #expect(p.m.offset == 0 && !p.m.moving)
    }

    /// A touch during the settle that drags back: the tab it came from.
    @Test func caughtAndDraggedBackReturns() {
        var p = Pager(width: w)
        p.flick()
        p.frames(4)
        p.touch()
        p.m.change(300)
        p.release(200)
        p.settle()
        #expect(p.shown == 0 && p.m.commits == 2 && p.m.catches == 1)
    }

    @Test func shortSlowDragStays() {
        var p = Pager(width: w)
        p.touch()
        p.m.change(-120)
        p.release(-50)
        #expect(p.shown == 0 && p.m.commits == 0)
        p.settle()
        #expect(p.m.offset == 0 && !p.m.moving)
    }

    /// Toward a side without a tab: rubber band, no change; at the last tab, swipes stop there.
    @Test func edgesRubberBand() {
        var p = Pager(width: w)
        p.touch()
        p.m.change(200)
        #expect(p.m.offset > 0 && p.m.offset < 200, "resisted: \(p.m.offset)")
        p.release(1400)
        p.settle()
        #expect(p.shown == 0 && p.m.commits == 0)
        for _ in 0..<6 { p.flick(); p.frames(2) }
        p.settle()
        #expect(p.shown == 4 && p.m.commits == 4, "the last tab: \(p.shown)")
    }

    /// Reduce Motion: nothing slides; a release that changes tab changes it at once.
    @Test func reduceMotion() {
        var p = Pager(width: w)
        p.m.reduceMotion = true
        p.touch()
        p.m.change(-300)
        #expect(p.m.offset == 0)
        p.release(-100)
        #expect(p.shown == 1 && p.m.commits == 1 && p.m.offset == 0 && !p.m.moving && !p.m.settling)
    }
}

// The pages the pager keeps (`TabPagerPages`): the shown tab's and two on each side, keyed by tab, loaded at rest
// when shown or a direct neighbour, kept loaded while in the range. Tabs A…E, driven by the motion above.

@Suite struct TabPagerPagesTests {
    let tabs = ["A", "B", "C", "D", "E"]

    /// The pager over `tabs` and the pages it draws after each step, as the pane screen draws them.
    struct Screen {
        var pager = TabPagerMotionTests.Pager(width: 400)
        var pages = TabPagerPages()
        let tabs: [String]
        private(set) var drawn: [TabPagerPages.Page] = []

        init(_ tabs: [String]) {
            self.tabs = tabs
            draw()
        }

        var shown: String { tabs[pager.shown] }
        mutating func draw() {
            drawn = pages.pages(current: shown, in: tabs, atRest: !pager.m.moving)
            pages.drew(drawn)
        }
        func page(_ tab: String) -> TabPagerPages.Page? { drawn.first { $0.tabId == tab } }
        /// A fast swipe, drawn; `settled`: then drawn again at rest; else the next swipe catches the settle.
        mutating func swipe(next: Bool, settled: Bool) {
            pager.flick(next: next)
            draw()
            if settled { pager.settle() } else { pager.frames(3) }
            draw()
        }
    }

    func slots(_ current: String?, _ tabs: [String]) -> [String] {
        TabPagerPages.slots(current: current, in: tabs).map { "\($0.tabId):\($0.slot)" }
    }

    /// A → B → C → B → A, each swipe settled: A keeps its page, loaded, all the way (two away at C).
    @Test func backAndForthKeepsThePageLoaded() {
        var s = Screen(tabs)
        #expect(s.page("A")?.loaded == true && s.page("B")?.loaded == true)
        for (next, to, slot) in [(true, "B", -1), (true, "C", -2), (false, "B", -1), (false, "A", 0)] {
            s.swipe(next: next, settled: true)
            #expect(s.shown == to)
            #expect(s.page("A") == TabPagerPages.Page(tabId: "A", slot: slot, loaded: true), "at \(to): \(s.drawn)")
        }
    }

    /// The same, each swipe starting before the last one settled: A is never dropped and never back to the
    /// placeholder, also while the pager still moves; the tab passed by on the way (C) loads nothing.
    @Test func quickSwipesKeepThePageLoaded() {
        var s = Screen(tabs)
        for (next, to, slot) in [(true, "B", -1), (true, "C", -2), (false, "B", -1), (false, "A", 0)] {
            s.pager.flick(next: next)
            s.draw()
            #expect(s.shown == to && s.pager.m.moving)
            #expect(s.page("A") == TabPagerPages.Page(tabId: "A", slot: slot, loaded: true), "at \(to), moving: \(s.drawn)")
            #expect(s.page("C")?.loaded == false, "C only passed by")
            s.pager.frames(3)
        }
        s.pager.settle()
        s.draw()
        #expect(s.page("A")?.loaded == true && s.page("B")?.loaded == true, "at rest on A")
        #expect(s.page("C")?.loaded == false, "two away: still nothing loaded")
    }

    /// Two on each side, fewer at the list's ends and in a short list; none for a tab not in it.
    @Test func edgesAndShortLists() {
        #expect(slots("A", tabs) == ["A:0", "B:1", "C:2"])
        #expect(slots("B", tabs) == ["A:-1", "B:0", "C:1", "D:2"])
        #expect(slots("C", tabs) == ["A:-2", "B:-1", "C:0", "D:1", "E:2"])
        #expect(slots("E", tabs) == ["C:-2", "D:-1", "E:0"])
        #expect(slots("x", ["x", "y"]) == ["x:0", "y:1"])
        #expect(slots("y", ["x", "y", "z"]) == ["x:-1", "y:0", "z:1"])
        #expect(slots("x", ["x"]) == ["x:0"])
        #expect(slots("gone", tabs).isEmpty && slots(nil, tabs).isEmpty)
        #expect(slots("A", tabs + ["F", "G"]).count == 3, "a longer list: still two on each side")
    }

    /// At rest the shown tab and its direct neighbours load; a tab two away does not (nothing is opened for it),
    /// and keeps what it loaded when it was nearer.
    @Test func twoAwayLoadsNothingButKeepsWhatItHas() {
        var s = Screen(tabs)
        #expect(s.page("C") == TabPagerPages.Page(tabId: "C", slot: 2, loaded: false))
        s.swipe(next: true, settled: true)
        s.swipe(next: true, settled: true)
        #expect(s.shown == "C" && s.drawn.allSatisfy { $0.loaded == (abs($0.slot) <= 1 || $0.tabId == "A") }, "\(s.drawn)")
        #expect(s.page("E")?.loaded == false)
    }

    /// A tab that leaves the five is dropped, loaded state and all; back in range it is a fresh page, loaded
    /// again only at rest as a direct neighbour.
    @Test func aTabLeavingTheRangeComesBackFresh() {
        var s = Screen(tabs)
        for _ in 0..<3 { s.swipe(next: true, settled: true) }
        #expect(s.shown == "D" && s.page("A") == nil && !s.pages.loaded.contains("A"), "three away: dropped")
        s.swipe(next: false, settled: true)
        #expect(s.page("A") == TabPagerPages.Page(tabId: "A", slot: -2, loaded: false), "back two away: a fresh page")
        s.swipe(next: false, settled: false)
        #expect(s.page("A")?.loaded == false, "a neighbour while the pager moves: not yet")
        s.pager.settle()
        s.draw()
        #expect(s.page("A")?.loaded == true, "at rest beside the shown tab: loaded")
    }
}
