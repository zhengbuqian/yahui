import Foundation

/// What the system keeps of the window for itself on an iPhone that folds, in the window's coordinates: the
/// interface reads it once at its root (SharedUI `readsScreenPlaces`) and lays its own controls out by it. All of
/// it is absent on a screen that does not fold.
public struct ScreenPlaces: Equatable, Sendable {
    /// The bar the system stands on a side of the window (its toolbars, tab bar and navigation controls, in place of
    /// the bars along the top and bottom): nil where it never does.
    public var sideBar: SideBar?
    /// The room the system gives a bar along the window's top where that room lies beside its status items, not
    /// under them (the inner screen held tall, the status items at the top's right end): `TopBand.beside`.
    /// Nil where none was read and where the status items span the top (an iPad, an iPhone, a screen held wide).
    public var topBand: TopBand?
    /// The fold across the window: nil on a screen without one.
    public var fold: Fold?
    /// How far the device is open: nil on a device without a hinge.
    public var hinge: Hinge?

    public init(sideBar: SideBar? = nil, topBand: TopBand? = nil, fold: Fold? = nil, hinge: Hinge? = nil) {
        self.sideBar = sideBar; self.topBand = topBand; self.fold = fold; self.hinge = hinge
    }

    public static let none = ScreenPlaces()

    /// The band beside the status items at the window's top.
    public struct TopBand: Equatable, Sendable {
        /// The system's room for a bar there.
        public var frame: CGRect
        /// The safe area's top under the band (the status items' bottom).
        public var safeTop: Double

        public init(frame: CGRect, safeTop: Double) { self.frame = frame; self.safeTop = safeTop }

        /// The system's room for a bar along the top (`region`) as a band: only where it ends inside the safe area's
        /// top inset (`safeTop`), so beside the status items. Where the safe area's top is the status items' bottom, a
        /// bar along the top stands under them and there is no band.
        public static func beside(_ region: CGRect, safeTop: Double) -> TopBand? {
            region.width > 0 && region.height > 0 && Double(region.maxY) <= safeTop ? .init(frame: region, safeTop: safeTop) : nil
        }

        /// How far above the safe area's top content begins whose first row (`row` tall, `above` of its own gap over
        /// it) stands with its middle on the band's middle, level with the status items: the sidebar card's search field.
        public func raise(row: Double, above: Double) -> Double {
            max(0, safeTop - (Double(frame.midY) - row / 2 - above))
        }
    }

    /// The system's bar on a side.
    public struct SideBar: Equatable, Sendable {
        /// The room the system gives a bar there, clear of its own marks at that edge (the camera, the status items).
        public var frame: CGRect
        /// On the window's right side (else its left).
        public var onRight: Bool

        public init(frame: CGRect, onRight: Bool) { self.frame = frame; self.onRight = onRight }

        /// The system's own width for a bar on a side, and its height for one along the top: the rooms are read as bar
        /// regions of this extent (the regions without an extent, from iOS 27.2 on, give the same frames on the outer
        /// screen and on the inner one).
        public static let width = 48.0

        /// A round button's side, and from one button's middle to the next one's down the bar, as the system
        /// stacks its own bar buttons there.
        public static let buttonSize = 44.0
        public static let pitch = 52.0

        /// Where the app's own buttons stand in the bar, `count` of them down from its top: their middles, the
        /// first in a square of the bar's width at its top (where the system stands a bar's first button). Nil
        /// when the room does not take that many: they stay where they are without a bar.
        public func middles(_ count: Int) -> [CGPoint]? {
            let first = max(Self.buttonSize, Double(frame.width)) / 2
            guard count > 0, Double(frame.width) >= Self.buttonSize,
                  Double(frame.height) >= first + Double(count - 1) * Self.pitch + Self.buttonSize / 2 else { return nil }
            return (0..<count).map { CGPoint(x: Double(frame.midX), y: Double(frame.minY) + first + Double($0) * Self.pitch) }
        }

        /// `count` buttons up from the bar's bottom end, by the same rule as `middles` from its top: their middles,
        /// the first in a square of the bar's width at its bottom. Nil when the room does not take that many.
        public func bottomMiddles(_ count: Int) -> [CGPoint]? {
            middles(count).map { $0.map { CGPoint(x: $0.x, y: frame.minY + frame.maxY - $0.y) } }
        }
    }

    /// The window's own controls that stand in the system's bar on a side (the inner screen held wide): one group down
    /// from the bar's top, one up from its bottom. Each item keeps its slot while it is not offered (New Tab where the
    /// workspace takes none), so the others never move under a finger.
    public enum WindowBar {
        public enum Item: String, CaseIterable, Sendable {
            case sidebar, inspector, newTab, newWorkspace, settings
        }

        /// Down from the bar's top.
        public static let top: [Item] = [.sidebar, .inspector, .newTab]
        /// Up from the bar's bottom.
        public static let bottom: [Item] = [.settings, .newWorkspace]

        /// Each item's middle in `bar`. A group the bar has no room for has none (its items stay where they are
        /// without a bar); the bottom group stands only clear of the top one, a pitch or more below its last button.
        public static func places(in bar: SideBar, top: [Item] = top, bottom: [Item] = bottom) -> [Item: CGPoint] {
            var out: [Item: CGPoint] = [:]
            let t = bar.middles(top.count)
            for (item, p) in zip(top, t ?? []) { out[item] = p }
            if let b = bar.bottomMiddles(bottom.count),
               t?.last.map({ Double(b.last?.y ?? 0) - Double($0.y) >= SideBar.pitch }) ?? true {
                for (item, p) in zip(bottom, b) { out[item] = p }
            }
            return out
        }

        /// The top group's middles in the system's bar on the window's right, none without one. The bar's buttons
        /// and the inspector's header (which leaves out its Hide Inspector while the bar holds the inspector's
        /// button) both ask this, so that control is never missing or doubled.
        public static func topPlaces(_ places: ScreenPlaces) -> [Item: CGPoint] {
            guard let bar = places.sideBar, bar.onRight else { return [:] }
            return Self.places(in: bar).filter { top.contains($0.key) }
        }
    }

    /// The fold: the strip of the window the system reserves around it (its margins included), and whether the device
    /// is partly open, so that content divides there. Open flat the strip is still known, and nothing divides.
    public struct Fold: Equatable, Sendable {
        public var frame: CGRect
        public var active: Bool

        public init(frame: CGRect, active: Bool) { self.frame = frame; self.active = active }

        /// The fold runs from the window's top to its bottom (the device held as a book): the two sides are left and
        /// right. Else it runs across (held as a laptop): above and below.
        public var upright: Bool { frame.height > frame.width }
    }

    public enum Hinge: String, Equatable, Sendable {
        case closed, partlyOpen, open
    }

    /// What was read, as short text (Settings › Debug › Screen places): the bar's side and frame, the band beside the
    /// status items, the fold's frame and whether it divides, the hinge; "none" where nothing was read. Frames as
    /// `x,y width×height` in points.
    /// `systemBarOnRight`: the side the system says it stands its bar on, named even where no room was read for it.
    public func summary(systemBarOnRight: Bool? = nil) -> String {
        var parts: [String] = []
        if let b = sideBar { parts.append("bar \(b.onRight ? "right" : "left") \(Self.text(b.frame))") }
        else if let r = systemBarOnRight { parts.append("bar \(r ? "right" : "left"), no room") }
        if let t = topBand { parts.append("top band \(Self.text(t.frame))") }
        if let f = fold { parts.append("fold \(Self.text(f.frame)) \(f.active ? "divides" : "does not divide")") }
        if let h = hinge { parts.append("hinge " + (h == .partlyOpen ? "partly open" : h.rawValue)) }
        return parts.isEmpty ? "none" : parts.joined(separator: " · ")
    }

    private static func text(_ r: CGRect) -> String { "\(text(r.minX)),\(text(r.minY)) \(text(r.width))×\(text(r.height))" }

    /// A coordinate to a tenth of a point, without a trailing ".0".
    private static func text(_ v: CGFloat) -> String {
        let t = (Double(v) * 10).rounded() / 10 + 0  // + 0: no "-0"
        return t == t.rounded() ? String(format: "%.0f", t) : String(format: "%.1f", t)
    }

    /// The fold while content divides at it (the device partly open).
    public var division: Fold? { fold.flatMap { $0.active ? $0 : nil } }

    /// The dividing fold as the plates' layout takes it (`PaneGeometry.Crease`), in the window's coordinates.
    public var crease: PaneGeometry.Crease? {
        division.map { f in
            f.upright ? .init(axis: .horizontal, at: f.frame.midX, width: f.frame.width)
                      : .init(axis: .vertical, at: f.frame.midY, width: f.frame.height)
        }
    }
}
