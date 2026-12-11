import AppState
import Observation
import QuartzCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

// Motion a finger drives (design: Tabs › iPhone; Touch › Tabs): the iPhone's
// tab pager, a panel pulled open (the iPad's tab overview), and the content
// stepping back behind a popup. The motion itself is
// AppState's (`TabPagerMotion`, `PullMotion`, unit tested); these classes run
// its spring frames on a display link, so a touch during a spring knows where
// it is on screen (a SwiftUI animation does not tell). On the Mac nothing here
// is driven by a finger; a spring there settles at once.

/// Runs a spring's frames on the display link until `step` says it arrived (the plates' pinch too, `PlatePinch`).
@MainActor public final class FrameLink {
    #if os(iOS)
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    #endif
    private var step: (@MainActor (Double) -> Bool)?

    public init() {}

    public func start(_ step: @escaping @MainActor (Double) -> Bool) {
        stop()
        #if os(iOS)
        self.step = step
        last = CACurrentMediaTime()
        let l = CADisplayLink(target: Proxy(self), selector: #selector(Proxy.frame(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
        #else
        for _ in 0..<600 { if step(1.0 / 60) { break } }
        #endif
    }

    public func stop() {
        #if os(iOS)
        link?.invalidate()
        link = nil
        #endif
        step = nil
    }

    #if os(iOS)
    fileprivate func frame(_ l: CADisplayLink) {
        let now = l.timestamp
        let dt = min(max(now - last, 1.0 / 240), 1.0 / 20)
        last = now
        if step?(dt) ?? true { stop() }
    }

    /// The display link holds its target strongly.
    @MainActor private final class Proxy: NSObject {
        weak var link: FrameLink?
        init(_ l: FrameLink) { link = l }
        /// The main run loop calls it (the link is added there).
        @objc func frame(_ l: CADisplayLink) { link?.frame(l) }
    }
    #endif
}

/// The tab pager (design: Tabs › iPhone, the swipe frame; feel: Safari's
/// address bar): a drag that starts on the tab capsule moves the capsule and
/// the panes under it with the finger, the neighbouring tab's coming in beside
/// them. On release the selected tab changes at once when the drag says so,
/// in the same update as the pages are rebased on it (nothing moves on
/// screen), and a spring brings them to rest; a touch during the spring
/// catches it where it is and drags on from the new tab, so quick swipes each
/// move on one tab. The iPhone's pane screen runs it. The motion is
/// `AppState.TabPagerMotion`.
@MainActor @Observable public final class TabPager {
    /// The pages' offset on screen (points; negative toward the next tab).
    public private(set) var offset: CGFloat = 0
    /// A finger is on the capsule, or the spring runs.
    public private(set) var moving = false
    /// The pane area's width (one page).
    @ObservationIgnored public var width: CGFloat {
        get { CGFloat(motion.width) }
        set { motion.width = Double(newValue) }
    }
    /// Reduce Motion: nothing slides; a release that changes tab cross-fades.
    @ObservationIgnored public var reduceMotion: Bool {
        get { motion.reduceMotion }
        set { motion.reduceMotion = newValue }
    }
    /// Tab changes by the pager, and touches that caught a running spring
    /// (diagnostics for the UI tests, debug builds: `pane.pagerState`).
    public private(set) var commits = 0
    public private(set) var catches = 0

    @ObservationIgnored private var motion = TabPagerMotion()
    @ObservationIgnored private let link = FrameLink()
    /// Held while it moves (`LayoutRest`): the tab it stops on reports its size at rest.
    @ObservationIgnored private var layoutHold: LayoutHold?

    public init() {}

    public var settling: Bool { motion.settling }

    /// How far the finger is past the last tab (`TabPagerMotion.pastLast`), read as it moves.
    public var pastLast: CGFloat { CGFloat(motion.pastLast) }

    /// A finger came down on the capsule (or the drag was recognised); a
    /// running spring stops where it is.
    public func begin(hasPrevious: Bool, hasNext: Bool) {
        link.stop()
        motion.begin(hasPrevious: hasPrevious, hasNext: hasNext)
        publish()
        #if os(iOS)
        // The keyboard goes (its one pane slides away). Not the resign action sent to nil: a terminal
        // performs no action but copy and paste, so the action goes past it up the responder chain and the
        // keyboard stays.
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.endEditing(true) }
        }
        #endif
    }

    /// The finger moved `dx` from where it came down.
    public func change(_ dx: CGFloat) {
        motion.change(Double(dx))
        publish()
    }

    /// The finger lifted with `velocity` (points per second): `commit` now
    /// with the tab change, if any, then the spring to rest.
    public func end(velocity v: CGFloat, commit: (TabSwipe.Settle) -> Void) {
        let change = motion.end(velocity: Double(v))
        if motion.reduceMotion {
            publish()
            if let change { withAnimation(.easeInOut(duration: 0.25)) { commit(change) } }
            return
        }
        // One update: the new selection and the pages rebased on it.
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            if let change { commit(change) }
            publish()
        }
        link.start { [weak self] dt in self?.frame(dt) ?? true }
    }

    /// The offset, the motion flag and the counters as the views read them (each only when it changed).
    private func publish() {
        let o = CGFloat(motion.offset)
        if offset != o { offset = o }
        if moving != motion.moving { moving = motion.moving }
        layoutHold = LayoutRest.shared.held(layoutHold, while: motion.moving)
        if commits != motion.commits { commits = motion.commits }
        if catches != motion.catches { catches = motion.catches }
    }

    private func frame(_ dt: Double) -> Bool {
        guard motion.step(dt: dt) else {
            publish()
            return false
        }
        // At rest: the neighbours' pages load now, in one update.
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { publish() }
        return true
    }
}

/// Places a page (or a capsule) at its slot plus the pager's offset; only
/// this modifier reads the offset, so a frame moves views without asking
/// the pages for a new body.
public struct PagerSlot: ViewModifier {
    let pager: TabPager
    let slot: Int
    /// The slot's pitch (a page: the width; a capsule: its width and gap).
    let pitch: CGFloat
    let reduceMotion: Bool

    public init(pager: TabPager, slot: Int, pitch: CGFloat, reduceMotion: Bool) {
        self.pager = pager; self.slot = slot; self.pitch = pitch; self.reduceMotion = reduceMotion
    }

    public func body(content: Content) -> some View {
        let x = reduceMotion ? 0 : CGFloat(slot) * pitch
            + CGFloat(TabSwipe.capsuleOffset(pageOffset: Double(pager.offset), pageWidth: Double(pager.width), pitch: Double(pitch)))
        content
            .offset(x: x)
            .opacity(reduceMotion ? (slot == 0 ? 1 : 0) : 1)
    }
}

/// A panel pulled open by a finger and pushed shut (the iPad's tab overview
/// from the tab capsule): `AppState.PullMotion` on the display link. The
/// views read `progress` (0 shut … 1 open) and `shown`.
@MainActor @Observable public final class PullPresence {
    public private(set) var progress: CGFloat = 0
    /// Drawn at all: open, on its way, or under a finger.
    public private(set) var shown = false
    /// Open, or settling open.
    public private(set) var isOpen = false
    /// A release now picks what is under the finger.
    public private(set) var armed = false
    /// Times it opened (a selection tick each), and touches that caught its spring (diagnostics).
    public private(set) var opens = 0
    public private(set) var catches = 0

    /// Reduce Motion: it fades with the finger; a release or a key changes it at once (cross-fade).
    @ObservationIgnored public var reduceMotion: Bool {
        get { motion.reduceMotion }
        set { motion.reduceMotion = newValue }
    }
    @ObservationIgnored private var motion: PullMotion
    @ObservationIgnored private let link = FrameLink()
    /// Held while it moves (`LayoutRest`): a tab picked in it reports its size once it is at rest.
    @ObservationIgnored private var layoutHold: LayoutHold?

    public init(travel: CGFloat = 110) { motion = PullMotion(travel: Double(travel)) }

    /// The spring runs (a touch catches it).
    public var settling: Bool { motion.settling }
    /// A finger moves it now.
    public var tracking: Bool { motion.moving && !motion.settling }

    /// A finger came down (or its drag was recognised); `picks`: a release may pick what is under it.
    public func begin(picks: Bool = false) {
        link.stop()
        motion.begin(picks: picks)
        publish()
    }

    /// The finger moved `dx`, `dy` (down) from where it came down.
    public func change(dx: CGFloat = 0, dy: CGFloat) {
        motion.change(dx: Double(dx), dy: Double(dy))
        publish()
    }

    /// The finger lifted at `velocity` (points per second, down positive).
    @discardableResult public func end(velocity v: CGFloat) -> PullMotion.Release {
        let r = motion.end(velocity: Double(v))
        run()
        return r
    }

    /// Opens or shuts it with the spring (a tap, a key, a pick).
    public func set(open: Bool) {
        guard open != motion.isOpen || motion.moving else { return }
        link.stop()
        motion.set(open: open)
        run()
    }

    private func run() {
        if motion.settling {
            publish()
            link.start { [weak self] dt in self?.frame(dt) ?? true }
        } else {
            withAnimation(motion.reduceMotion ? .easeInOut(duration: 0.25) : nil) { publish() }
        }
    }

    private func frame(_ dt: Double) -> Bool {
        let done = motion.step(dt: dt)
        publish()
        return done
    }

    private func publish() {
        let p = CGFloat(motion.progress)
        if progress != p { progress = p }
        if shown != motion.shown { shown = motion.shown }
        if isOpen != motion.isOpen { isOpen = motion.isOpen }
        if armed != motion.armed { armed = motion.armed }
        if opens != motion.opens { opens = motion.opens }
        if catches != motion.catches { catches = motion.catches }
        layoutHold = LayoutRest.shared.held(layoutHold, while: motion.moving)
    }
}

/// The main content stepping back while a popup is in front (the iPhone's
/// pane screen) or the tab overview comes down (the iPad): a little smaller
/// and tilted away at the top, much subtler than a card carousel; Reduce
/// Motion: no 3D, a slight fade only.
public struct Recede: ViewModifier {
    let progress: CGFloat
    let reduceMotion: Bool

    public init(progress: CGFloat, reduceMotion: Bool) {
        self.progress = progress
        self.reduceMotion = reduceMotion
    }

    public func body(content: Content) -> some View {
        let p = Double(max(0, min(1, progress)))
        if reduceMotion {
            content.opacity(1.0 - 0.12 * p)
        } else {
            // (No clip or mask: a mask at rest would draw the live terminal and page offscreen.)
            content
                .scaleEffect(CGFloat(1.0 - 0.045 * p), anchor: .center)
                .rotation3DEffect(.degrees(4 * p), axis: (x: 1, y: 0, z: 0), anchor: .bottom, perspective: 0.5)
                .opacity(1 - 0.06 * p)
        }
    }
}
