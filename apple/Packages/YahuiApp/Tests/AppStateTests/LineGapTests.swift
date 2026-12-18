import Foundation
import Testing
@testable import AppState

// A gap between the first two parts of a row of three or more (the split's `second` continues the row): the drag
// moves only the two parts beside it, their sum kept, each at least 24 pt; the parts after them keep their share.

@Suite("A gap of a line moves only its two neighbours") @MainActor
struct LineGapTests {
    /// Three panes side by side, a third each: `a | (b | c)`, the inner split continuing the row.
    let three: LayoutTree = .split(.horizontal, ratio: 1.0 / 3, first: .pane("a"),
                                   second: .split(.horizontal, ratio: 0.5, first: .pane("b"), second: .pane("c")))
    /// Four, a quarter each: `a | (b | (c | d))`.
    let four: LayoutTree = .split(.horizontal, ratio: 0.25, first: .pane("a"),
                                  second: .split(.horizontal, ratio: 1.0 / 3, first: .pane("b"),
                                                 second: .split(.horizontal, ratio: 0.5, first: .pane("c"), second: .pane("d"))))

    func drag() -> RatioDrag { RatioDrag { _ in .done(resultJSON: nil) } }

    /// Plate widths by id in 1000 pt with 8 pt gaps, `d`'s ratios drawn.
    func widths(_ tree: LayoutTree, _ d: RatioDrag) -> [String: Double] {
        let plates = PaneGeometry.layout(tree, width: 1000, height: 600, gap: 8) { path, r in d.ratio(tabId: "t1", path: path, catalog: r) }
        return Dictionary(uniqueKeysWithValues: plates.panes.map { ($0.id, $0.rect.width) })
    }

    @Test func theSplitAfterTheGapKeepsTheRestsShare() {
        let line = LineGap(ratio: 1.0 / 3, next: 0.5)
        #expect(abs(line.next(at: 0.5) - 1.0 / 3) < 1e-12, "c keeps a third of the row: (1 - 1/2) × (1 - 1/3)")
        // The second gap of four: b | (c | d) at 1/3 and 1/2; b to 1/2 of b + c + d leaves d its share.
        let second = LineGap(ratio: 1.0 / 3, next: 0.5)
        let n = second.next(at: 0.5)
        #expect(abs((1 - 0.5) * (1 - n) - (1 - 1.0 / 3) * (1 - 0.5)) < 1e-12)
    }

    @Test func theLimitsKeep24PointsEachSide() {
        let l = LineGap.limits(first: 300, neighbour: 300, extent: 900)
        #expect(abs(l.range.lowerBound - 24.0 / 900) < 1e-12)
        #expect(abs(l.range.upperBound - 576.0 / 900) < 1e-12)
        #expect(abs(l.half - 300.0 / 900) < 1e-12, "half and half of the two")
        // Two parts no longer than 48 pt together stay where they are.
        let squeezed = LineGap.limits(first: 20, neighbour: 20, extent: 900)
        #expect(squeezed.range.lowerBound == squeezed.range.upperBound)
        #expect(abs(squeezed.half - 20.0 / 900) < 1e-12)
    }

    /// The preview of the first gap of three: a and b change, c keeps its width (within the one gap that the
    /// nested drawing gives the inner split); a binary split moves b and c together.
    @Test func thePreviewMovesTheTwoNeighbours() {
        let d = drag()
        let before = widths(three, d)
        d.preview(tabId: "t1", path: [], ratio: 0.5, line: LineGap(ratio: 1.0 / 3, next: 0.5))
        let after = widths(three, d)
        #expect(after["a"]! > before["a"]! + 150)
        #expect(after["b"]! < before["b"]! - 150)
        #expect(abs(after["c"]! - before["c"]!) < 8, "\(before) \(after)")
        #expect(abs((after["a"]! + after["b"]!) - (before["a"]! + before["b"]!)) < 8)
        // Without the line: the second part shrinks as a whole.
        let binary = drag()
        binary.preview(tabId: "t1", path: [], ratio: 0.5)
        let scaled = widths(three, binary)
        #expect(abs(scaled["b"]! - scaled["c"]!) < 1e-9)
        #expect(scaled["c"]! < before["c"]! - 50)
    }

    /// The second gap of four: b and c change, a and d keep their widths.
    @Test func theMiddleGapOfFour() {
        let d = drag()
        let before = widths(four, d)
        d.preview(tabId: "t1", path: [.second], ratio: 0.5, line: LineGap(ratio: 1.0 / 3, next: 0.5))
        let after = widths(four, d)
        #expect(after["a"] == before["a"])
        #expect(after["b"]! > before["b"]! + 50 && after["c"]! < before["c"]! - 50)
        #expect(abs(after["d"]! - before["d"]!) < 8, "\(before) \(after)")
    }

    /// Dragged as far as it goes: the pointer's drag stops where the neighbour has 24 pt.
    @Test func aDragStopsAt24PointsForTheNeighbour() {
        let plates = PaneGeometry.layout(three, width: 1000, height: 600, gap: 8)
        let g = plates.gaps.first { $0.path == [] }!, next = plates.gaps.first { $0.path == [.second] }!
        let limits = LineGap.limits(g, next: next, gapWidth: 8)
        var drag = g.drag(from: g.rect.x, gap: 8, range: limits.range)
        let d = self.drag()
        d.preview(tabId: "t1", path: [], ratio: drag.move(to: g.rect.x + 2000), line: LineGap(ratio: 1.0 / 3, next: 0.5))
        let w = widths(three, d)
        #expect(w["b"]! >= 24 && w["b"]! < 32, "\(w)")
        var back = g.drag(from: g.rect.x, gap: 8, range: limits.range)
        d.preview(tabId: "t1", path: [], ratio: back.move(to: g.rect.x - 2000), line: LineGap(ratio: 1.0 / 3, next: 0.5))
        #expect(abs(widths(three, d)["a"]! - 24) < 1e-9)
    }

    /// Every other gap keeps the same 24 pt on each side, its split's two sides being the parts beside it.
    @Test func aSplitOfTwoKeeps24PointsEachSide() {
        let two: LayoutTree = .split(.horizontal, ratio: 0.5, first: .pane("a"), second: .pane("b"))
        let g = PaneGeometry.layout(two, width: 1000, height: 600, gap: 8).gaps[0]
        let l = g.limits(in: [g], line: false, gapWidth: 8)
        #expect(abs(l.range.lowerBound - 24.0 / 976) < 1e-12, "\(l)")
        #expect(abs(l.range.upperBound - 952.0 / 976) < 1e-12, "\(l)")
        #expect(abs(l.half - 0.5) < 1e-12)
        // Two sides no longer than 48 pt together: the gap stays where it is.
        let narrow = PaneGeometry.layout(.split(.horizontal, ratio: 0.3, first: .pane("a"), second: .pane("b")),
                                         width: 60, height: 600, gap: 8).gaps[0]
        let frozen = narrow.limits(in: [narrow], line: false, gapWidth: 8)
        #expect(abs(frozen.range.lowerBound - 0.3) < 1e-12 && abs(frozen.range.upperBound - 0.3) < 1e-12, "\(frozen)")
        #expect(abs(frozen.half - 0.3) < 1e-12)
    }

    /// The last gap of a row of three (its `second` is one pane): b and c stop at 24 pt; a keeps its width.
    @Test func theLastGapOfARowKeeps24PointsEachSide() {
        let plates = PaneGeometry.layout(three, width: 1000, height: 600, gap: 8)
        let last = plates.gaps.first { $0.path == [.second] }!
        let limits = last.limits(in: plates.gaps, line: false, gapWidth: 8)
        #expect(abs(limits.half - 0.5) < 1e-12)
        let d = drag()
        let before = widths(three, d)
        var right = last.drag(from: last.rect.x, gap: 8, range: limits.range)
        d.preview(tabId: "t1", path: [.second], ratio: right.move(to: last.rect.x + 2000))
        let w = widths(three, d)
        #expect(abs(w["c"]! - 24) < 1e-9, "\(w)")
        #expect(w["a"] == before["a"])
        var left = last.drag(from: last.rect.x, gap: 8, range: limits.range)
        d.preview(tabId: "t1", path: [.second], ratio: left.move(to: last.rect.x - 2000))
        #expect(abs(widths(three, d)["b"]! - 24) < 1e-9, "\(widths(three, d))")
    }

    /// Released: the split after the gap is drawn as the runtime computes it from the ratio sent (rounded), and
    /// the catalog's echo of it is drawn as soon as it comes.
    @Test func theReleaseCarriesTheSplitAfterIt() {
        let d = drag()
        let line = LineGap(ratio: 1.0 / 3, next: 0.5)
        d.ended(tabId: "t1", path: [], ratio: 0.5004, catalog: 1.0 / 3, line: line)
        let next = line.next(at: 0.5)
        #expect(d.previewLayout(tabId: "t1", three).split(at: [.second])?.ratio == next)
        #expect(d.ratio(tabId: "t1", path: [.second], catalog: next + 1e-9) == next + 1e-9, "the echo")
        #expect(RatioDrag.rounded(0.0204) == 0.02, "below 5 %: a line's first part may be 24 pt")
    }
}
