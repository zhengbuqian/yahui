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

    /// A ratio as the runtime keeps it (`layout.set_ratio` rounds to 0.001).
    public nonisolated static func rounded(_ ratio: Double) -> Double {
        (min(0.95, max(0.05, ratio)) * 1000).rounded() / 1000
    }

    /// The ratio to draw for a split: the preview while dragging it and
    /// until the catalog has the released ratio, else the catalog's.
    public func ratio(tabId: String, path: [SplitStep], catalog: Double) -> Double {
        if let p = preview, p.tabId == tabId, p.path == path {
            // The command rounds to 0.001: that echo is the released ratio.
            if released, abs(catalog - p.ratio) < 0.002 { return catalog }
            return p.ratio
        }
        return catalog
    }

    /// `layout` with the released ratio the runtime accepted and the catalog does not show yet: the
    /// layout the tab's size is computed for.
    public func sizeLayout(tabId: String, _ layout: LayoutTree) -> LayoutTree {
        guard let a = accepted, a.tabId == tabId else { return layout }
        return layout.settingRatio(a.ratio, at: a.path)
    }

    /// A gap of the tab is held (pointer or finger): previewed, not released.
    public func holds(tabId: String) -> Bool {
        guard let p = preview, p.tabId == tabId else { return false }
        return !released
    }

    /// The fit to draw the tab with: `kept` (the one decided at rest) while one of its gaps is
    /// held, else `decide()` (after a release, from the released ratio).
    public func fit(tabId: String, kept: PaneFit?, _ decide: () -> PaneFit) -> PaneFit {
        if holds(tabId: tabId), let kept { return kept }
        return decide()
    }

    /// The held gap's view went away before its release (the tab or its layout changed under
    /// it): as `cancel`, the preview is dropped and nothing is sent. Nothing once released.
    public func abandon(tabId: String, path: [SplitStep]) {
        guard let p = preview, p.tabId == tabId, p.path == path, !released else { return }
        cancel()
    }

    /// The ratio drawn while the gap is held (pointer or finger), nothing sent; Herdr gets
    /// the ratio once, after the release (`ended`), so a terminal is resized once.
    public func preview(tabId: String, path: [SplitStep], ratio: Double) {
        released = false
        preview = Preview(tabId: tabId, path: path, ratio: min(0.95, max(0.05, ratio)))
    }

    /// The gap let go at `ratio`: sent once the layout is at rest; nothing when it is the
    /// catalog's (`catalog`: the drag ended where it started).
    public func ended(tabId: String, path: [SplitStep], ratio: Double, catalog: Double? = nil) {
        let p = Preview(tabId: tabId, path: path, ratio: min(0.95, max(0.05, ratio)))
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
                self.accepted = Preview(tabId: p.tabId, path: p.path, ratio: Self.rounded(p.ratio))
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
