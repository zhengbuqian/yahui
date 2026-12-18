import Foundation
import Observation

/// One divider drag (the file viewer's width, a gap between plates): the
/// value follows the pointer 1:1 from where the drag started, clamped. The
/// pointer is measured in a space that does not move with the divider (the
/// window's), so the divider moving under the pointer is no feedback; the
/// value committed on release is the last one shown (`value`).
public struct DividerDrag: Equatable, Sendable {
    public let startValue: Double
    public let startPointer: Double
    /// Value per point of pointer travel: 1 grows with x/y, -1 shrinks
    /// (a panel on the right), 1/extent for a ratio.
    public let scale: Double
    public let range: ClosedRange<Double>
    public private(set) var value: Double

    public init(value: Double, pointer: Double, scale: Double = 1, range: ClosedRange<Double>) {
        startValue = value; startPointer = pointer; self.scale = scale; self.range = range
        self.value = min(range.upperBound, max(range.lowerBound, value))
    }

    @discardableResult
    public mutating func move(to pointer: Double) -> Double {
        value = min(range.upperBound, max(range.lowerBound, startValue + (pointer - startPointer) * scale))
        return value
    }
}

/// A gap whose split's `second` is the rest of the same row or column (a line of three or more parts,
/// `TabInfo.continuing`): moving it changes only the two parts beside it, their sum kept, as the runtime
/// applies `layout.set_ratio` there; the parts after them keep their share of the split.
public struct LineGap: Equatable, Sendable {
    /// The catalog's ratio of the split and of its `second`.
    public var ratio: Double
    public var next: Double

    /// Points each part beside a gap (of a line or not) keeps while it is dragged.
    public static let minimum = 24.0

    public init(ratio: Double, next: Double) {
        self.ratio = ratio; self.next = next
    }

    /// The ratio of `second` once the split's is `to`: the parts after `second`'s first keep their share
    /// of the split, `(1 - next) × (1 - ratio)`.
    public func next(at to: Double) -> Double {
        guard to < 1 else { return next }
        let after = (1 - next) * (1 - ratio)
        return min(1, max(0, 1 - after / (1 - to)))
    }

    /// For a drag: the ratios the split may take, `minimum` left to its first part and to the part after
    /// the gap, and the ratio that gives the two the same length. `first`, `neighbour`: their lengths now;
    /// `extent`: the split's length less its gap. Two parts together no longer than two minimums stay put.
    public static func limits(first: Double, neighbour: Double, extent: Double) -> (range: ClosedRange<Double>, half: Double) {
        guard extent > 0 else { return (0.5...0.5, 0.5) }
        let pair = first + neighbour
        guard pair > 2 * minimum else { let now = first / extent; return (now...now, now) }
        return ((minimum / extent)...((pair - minimum) / extent), pair / 2 / extent)
    }

    /// `limits` for `gap`, from the gap of its `second` (`next`, the split after it, drawn along the same axis).
    public static func limits(_ gap: PaneGeometry.Gap, next: PaneGeometry.Gap, gapWidth: Double) -> (range: ClosedRange<Double>, half: Double) {
        limits(first: gap.ratio * gap.extent(gapWidth), neighbour: next.ratio * next.extent(gapWidth), extent: gap.extent(gapWidth))
    }
}

extension PaneGeometry.Gap {
    /// The split's length less the gap.
    func extent(_ gapWidth: Double) -> Double { max(0, (axis == .horizontal ? frame.width : frame.height) - gapWidth) }

    /// The ratios a drag of this gap may reach and the one that makes the two parts beside it equal
    /// (`LineGap.limits`): the split's two sides, or for a gap of a line (`line`) its first part and the
    /// first part of its `second` (whose gap is in `gaps`). `kept`: the ratios the runtime keeps
    /// (`RuntimeInfo.ratioRange`); the drag stays inside them too, and where no ratio is inside both
    /// the gap stays where it is. `stacks`: whether the tab's fit at a ratio of this gap would draw a
    /// left/right split stacked that is side by side now (`PaneFit`); the range then ends where it
    /// would (`unstacked`), so a drag never leaves a layout the fit draws otherwise.
    public func limits(in gaps: [PaneGeometry.Gap], line: Bool, gapWidth: Double, kept: ClosedRange<Double>? = nil,
                       stacks: ((Double) -> Bool)? = nil) -> (range: ClosedRange<Double>, half: Double) {
        let own: (range: ClosedRange<Double>, half: Double)
        if line, let next = gaps.first(where: { $0.path == path + [.second] }), next.axis == axis {
            own = LineGap.limits(self, next: next, gapWidth: gapWidth)
        } else {
            let e = extent(gapWidth)
            own = LineGap.limits(first: ratio * e, neighbour: (1 - ratio) * e, extent: e)
        }
        var low = own.range.lowerBound, high = own.range.upperBound
        if let kept {
            low = max(low, kept.lowerBound); high = min(high, kept.upperBound)
            guard low <= high else { return (ratio...ratio, ratio) }
        }
        let range = stacks.map { Self.unstacked(low...high, from: ratio, stacks: $0) } ?? low...high
        return (range, min(range.upperBound, max(range.lowerBound, own.half)))
    }

    /// `range` narrowed to the ratios around `now` at which `stacks` is false, each end on the runtime's
    /// precision (0.001) on the side that does not stack, so the ratio the runtime keeps does not stack
    /// either. When `now` stacks already, `range` as it is.
    static func unstacked(_ range: ClosedRange<Double>, from now: Double, stacks: (Double) -> Bool) -> ClosedRange<Double> {
        let now = min(range.upperBound, max(range.lowerBound, now))
        guard !stacks(now) else { return range }
        func end(_ far: Double) -> Double {
            guard stacks(far) else { return far }
            var good = now, bad = far
            while abs(bad - good) > 0.0001 {
                let mid = (good + bad) / 2
                if stacks(mid) { bad = mid } else { good = mid }
            }
            let kept = (good * 1000).rounded(far < now ? .up : .down) / 1000
            let inward = far < now ? min(now, kept) : max(now, kept)
            return stacks(inward) ? now : inward
        }
        return end(range.lowerBound)...end(range.upperBound)
    }

    /// A left/right split the fit draws stacked (this gap `fixed`, between its parts drawn top/bottom):
    /// the split's ratio that gives the part before the gap and the part after it the same width side by
    /// side, as a double-click on a gap does (`limits`). `ratio`: the split's ratio in the tree; `line`:
    /// the split's `second` continues the row (the neighbour is its first part); inside `kept`.
    public func sideBySideHalf(ratio: Double, line: LineGap?, gapWidth: Double, kept: ClosedRange<Double>? = nil) -> Double {
        let e = max(0, frame.width - gapWidth)
        let second = (1 - ratio) * e
        let neighbour = line.map { $0.next * max(0, second - gapWidth) } ?? second
        let half = LineGap.limits(first: ratio * e, neighbour: neighbour, extent: e).half
        guard let kept else { return half }
        return min(kept.upperBound, max(kept.lowerBound, half))
    }

    /// A drag of this gap starting with the pointer at `pointer` (x for horizontal, y for vertical splits,
    /// in any space that does not move with the gap): the ratio follows the pointer point for point,
    /// within `range` (`limits`).
    public func drag(from pointer: Double, gap: Double, range: ClosedRange<Double>) -> DividerDrag {
        let extent = (axis == .horizontal ? frame.width : frame.height) - gap
        return DividerDrag(value: ratio, pointer: pointer, scale: extent > 0 ? 1 / extent : 0, range: range)
    }
}

/// Dragging a gap between plates: a local preview of the ratio while
/// the drag lasts, nothing sent; `layout.set_ratio` once, after the release,
/// as one motion with the size it gives (`LayoutChange`): it goes when the
/// layout is at rest, the tab's size right after the runtime accepts it. One
/// on its way at a time; a newer release waits for its answer, and one not
/// sent yet is replaced. After the release the preview stays until the
/// catalog reports the released ratio (an older catalog echo is not drawn)
/// or `settle` passes; refused, the catalog's ratio is drawn at once.
///
/// While a gap is held the tab's arrangement (side by side or stacked, folded
/// or not) stays as it was decided at rest (`fit`), so the gap held stays
/// drawn; the release decides it again from the released ratio. A held gap
/// whose view goes away before the release is dropped (`abandon`).
@MainActor @Observable public final class RatioDrag {
    public struct Preview: Equatable, Sendable {
        public var tabId: String
        public var path: [SplitStep]
        public var ratio: Double
        /// A gap of a line (`LineGap`): the ratio drawn for `path + [.second]`.
        public var next: Double? = nil

        /// `layout` with this preview's ratios.
        public func applied(to layout: LayoutTree) -> LayoutTree {
            let moved = layout.settingRatio(ratio, at: path)
            guard let next else { return moved }
            return moved.settingRatio(next, at: path + [.second])
        }
    }

    public private(set) var preview: Preview?
    /// The released ratio the runtime accepted, until the catalog shows it (rounded as the
    /// runtime keeps it): the tab's size is computed with it (`sizeLayout`).
    public private(set) var accepted: Preview?
    /// Commands sent (diagnostics, tests).
    public private(set) var sent = 0
    /// The preview is a released ratio (false: a gap is held).
    private var released = false
    @ObservationIgnored private let send: @MainActor (Preview) async -> CommandResolution?
    @ObservationIgnored let settle: Duration
    /// Where the release waits while the layout moves; without one, it waits only for the one on its way.
    @ObservationIgnored private let rest: LayoutRest
    @ObservationIgnored private var change: LayoutChange?
    /// The fit the tab was last drawn with while none of its gaps was held (`fit`).
    @ObservationIgnored private var restFit: (tabId: String, fit: PaneFit)?
    /// The catalog's ratio of a split, for the release to see it there (the shell).
    @ObservationIgnored public var catalogRatio: @MainActor (_ tabId: String, _ path: [SplitStep]) -> Double? = { _, _ in nil }
    /// Reports the tab's terminal size now, if the window shows the tab (the shell).
    @ObservationIgnored public var sizeTab: @MainActor (_ tabId: String) -> Void = { _ in }

    public init(settle: Duration = .seconds(2), rest: LayoutRest? = nil,
                send: @escaping @MainActor (Preview) async -> CommandResolution?) {
        self.settle = settle
        self.rest = rest ?? LayoutRest(schedule: { _, body in body() })
        self.send = send
    }

    /// A ratio as the runtime keeps it (`layout.set_ratio` rounds to 0.001). The gap's drag keeps it in
    /// its range (`PaneGeometry.Gap.limits`).
    public nonisolated static func rounded(_ ratio: Double) -> Double {
        (clamped(ratio) * 1000).rounded() / 1000
    }

    /// Inside (0, 1) at the runtime's precision.
    nonisolated static func clamped(_ ratio: Double) -> Double { min(0.999, max(0.001, ratio)) }

    /// The ratio to draw for a split: the preview while dragging it (or the gap before it, of a line) and
    /// until the catalog has the released ratio, else the catalog's.
    public func ratio(tabId: String, path: [SplitStep], catalog: Double) -> Double {
        guard let p = preview, p.tabId == tabId else { return catalog }
        let shown: Double
        if p.path == path { shown = p.ratio } else if let next = p.next, path == p.path + [.second] { shown = next } else { return catalog }
        // The command rounds to 0.001: that echo is the released ratio.
        if released, abs(catalog - shown) < 0.002 { return catalog }
        return shown
    }

    /// `layout` with the released ratio the runtime accepted and the catalog does not show yet: the
    /// layout the tab's size is computed for.
    public func sizeLayout(tabId: String, _ layout: LayoutTree) -> LayoutTree {
        guard let a = accepted, a.tabId == tabId else { return layout }
        return a.applied(to: layout)
    }

    /// `layout` as drawn while the tab's gap is held or released and not yet shown by the catalog.
    public func previewLayout(tabId: String, _ layout: LayoutTree) -> LayoutTree {
        guard let p = preview, p.tabId == tabId else { return layout }
        return p.applied(to: layout)
    }

    /// A gap of the tab is held (pointer or finger): previewed, not released.
    public func holds(tabId: String) -> Bool {
        guard let p = preview, p.tabId == tabId else { return false }
        return !released
    }

    /// The fit to draw the tab with: while one of its gaps is held, the one it was last drawn with at
    /// rest; else `decide()` (after a release, from the released ratio), kept as the tab's fit at rest.
    public func fit(tabId: String, _ decide: () -> PaneFit) -> PaneFit {
        if holds(tabId: tabId), let r = restFit, r.tabId == tabId { return r.fit }
        let f = decide()
        if !holds(tabId: tabId) { restFit = (tabId, f) }
        return f
    }

    /// The held gap's view went away before its release (the tab or its layout changed under
    /// it): as `cancel`, the preview is dropped and nothing is sent. Nothing once released.
    public func abandon(tabId: String, path: [SplitStep]) {
        guard let p = preview, p.tabId == tabId, p.path == path, !released else { return }
        cancel()
    }

    /// The ratio drawn while the gap is held (pointer or finger), nothing sent; Herdr gets
    /// the ratio once, after the release (`ended`), so a terminal is resized once.
    /// `line`: the gap is one of a line (`LineGap`): the split after it is drawn as the runtime will
    /// have it.
    public func preview(tabId: String, path: [SplitStep], ratio: Double, line: LineGap? = nil) {
        released = false
        let r = Self.clamped(ratio)
        preview = Preview(tabId: tabId, path: path, ratio: r, next: line?.next(at: r))
    }

    /// The gap let go at `ratio`: sent once the layout is at rest; nothing when it is the
    /// catalog's (`catalog`: the drag ended where it started).
    public func ended(tabId: String, path: [SplitStep], ratio: Double, catalog: Double? = nil, line: LineGap? = nil) {
        let r = Self.clamped(ratio)
        // The split after a line's gap as the runtime computes it, from the ratio it gets (rounded).
        let p = Preview(tabId: tabId, path: path, ratio: r, next: line?.next(at: Self.rounded(r)))
        // The command rounds to 0.001.
        if let catalog, abs(catalog - p.ratio) < 0.0005 {
            cancel()
            return
        }
        preview = p
        released = true
        change?.drop()
        let c = LayoutChange(rest: rest, limit: Double(settle.components.seconds) + Double(settle.components.attoseconds) / 1e18)
        change = c
        _ = c.start(
            command: { [weak self] in
                guard let self else { return nil }
                self.sent += 1
                return await self.send(p)
            },
            accepted: { [weak self] in
                guard let self, self.change === c else { return }
                self.accepted = Preview(tabId: p.tabId, path: p.path, ratio: Self.rounded(p.ratio), next: p.next)
                self.sizeTab(p.tabId)
            },
            shows: { [weak self] in
                guard let r = self?.catalogRatio(p.tabId, p.path) else { return false }
                return abs(r - p.ratio) < 0.002
            },
            over: { [weak self] _ in
                guard let self, self.change === c else { return }
                self.change = nil
                self.accepted = nil
                // Shown by the catalog, refused, or `settle` passed: the catalog's ratio is drawn
                // (not while a new drag holds the gap).
                if self.released { self.preview = nil }
            })
    }

    /// Esc during a drag: back to the catalog's ratio, nothing sent (a release on its way still
    /// reaches the runtime; the catalog then shows it).
    public func cancel() {
        change?.drop()
        change = nil
        accepted = nil
        preview = nil
    }
}
