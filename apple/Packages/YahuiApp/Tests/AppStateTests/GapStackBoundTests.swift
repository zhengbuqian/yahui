import Foundation
import Testing
@testable import AppState

// A divider drag never leaves a layout the fit draws otherwise: a gap's range ends where the fit would draw a
// left/right split stacked that is side by side at the drag's start, for the parts beside the gap and for what a
// gap of a line does to the part after it. A split drawn stacked comes back side by side by a double-click on the
// gap between its stacked parts.

@Suite("A gap's range ends before a split stacks") @MainActor
struct GapStackBoundTests {
    /// `a | (b | c)`, the inner split continuing the row; 8 × 16 pt cells and the Mac's threshold in 1000 × 600 pt.
    func row(_ ratio: Double, _ inner: Double = 0.5) -> LayoutTree {
        .split(.horizontal, ratio: ratio, first: .pane("a"), second: .split(.horizontal, ratio: inner, first: .pane("b"), second: .pane("c")))
    }

    func fit(_ tree: LayoutTree, previous: PaneFit? = nil, _ ratio: ([SplitStep], Double) -> Double = { $1 }) -> PaneFit {
        PaneFit.fit(tree, width: 1000, height: 600, gap: 8, line: 40, inset: 6, cellWidth: 8, cellHeight: 16,
                    threshold: .mac, focused: "a", previous: previous, ratio: ratio)
    }

    func gaps(_ tree: LayoutTree, _ f: PaneFit) -> [PaneGeometry.Gap] {
        PaneGeometry.layout(tree, width: 1000, height: 600, gap: 8, folded: f.folded, line: 40, stacked: f.stacked).gaps
    }

    /// The ratios the gap at `path` gives the tree at `r` (a line's next split as the runtime moves it).
    func at(_ path: [SplitStep], _ r: Double, line: LineGap?) -> ([SplitStep], Double) -> Double {
        { p, c in p == path ? r : (line != nil && p == path + [.second]) ? line!.next(at: r) : c }
    }

    /// As the grid asks it: whether the fit at `r` stacks a split `kept` draws side by side.
    func stacks(_ tree: LayoutTree, _ path: [SplitStep], line: LineGap?, kept: PaneFit) -> (Double) -> Bool {
        { r in !fit(tree, previous: kept, at(path, r, line: line)).stacked.isSubset(of: kept.stacked) }
    }

    func limits(_ tree: LayoutTree, _ path: [SplitStep], line: LineGap?) -> (range: ClosedRange<Double>, plain: ClosedRange<Double>, kept: PaneFit) {
        let kept = fit(tree)
        let all = gaps(tree, kept)
        let g = all.first { $0.path == path }!
        let plain = g.limits(in: all, line: line != nil, gapWidth: 8).range
        let range = g.limits(in: all, line: line != nil, gapWidth: 8, stacks: stacks(tree, path, line: line, kept: kept)).range
        return (range, plain, kept)
    }

    @Test func theFirstGapOfThreeStopsBeforeEitherSideStacks() {
        let tree = row(0.5), line = LineGap(ratio: 0.5, next: 0.5)
        let (range, plain, kept) = limits(tree, [], line: line)
        #expect(kept == .none, "side by side at rest")
        let stacks = stacks(tree, [], line: line, kept: kept)
        // 24 pt alone lets a and b go where they are drawn stacked.
        #expect(stacks(plain.lowerBound) && stacks(plain.upperBound))
        #expect(range.lowerBound > plain.lowerBound && range.upperBound < plain.upperBound)
        // Each end is the last ratio the runtime keeps (0.001) before a split stacks.
        for (end, out) in [(range.lowerBound, range.lowerBound - 0.001), (range.upperBound, range.upperBound + 0.001)] {
            #expect(!stacks(end) && stacks(out), "\(end)")
            #expect(abs(end * 1000 - (end * 1000).rounded()) < 1e-9, "\(end)")
        }
        // Left: a stacks over the rest; right: b stacks over c (c keeps its width, the line's rule).
        #expect(fit(tree, previous: kept, at([], range.lowerBound - 0.001, line: line)).stacked == [[]])
        #expect(fit(tree, previous: kept, at([], range.upperBound + 0.001, line: line)).stacked == [[.second]])
    }

    /// Wherever the drag is let go inside its range, the ratio the runtime keeps is drawn side by side.
    @Test func everyReleaseInsideTheRangeKeepsTheFit() {
        for tree in [row(0.5), row(1.0 / 3)] {
            guard case let .split(_, r, _, .split(_, n, _, _)) = tree else { continue }
            let line = LineGap(ratio: r, next: n)
            let (range, _, kept) = limits(tree, [], line: line)
            for x in Array(stride(from: range.lowerBound, through: range.upperBound, by: 0.0037)) + [range.lowerBound, range.upperBound] {
                let released = fit(tree, previous: kept, at([], RatioDrag.rounded(x), line: line))
                #expect(released.stacked == kept.stacked, "\(x)")
            }
        }
    }

    /// A split already drawn stacked at the drag's start is no bound: only a split side by side now is.
    @Test func aSplitStackedAtTheStartIsNoBound() {
        let tree = row(0.75)
        let (range, _, kept) = limits(tree, [], line: nil)
        #expect(kept.stacked == [[.second]], "b and c are too narrow at rest")
        #expect(range.lowerBound < 0.5 && range.upperBound > 0.75, "\(range)")
        let stacks = stacks(tree, [], line: nil, kept: kept)
        #expect(stacks(range.lowerBound - 0.001) && stacks(range.upperBound + 0.001))
    }

    /// When the start itself stacks something new (the fit of another size), the range is left as it is.
    @Test func aStartThatStacksLeavesTheRange() {
        let r = PaneGeometry.Gap.unstacked(0.1...0.9, from: 0.5) { _ in true }
        #expect(r == 0.1...0.9)
        let one = PaneGeometry.Gap.unstacked(0.1...0.9, from: 0.5) { $0 < 0.30004 }
        #expect(one == 0.301...0.9)
    }

    /// `a` dragged to 24 pt before the bound existed: the root is drawn stacked and its gap is fixed. A
    /// double-click on that gap sets the ratio that puts `a` and `b` side by side at one width (c kept), and the
    /// fit draws the row side by side again.
    @Test func aStackedSplitComesBackSideBySide() {
        let tree = row(0.03), line = LineGap(ratio: 0.03, next: 0.5)
        let kept = fit(tree)
        #expect(kept.stacked.contains([]), "a too narrow: stacked")
        let g = gaps(tree, kept).first { $0.path == [] }!
        #expect(g.fixed && g.axis == .vertical)
        let half = g.sideBySideHalf(ratio: 0.03, line: line, gapWidth: 8)
        let back = fit(tree, previous: kept, at([], RatioDrag.rounded(half), line: line))
        #expect(back.stacked.isEmpty, "\(half) \(back)")
        let plates = PaneGeometry.layout(tree, width: 1000, height: 600, gap: 8, stacked: back.stacked,
                                         ratio: at([], RatioDrag.rounded(half), line: line)).panes
        let w = Dictionary(uniqueKeysWithValues: plates.map { ($0.id, $0.rect.width) })
        #expect(abs(w["a"]! - w["b"]!) < 8, "\(w)")
        let before = PaneGeometry.layout(tree, width: 1000, height: 600, gap: 8).panes.first { $0.id == "c" }!.rect.width
        #expect(abs(w["c"]! - before) < 8, "c keeps its width (within the one gap the nested drawing gives it)")
        // Inside the runtime's ratios.
        #expect(g.sideBySideHalf(ratio: 0.03, line: line, gapWidth: 8, kept: 0.3...0.9) == 0.3)
    }
}
