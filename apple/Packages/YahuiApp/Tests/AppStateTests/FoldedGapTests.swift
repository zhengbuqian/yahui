import Foundation
import Testing
@testable import AppState

// A drag folds the side it shrinks, never the side it grows, also when the focused pane is on the side that
// shrinks: the focus then goes to the side that grows. A side folded by the fit has a gap between its header
// and the other side that takes a double-click: the two parts beside it get half each.

@Suite("A drag folds the side it shrinks; a folded side comes back by a double-click") @MainActor
struct FoldedGapTests {
    /// `a | (b / c)`: two panes side by side, the right one split down; 8 × 16 pt cells, the Mac's threshold, 1000 × 600 pt.
    func tree(_ r: Double) -> LayoutTree {
        .split(.horizontal, ratio: 0.5, first: .pane("a"), second: .split(.vertical, ratio: r, first: .pane("b"), second: .pane("c")))
    }

    func fit(_ tree: LayoutTree, focused: String?, recent: [String] = [], height: Double = 600, previous: PaneFit? = nil) -> PaneFit {
        PaneFit.fit(tree, width: 1000, height: height, gap: 8, line: 40, inset: 6, cellWidth: 8, cellHeight: 16,
                    threshold: .mac, focused: focused, recent: recent, previous: previous)
    }

    func plates(_ tree: LayoutTree, _ f: PaneFit, height: Double = 600) -> [PaneGeometry.Plate] {
        PaneGeometry.layout(tree, width: 1000, height: height, gap: 8, folded: f.folded, line: 40, stacked: f.stacked).panes
    }

    /// The focus after the column's gap goes from `from` to `to`, and the fit drawn with it.
    func release(_ make: (Double) -> LayoutTree, path: [SplitStep], from: Double, to: Double, focused: String,
                 recent: [String] = []) -> (focus: String?, fit: PaneFit) {
        let before = fit(make(from), focused: focused, recent: recent)
        let focus = PaneFit.focusAfterDrag(make(to), path: path, from: from, to: to, focused: focused, recent: recent, before: before) {
            fit(make(to), focused: $0, recent: recent, previous: before)
        }
        return (focus, fit(make(to), focused: focus, recent: recent, previous: before))
    }

    @Test func toTheBottomTheBottomFoldsAndTheTopGetsTheFocus() {
        // The fit alone keeps the focused pane open: c (10 %) is drawn and b, the side that grew, folds.
        #expect(fit(tree(0.9), focused: "c").folded == ["b"])
        let r = release(tree, path: [.second], from: 0.5, to: 0.9, focused: "c")
        #expect(r.focus == "b")
        #expect(r.fit.folded == ["c"])
    }

    @Test func toTheTopTheTopFoldsWhereverTheFocusWas() {
        let fromTop = release(tree, path: [.second], from: 0.5, to: 0.1, focused: "b")
        #expect(fromTop.focus == "c")
        #expect(fromTop.fit.folded == ["b"])
        let fromBottom = release(tree, path: [.second], from: 0.5, to: 0.1, focused: "c")
        #expect(fromBottom.focus == "c")
        #expect(fromBottom.fit.folded == ["b"])
    }

    @Test func aFocusOutsideTheSplitOrNoFoldKeepsTheFocus() {
        let outside = release(tree, path: [.second], from: 0.5, to: 0.9, focused: "a")
        #expect(outside.focus == "a")
        #expect(outside.fit.folded == ["c"])
        let third = release(tree, path: [.second], from: 0.5, to: 0.333, focused: "b")
        #expect(third.focus == "b")
        #expect(third.fit == .none)
    }

    /// The side that grows holds two panes: the one used most recently gets the focus.
    @Test func theFocusGoesToTheMostRecentlyUsedPaneOfTheSideThatGrows() {
        let column = { (r: Double) -> LayoutTree in
            .split(.vertical, ratio: r, first: .split(.horizontal, ratio: 0.5, first: .pane("b1"), second: .pane("b2")), second: .pane("c"))
        }
        let r = release(column, path: [], from: 0.5, to: 0.9, focused: "c", recent: ["c", "b2", "b1"])
        #expect(r.focus == "b2")
        #expect(r.fit.folded == ["c"])
    }

    @Test func aFoldedSideHasAGapToItsNeighbour() {
        // c folded below b: the gap is between b's plate and c's header line, across the column.
        let low = PaneFit(folded: ["c"])
        let p = Dictionary(uniqueKeysWithValues: plates(tree(0.9), low).map { ($0.id, $0.rect) })
        let gaps = PaneGeometry.foldedGaps(tree(0.9), plates: plates(tree(0.9), low), folded: low.folded)
        #expect(gaps.map(\.path) == [[.second]])
        #expect(gaps[0].fixed && gaps[0].axis == .vertical)
        #expect(gaps[0].rect == PaneGeometry.Rect(x: p["b"]!.x, y: p["b"]!.maxY, width: p["b"]!.width, height: p["c"]!.y - p["b"]!.maxY))
        #expect(gaps[0].rect.height == 8)
        // b folded above c.
        let high = PaneFit(folded: ["b"])
        let q = Dictionary(uniqueKeysWithValues: plates(tree(0.1), high).map { ($0.id, $0.rect) })
        let top = PaneGeometry.foldedGaps(tree(0.1), plates: plates(tree(0.1), high), folded: high.folded)
        #expect(top.map(\.path) == [[.second]])
        #expect(top[0].rect.y == q["b"]!.maxY && top[0].rect.maxY == q["c"]!.y)
        // Folded by hand (a flick), or a pane shown alone: no gap.
        #expect(PaneGeometry.foldedGaps(tree(0.9), plates: plates(tree(0.9), low), folded: low.folded, pinned: ["c"]).isEmpty)
        #expect(PaneGeometry.foldedGaps(tree(0.9), plates: [PaneGeometry.Plate(id: "b", rect: p["b"]!)], folded: low.folded).isEmpty)
        // Nothing folded: none (the gaps are `layout`'s).
        #expect(PaneGeometry.foldedGaps(tree(0.5), plates: plates(tree(0.5), .none), folded: []).isEmpty)
    }

    /// The double-click sets the half the gap's double-click gives with nothing folded, inside the runtime's
    /// ratios, and both panes open again.
    @Test func aDoubleClickOpensBothAtHalfEach() {
        let folded = release(tree, path: [.second], from: 0.5, to: 0.9, focused: "c")
        let open = PaneGeometry.layout(tree(0.9), width: 1000, height: 600, gap: 8, stacked: folded.fit.stacked).gaps
        let u = open.first { $0.path == [SplitStep.second] }!
        let half = u.limits(in: open, line: false, gapWidth: 8, kept: 0.1...0.9).half
        #expect(half == 0.5)
        #expect(fit(tree(RatioDrag.rounded(half)), focused: folded.focus, previous: folded.fit) == .none)
    }

    /// A column of three, the first folded: the gap after its header is the gap of a line, so the double-click
    /// gives the folded pane and the next one half of their sum and the last keeps its share.
    @Test func aFoldedPartOfALineComesBackBesideItsNeighbour() {
        let line = { (r: Double, n: Double) -> LayoutTree in
            .split(.vertical, ratio: r, first: .pane("b"), second: .split(.vertical, ratio: n, first: .pane("c"), second: .pane("d")))
        }
        let t = line(0.05, 0.5)
        let f = fit(t, focused: "c", height: 800)
        #expect(f.folded == ["b"])
        let gaps = PaneGeometry.foldedGaps(t, plates: plates(t, f, height: 800), folded: f.folded)
        #expect(gaps.map(\.path) == [[]])
        let open = PaneGeometry.layout(t, width: 1000, height: 800, gap: 8).gaps
        let half = open.first { $0.path == [] }!.limits(in: open, line: true, gapWidth: 8).half
        let next = LineGap(ratio: 0.05, next: 0.5).next(at: RatioDrag.rounded(half))
        let back = line(RatioDrag.rounded(half), next)
        #expect(fit(back, focused: "c", height: 800, previous: f) == .none)
        let h = Dictionary(uniqueKeysWithValues: plates(back, .none, height: 800).map { ($0.id, $0.rect.height) })
        let d0 = plates(t, .none, height: 800).first { $0.id == "d" }!.rect.height
        #expect(abs(h["b"]! - h["c"]!) < 8, "\(h)")
        #expect(abs(h["d"]! - d0) < 8, "d keeps its height")
    }

    /// A left/right side too narrow is drawn stacked, never folded beside the other; a stacked side that is then
    /// too low folds, and its gap takes the double-click too.
    @Test func aNarrowSideStacksAndAStackedSideThatFoldsHasItsGap() {
        let row = { (r: Double) -> LayoutTree in .split(.horizontal, ratio: r, first: .pane("a"), second: .pane("b")) }
        let tall = fit(row(0.1), focused: "a")
        #expect(tall == PaneFit(folded: [], stacked: [[]]))
        let low = fit(row(0.1), focused: "a", height: 150)
        #expect(low == PaneFit(folded: ["b"], stacked: [[]]))
        let gaps = PaneGeometry.foldedGaps(row(0.1), plates: plates(row(0.1), low, height: 150), folded: low.folded)
        #expect(gaps.map(\.path) == [[]])
    }
}
