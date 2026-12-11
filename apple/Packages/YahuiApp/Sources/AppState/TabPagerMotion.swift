import Foundation

/// The tab pager's motion without UI (design: Tabs › iPhone, the swipe
/// frame; the iPad's tab capsule moves the same way): a drag on the tab
/// capsule moves the pages with the finger; on release the tab changes at
/// once when the drag says so (`TabSwipe.settle`) and the pages are rebased
/// on the new tab where they are on screen, then a spring brings them to
/// rest; a touch during the spring catches it where it is and drags on from
/// the new tab. So quick swipes, one after another, each move on one tab
/// without waiting for the settle. `TabPager` (SharedUI) runs it on a
/// display link. Offsets in points, negative toward the next tab; the
/// numbers are `TabSwipe`'s.
public struct TabPagerMotion: Equatable, Sendable {
    /// The pages' offset on screen.
    public private(set) var offset: Double = 0
    /// A finger is on the capsule, or the spring runs.
    public private(set) var moving = false
    /// The spring runs (a touch catches it).
    public private(set) var settling = false
    /// One page: the pane area's width.
    public var width: Double
    /// Reduce Motion: nothing slides; a release that changes tab changes it.
    public var reduceMotion = false
    /// Tab changes, and touches that caught a running spring (diagnostics).
    public private(set) var commits = 0
    public private(set) var catches = 0

    private var hasPrevious = false
    private var hasNext = false
    /// Where the finger's drag started (raw offset), and where it is now.
    private var base = 0.0
    private var raw = 0.0
    private var velocity = 0.0

    public init(width: Double = 390) { self.width = width }

    /// How far the finger is past the last tab, toward a next tab there is not (points, 0 or more; 0 once
    /// it lifted, and on a tab with a next one): what pulls out the new-tab capsule (`TabPagerAdd`).
    public var pastLast: Double { moving && !settling && !hasNext ? max(0, -raw) : 0 }

    /// A finger came down on the capsule (or its drag was recognised), on
    /// the shown tab with these neighbours. A running spring stops where it is.
    public mutating func begin(hasPrevious: Bool, hasNext: Bool) {
        if settling { catches += 1 }
        settling = false
        velocity = 0
        self.hasPrevious = hasPrevious
        self.hasNext = hasNext
        base = TabSwipe.raw(offset, width: width, hasPrevious: hasPrevious, hasNext: hasNext)
        raw = base
        moving = true
    }

    /// The finger moved `dx` from where it came down.
    public mutating func change(_ dx: Double) {
        raw = base + dx
        guard !reduceMotion else { return }
        offset = TabSwipe.displayed(raw, width: width, hasPrevious: hasPrevious, hasNext: hasNext)
    }

    /// The finger lifted at `velocity` (points per second). Returns the tab
    /// change to make now (nil: none); the offset is then the new tab's, so
    /// the page that came in stays where it is on screen (unless it was
    /// more than a page away).
    public mutating func end(velocity v: Double) -> TabSwipe.Settle? {
        let s = settle(velocity: v)
        let change: TabSwipe.Settle? = s == .stay ? nil : s
        if change != nil { commits += 1 }
        if reduceMotion {
            offset = 0
            moving = false
            settling = false
            return change
        }
        // Past an edge the finger's speed is not the page's.
        velocity = (raw < 0 ? hasNext : hasPrevious) ? v : 0
        // At most a page away: one page per swipe, so a swipe caught early
        // brings the pages that far first.
        offset = min(max(offset - TabSwipe.target(s, width: width), -width), width)
        settling = true
        return change
    }

    /// Where a release goes. A flick (fast, the way the finger moved since
    /// it came down) moves one tab on from the shown one wherever the pages
    /// are, so a swipe that caught the spring counts as a swipe of its own;
    /// otherwise the pages' position decides (`TabSwipe.settle`).
    private func settle(velocity v: Double) -> TabSwipe.Settle {
        let dx = raw - base
        if abs(v) > TabSwipe.flick, abs(dx) > 4, v * dx > 0 {
            if v < 0, hasNext { return .next }
            if v > 0, hasPrevious { return .previous }
        }
        return TabSwipe.settle(offset: raw, velocity: v, width: width, hasPrevious: hasPrevious, hasNext: hasNext)
    }

    /// One frame of the spring, `dt` seconds on; true when it arrived (the pages at rest).
    public mutating func step(dt: Double) -> Bool {
        guard settling else { return false }
        let r = TabSwipe.spring(x: offset, v: velocity, target: 0, dt: dt)
        if TabSwipe.arrived(x: r.x, v: r.v, target: 0) {
            offset = 0
            velocity = 0
            settling = false
            moving = false
            return true
        }
        offset = r.x
        velocity = r.v
        return false
    }
}

/// The pages the tab pager keeps (design: Tabs › iPhone): the shown tab's
/// and up to two on each side, each in its slot, -2…2 (at the list's ends,
/// those there are). A page is its tab's: a tab that stays in the range keeps
/// its page, with what it loaded, whatever slot it moves to; a tab that leaves
/// the range loses it and comes back as a fresh page. A page loads its pane
/// (its chat page, its terminal) once the pager is at rest with it shown or
/// a direct neighbour (`loadReach`), and keeps it while it stays in the range;
/// a tab that only passes by during quick swipes, or is two away, loads
/// nothing. The pager moves one page per swipe (`TabPagerMotion`): the pages
/// two away are off screen, kept for a swipe back.
public struct TabPagerPages: Equatable, Sendable {
    /// A kept tab's page.
    public struct Page: Equatable, Sendable, Identifiable {
        public let tabId: String
        /// 0 the shown tab; negative toward the first tab.
        public let slot: Int
        /// Its pane is drawn (else a placeholder).
        public let loaded: Bool
        public var id: String { tabId }
    }

    /// Pages kept on each side of the shown one.
    public static let reach = 2
    /// Pages on each side of the shown one that load once the pager is at rest.
    public static let loadReach = 1

    /// The kept tabs whose pages have loaded.
    public private(set) var loaded: Set<String> = []

    public init() {}

    /// The tabs kept around `current` among `tabs` (in order), with their slots, in slot order; none when
    /// `current` is not among them.
    public static func slots(current: String?, in tabs: [String]) -> [(tabId: String, slot: Int)] {
        guard let current, let i = tabs.firstIndex(of: current) else { return [] }
        return (max(0, i - reach)...min(tabs.count - 1, i + reach)).map { (tabs[$0], $0 - i) }
    }

    /// The pages to draw for `current` among `tabs` while the pager is `atRest` (no finger on the capsule,
    /// no spring) or moving.
    public func pages(current: String?, in tabs: [String], atRest: Bool) -> [Page] {
        Self.slots(current: current, in: tabs).map { tab, slot in
            Page(tabId: tab, slot: slot, loaded: loaded.contains(tab) || (atRest && abs(slot) <= Self.loadReach))
        }
    }

    /// The pages drawn (`pages`): the loaded ones stay loaded while they are kept; the rest are forgotten.
    public mutating func drew(_ pages: [Page]) {
        loaded = Set(pages.filter(\.loaded).map(\.tabId))
    }
}
