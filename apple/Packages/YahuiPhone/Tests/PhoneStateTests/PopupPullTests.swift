import Testing
@testable import PhoneState

// A popup pulled out by the finger that stays down (the tab list from the tab capsule, the pane switcher from
// the pane button): the progress the popup and the dim follow, both ways; the phase; what a release does.

@Suite struct PopupPullTests {
    typealias Pull = PopupPull

    /// A pull down that went through `points` (dy), over `target` at the last one.
    func pulled(_ points: [Double], over target: String? = nil, _ direction: Pull.Direction = .down, reduceMotion: Bool = false) -> Pull {
        var p = Pull(direction, reduceMotion: reduceMotion)
        for (i, dy) in points.enumerated() { p.move(dx: 0, dy: dy, over: i == points.count - 1 ? target : nil) }
        return p
    }

    /// Down from where it came down: nothing in the start region, then the popup follows the finger to fully in front.
    @Test func aPullOpensFollowingTheFinger() {
        var p = Pull(.down)
        p.move(dx: 0, dy: Pull.startRadius, over: nil)
        #expect(p.progress == 0 && p.phase == .closed, "the start region: nothing drawn")
        p.move(dx: 0, dy: Pull.openDistance + 6, over: nil)
        let mid = p.progress
        #expect(p.phase == .open && mid > 0 && mid < 1)
        p.move(dx: 0, dy: Pull.travel - 4, over: nil)
        #expect(p.progress > mid, "further down, further in front")
        p.move(dx: 0, dy: Pull.travel + 200, over: nil)
        #expect(p.progress == 1)
    }

    /// Down, then back up into the start region: the popup gone with the finger (progress 0), and a release
    /// changes nothing but closing it, whatever was under the finger on the way.
    @Test func backIntoTheStartRegionAndReleasedClosesAndChangesNothing() {
        let p = pulled([40, 120, 60, 8], over: nil)
        #expect(p.phase == .closed && p.progress == 0 && p.target == nil)
        #expect(p.release == .close)
        let onRow = pulled([120, 3], over: "t2")
        #expect(onRow.target == nil && onRow.release == .close, "a target under the finger in the start region is not picked")
        // A finger above where it came down (the tab capsule's pull) is in the start region too.
        #expect(pulled([120, -30]).release == .close)
    }

    /// In the same gesture: down, back up, down again: open again, following the finger the same way.
    @Test func downAgainOpensAgain() {
        var p = pulled([120, 5])
        #expect(p.phase == .closed && p.progress == 0)
        p.move(dx: 0, dy: 40, over: nil)
        #expect(p.phase == .open && p.progress == pulled([40]).progress, "the progress is the finger's, not the path's")
        p.move(dx: 0, dy: 150, over: "t3")
        #expect(p.progress == 1 && p.release == .pick("t3"))
    }

    /// Between the start region and the open distance the phase stays what it was: a finger shaking at one
    /// line does not open and close it.
    @Test func thePhaseHasHysteresis() {
        let band = (Pull.startRadius + Pull.openDistance) / 2
        #expect(pulled([band]).phase == .closed, "not yet out")
        #expect(pulled([band, band + 1, band - 1, band]).phase == .closed)
        #expect(pulled([80, band]).phase == .open, "on the way back, still open")
        #expect(pulled([80, band, band - 1, band + 1]).phase == .open)
        #expect(pulled([80, Pull.startRadius]).phase == .closed, "back at the start region: closed")
    }

    /// Letting go on a row, a tile or a recent capsule picks it.
    @Test func aReleaseOnATargetPicksIt() {
        #expect(pulled([30, 90], over: "t2").release == .pick("t2"))
        #expect(pulled([30, 90], over: "+").release == .pick("+"), "the tab list's new tab")
        var s = Pull(.away)
        s.move(dx: -60, dy: 90, over: "recent:switcher:all:m1/w1")
        #expect(s.release == .pick("recent:switcher:all:m1/w1"))
    }

    /// Let go out of the start region with nothing under the finger: each popup stays open (a tap then picks).
    @Test func aReleaseWithNoTargetLeavesEachPopupOpen() {
        #expect(pulled([30, 200], over: nil, .down).release == .stay, "the tab list")
        var s = Pull(.away)
        s.move(dx: -120, dy: 260, over: nil)
        #expect(s.release == .stay, "the pane switcher")
        // A target seen on the way does not stay picked once the finger left it.
        var t = Pull(.down)
        t.move(dx: 0, dy: 90, over: "t2")
        t.move(dx: 0, dy: 300, over: nil)
        #expect(t.release == .stay)
    }

    /// The pane switcher's pull counts the finger's distance in any direction; the tab list's only down.
    @Test func theDirections() {
        var away = Pull(.away)
        away.move(dx: -40, dy: 0, over: nil)
        #expect(away.phase == .open && away.distance == 40)
        away.move(dx: 6, dy: -6, over: nil)
        #expect(away.phase == .closed && away.progress == 0)
        var down = Pull(.down)
        down.move(dx: -40, dy: 0, over: nil)
        #expect(down.phase == .closed && down.progress == 0, "sideways is not down")
        down.move(dx: 0, dy: -80, over: nil)
        #expect(down.distance == 0)
    }

    /// The pane switcher's pull does not count a finger up above the pane button: out to the left on the bar's row
    /// it is open; the same point `startRadius` or more above the button's top edge is the start region (closed,
    /// nothing drawn, a release closes); halfway there the popup has shrunk with the finger; back down it is open
    /// again in the same gesture. The tab list's pull ignores `above`.
    @Test func theSwitchersPullDoesNotCountAboveTheButton() {
        var p = Pull(.away)
        p.move(dx: -60, dy: 0, over: nil)
        let onRow = p.progress
        #expect(p.phase == .open && onRow > 0)
        p.move(dx: -60, dy: -30, above: Pull.startRadius / 2, over: nil)
        #expect(p.phase == .open && p.progress > 0 && p.progress < onRow, "halfway: smaller than on the row")
        p.move(dx: -60, dy: -40, above: Pull.startRadius, over: "recent:switcher:all:m1/w1")
        #expect(p.phase == .closed && p.progress == 0 && p.distance == 0 && p.target == nil)
        #expect(p.release == .close)
        p.move(dx: 0, dy: -60, above: 40, over: nil)
        #expect(p.phase == .closed && p.progress == 0 && p.release == .close, "far above: still closed")
        p.move(dx: -60, dy: 0, over: nil)
        #expect(p.phase == .open && p.progress == onRow, "back down on the row: open again")
        var down = Pull(.down)
        down.move(dx: 0, dy: 80, above: 40, over: nil)
        #expect(down.distance == 80 && down.phase == .open)
    }

    /// Reduce Motion: no progress in between: the popup and the dim are there (1) or not (0), at the same
    /// thresholds; a release does the same.
    @Test func reduceMotionShowsOrHidesAtTheThresholds() {
        for dy in [0.0, Pull.startRadius, Pull.openDistance - 1] {
            #expect(pulled([dy], reduceMotion: true).progress == 0, "\(dy)")
        }
        for dy in [Pull.openDistance, 40, Pull.travel, 300] {
            #expect(pulled([dy], reduceMotion: true).progress == 1, "\(dy)")
        }
        let back = pulled([120, Pull.openDistance - 1], reduceMotion: true)
        #expect(back.progress == 1 && back.phase == .open, "the same hysteresis")
        let start = pulled([120, 4], over: "t2", reduceMotion: true)
        #expect(start.progress == 0 && start.release == .close)
        #expect(pulled([30, 90], over: "t2", reduceMotion: true).release == .pick("t2"))
        #expect(pulled([30, 200], reduceMotion: true).release == .stay)
    }
}
