import Foundation
import Testing
@testable import AppState

// A held gap keeps the tab's arrangement: side by side or stacked, folded or not, as decided at rest, so the gap
// held stays drawn and its drag ends; the release decides it again from the released ratio and sends the ratio
// once. A held gap whose view goes away is dropped: nothing is sent.

@Suite("A held gap keeps the arrangement") @MainActor
struct RatioDragHoldTests {
    /// Two panes side by side at 1/2; 8 × 16 pt cells and the Mac's threshold (20 columns): in 1000 pt a
    /// side under about 0.17 of the width is too narrow and the split is drawn stacked.
    let two: LayoutTree = .split(.horizontal, ratio: 0.5, first: .pane("a"), second: .pane("b"))

    func rig() -> (RatioDrag, LayoutRest, ManualClock) {
        let clock = ManualClock()
        let rest = LayoutRest(schedule: clock.schedule)
        let d = RatioDrag(rest: rest) { _ in .done(resultJSON: nil) }
        return (d, rest, clock)
    }

    /// The fit as the grid decides it, the ratio drawn being `d`'s.
    func decide(_ d: RatioDrag, previous: PaneFit?) -> PaneFit {
        PaneFit.fit(two, width: 1000, height: 600, gap: 8, line: 40, inset: 6, cellWidth: 8, cellHeight: 16,
                    threshold: .mac, focused: "a", previous: previous) { path, r in d.ratio(tabId: "t1", path: path, catalog: r) }
    }

    /// The grid's frame: the fit drawn, kept for the next one (`WindowState.paneFits`).
    func frame(_ d: RatioDrag, _ kept: inout PaneFit?) -> PaneFit {
        let k = kept
        let f = d.fit(tabId: "t1") { decide(d, previous: k) }
        kept = f
        return f
    }

    @Test func aHeldGapKeepsTheArrangementUntilTheRelease() async {
        let (d, _, clock) = rig()
        var kept: PaneFit?
        #expect(frame(d, &kept) == .none, "side by side at rest")
        // The drag goes where the split would be drawn stacked: it stays side by side while held.
        for r in [0.3, 0.2, 0.15, 0.12] {
            d.preview(tabId: "t1", path: [], ratio: r)
            #expect(frame(d, &kept) == .none, "held at \(r): the arrangement stays")
        }
        #expect(decide(d, previous: PaneFit.none) == PaneFit(stacked: [[]]), "0.12 alone is stacked")
        d.ended(tabId: "t1", path: [], ratio: 0.12, catalog: 0.5)
        #expect(frame(d, &kept) == PaneFit(stacked: [[]]), "released: decided again from the released ratio")
        clock.advance()
        await settle { d.sent == 1 }
        #expect(d.sent == 1, "the ratio sent once")
        clock.advance(.seconds(3))
        for _ in 0..<30 { await Task.yield() }
        #expect(d.sent == 1)
    }

    /// A tab just shown (the grid drew it at rest once, nothing else was recorded for it): its first held gap
    /// keeps the arrangement too, so the drag is not dropped when the ratio held would fold or stack a side.
    @Test func aTabJustShownKeepsTheArrangementOnItsFirstHold() {
        let (d, _, _) = rig()
        #expect(d.fit(tabId: "t1") { decide(d, previous: nil) } == .none, "side by side at rest")
        d.preview(tabId: "t1", path: [], ratio: 0.12)
        #expect(d.fit(tabId: "t1") { decide(d, previous: nil) } == .none, "held at 0.12: the arrangement stays")
    }

    /// Another tab's held gap does not keep this tab's arrangement.
    @Test func onlyTheTabWhoseGapIsHeldKeepsIt() {
        let (d, _, _) = rig()
        d.preview(tabId: "t2", path: [], ratio: 0.12)
        #expect(!d.holds(tabId: "t1") && d.holds(tabId: "t2"))
        #expect(d.fit(tabId: "t1") { PaneFit(stacked: [[]]) } == PaneFit(stacked: [[]]))
    }

    /// The held gap's view goes away before the release: the preview is dropped, nothing is sent.
    @Test func aHeldGapWhoseViewGoesAwaySendsNothing() async {
        let (d, rest, clock) = rig()
        d.preview(tabId: "t1", path: [], ratio: 0.3)
        d.abandon(tabId: "t1", path: [.first])
        #expect(d.preview != nil, "another gap's view: still held")
        d.abandon(tabId: "t1", path: [])
        #expect(d.preview == nil && !d.holds(tabId: "t1"))
        #expect(d.ratio(tabId: "t1", path: [], catalog: 0.5) == 0.5, "the catalog's ratio drawn")
        clock.advance(.seconds(3))
        for _ in 0..<30 { await Task.yield() }
        #expect(d.sent == 0 && rest.atRest && rest.waitingReports == 0)
    }

    /// Once released, the gap's view going away (the split now drawn stacked) changes nothing: the ratio goes.
    @Test func aReleasedGapWhoseViewGoesAwayStillSends() async {
        let (d, _, clock) = rig()
        d.preview(tabId: "t1", path: [], ratio: 0.12)
        d.ended(tabId: "t1", path: [], ratio: 0.12, catalog: 0.5)
        d.abandon(tabId: "t1", path: [])
        #expect(d.preview?.ratio == 0.12)
        clock.advance()
        await settle { d.sent == 1 }
        #expect(d.sent == 1)
    }
}
