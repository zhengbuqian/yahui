import SwiftUI
#if os(iOS)
import AppState
import DesignSystem
import SharedUI
import UIKit
#endif

// Touch (iPad at regular width, the iPhone Duo laid flat): the window's sidebar is a glass card Yahui
// draws at the window's left edge (`TouchSidebarColumns`), holding the app's own Home
// (`MainWindow(shell:touchSidebar:)`), not the Mac sidebar. Beside the plates or over them by the
// window's width (`SidebarFit`), or floating over them (`SidebarForm`); its button is at the start of the tab row.

private struct SidebarOverlaysKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// The sidebar lies over the plates instead of beside them (a window too narrow for a plate beside it, or the
    /// floating form): a carried pane resting on a workspace's row closes it, so the drag goes on over the plates; a
    /// workspace picked in it closes it unless it floats (`sidebarFloats`).
    public var sidebarOverlays: Bool {
        get { self[SidebarOverlaysKey.self] }
        set { self[SidebarOverlaysKey.self] = newValue }
    }

    /// The sidebar floats over the plates (`SidebarForm.floating`): it stays while the user works in it, a workspace
    /// picked in it included.
    @Entry public var sidebarFloats = false
}

extension View {
    /// Touch: a touch that begins on this view keeps the floating sidebar (the sidebar's own button, wherever it
    /// stands in the detail; `FloatingSidebarWatch`). Nothing on the Mac.
    func keepsFloatingSidebar(_ id: String) -> some View {
        #if os(iOS)
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { FloatingSidebarWatch.shared.keep(id, $0) }
            .onDisappear { FloatingSidebarWatch.shared.keep(id, nil) }
        #else
        self
        #endif
    }

    #if os(iOS)
    /// Touch: the tab row, where a touch hides the floating sidebar when it ends (`FloatingSidebarHides.When`).
    func floatingSidebarRow() -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { FloatingSidebarWatch.shared.row = $0 }
            .onDisappear { FloatingSidebarWatch.shared.row = nil }
    }
    #endif
}

#if os(iOS)
/// Touch: where a panel at one of the window's side edges is on screen: `PanelMotion` run on a
/// display link (a touch that catches the spring needs the position on screen, which a SwiftUI
/// animation does not tell). The views read `shown` only in small modifiers, so a frame moves them
/// without asking for new bodies.
@MainActor @Observable final class EdgePanelSlide {
    /// The window edge the panel comes from.
    let edge: HorizontalEdge
    /// How far the panel moves between hidden and in place: its width and its inset from the edge.
    private(set) var travel: CGFloat

    /// How much of the panel is on screen: 0 hidden, 1 in place (a little more while pulled past it).
    private(set) var shown: CGFloat = 0
    /// The panel is in the window: some of it shows, a finger moves it, or the spring runs.
    private(set) var present = false
    /// A finger moves it, or the spring runs.
    private(set) var moving = false

    @ObservationIgnored private var motion: PanelMotion
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var lastFrame: CFTimeInterval = 0

    init(edge: HorizontalEdge, travel: CGFloat) {
        self.edge = edge
        self.travel = travel
        motion = PanelMotion(travel: Double(travel))
    }

    var dragging: Bool { motion.dragging }

    /// The panel has another width (the sidebar card beside a fold that divides the window): it stays as far in.
    func travels(_ t: CGFloat) {
        guard t != travel else { return }
        travel = t
        motion.travels(Double(t))
        publish()
    }
    /// Reduce Motion: the panel fades instead of sliding and goes to rest at once.
    var reduceMotion: Bool {
        get { motion.reduceMotion }
        set { motion.reduceMotion = newValue }
    }

    /// A finger came down: a running spring stops where it is.
    func begin() {
        stopLink()
        motion.begin()
        publish()
    }

    /// The finger moved `dx` points since it came down (negative: to the left).
    func change(_ dx: CGFloat) {
        motion.change(Double(edge == .trailing ? dx : -dx))
        publish()
    }

    /// The finger lifted at `velocity` (points per second, negative to the left); returns whether
    /// the panel settles in place.
    func end(velocity: CGFloat) -> Bool {
        let open = motion.end(velocity: Double(edge == .trailing ? velocity : -velocity))
        run()
        return open
    }

    /// The model's visibility changed (a button, the menu, a shortcut, a commit): to rest there.
    func set(open: Bool, animated: Bool) {
        motion.set(open: open, animated: animated)
        run()
    }

    private func run() {
        if motion.settling {
            publish()
            startLink()
        } else if motion.reduceMotion {
            withAnimation(.easeInOut(duration: DesignTokens.Motion.durBase)) { publish() }
        } else {
            publish()
        }
    }

    private func publish() {
        let s = CGFloat(motion.shown)
        if shown != s { shown = s }
        let p = motion.shown > 0 || motion.dragging || motion.settling
        if present != p { present = p }
        let m = motion.dragging || motion.settling
        if moving != m { moving = m }
    }

    private func startLink() {
        stopLink()
        lastFrame = CACurrentMediaTime()
        let l = CADisplayLink(target: Proxy(self), selector: #selector(Proxy.frame(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
    }

    fileprivate func frame(_ l: CADisplayLink) {
        let now = l.timestamp
        let dt = min(max(now - lastFrame, 1.0 / 240), 1.0 / 20)
        lastFrame = now
        if motion.step(dt: dt) { stopLink() }
        publish()
    }

    /// The display link holds its target strongly.
    @MainActor private final class Proxy: NSObject {
        weak var slide: EdgePanelSlide?
        init(_ s: EdgePanelSlide) { slide = s }
        @objc func frame(_ l: CADisplayLink) { slide?.frame(l) }
    }
}

/// Touch: the sidebar card's size.
enum TouchSidebar {
    /// The card's width in a window `window` points wide (`TouchSidebarWidth`).
    static func width(window: CGFloat) -> CGFloat {
        CGFloat(TouchSidebarWidth.card(window: Double(window), least: Double(DesignTokens.Layout.touchSidebarMinWidth),
                                       most: Double(DesignTokens.Layout.touchSidebarWidth)))
    }
    /// The widest card, until the window's width is known.
    static var widest: CGFloat { DesignTokens.Layout.touchSidebarWidth }
    /// The room a card `width` wide takes beside the plates: its width and its gap to the window's edge.
    static func travel(_ width: CGFloat) -> CGFloat { width + DesignTokens.Layout.macSidebarInset }
}

/// The card's first row, the search field (PhoneUI's `SidebarSearchField`): its height and the gap over it. The card
/// lines that row up with the band beside the system's status items (`ScreenPlaces.TopBand.raise`).
public enum SidebarSearchRow {
    public static let height = 44.0
    public static let above = 12.0
}

extension EnvironmentValues {
    /// How far above the safe area's top the card's content begins (the band beside the status items,
    /// `SidebarCard.contentRaise`): its first screen begins that far above the safe area's top. Nil: it keeps the safe
    /// area.
    @Entry public var sidebarContentRaise: Double?
}

/// Touch: the window's detail (tab row, plates, inspector) and the sidebar card at its left edge.
///
/// The card is the plates' glass at their radius, as wide as the window's width gives (`TouchSidebarWidth`), the gap from the
/// window's top, left and bottom edges, so it ends where the plates and the inspector end. Beside
/// the plates (`SidebarForm.beside`) the detail gives up its room and follows the card as it
/// comes and goes; its size is reported once the card rests (`SidebarRoom`). Over the
/// plates the detail stays where it is, and the card has the deeper shadow and its passing exits:
/// a tap outside it, a swipe to the left that follows the finger, Esc and ⌘. with a hardware
/// keyboard, and a workspace picked in it (`sidebarOverlays`). Floating, the plates stay where they are, the tab row
/// starts where the card ends (`SidebarTabRowRoom`), the card has the deeper shadow and the swipe, stays while the user
/// works in it and hides when a touch begins on the detail (on the tab row as it ends) or a key is typed into a pane,
/// which still act (`FloatingSidebarWatch`). While hidden, a swipe from the
/// window's left edge brings it in with the finger (`SidebarEdgeSwipe`).
struct TouchSidebarColumns<Detail: View>: View {
    let shell: Shell
    let sidebar: AnyView
    let slide: EdgePanelSlide
    let form: SidebarForm
    /// The card's width and the room it takes beside the plates: the window's (`TouchSidebarWidth`), or a half of a
    /// window its fold divides (`SidebarHalves`).
    var cardWidth = TouchSidebar.widest
    var room = TouchSidebar.travel(TouchSidebar.widest)
    @ViewBuilder let detail: () -> Detail
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let model = shell.model
        ZStack(alignment: .topLeading) {
            detail()
                .modifier(SidebarRoom(slide: slide, room: CGFloat(form.platesRoom(Double(room)))))
                .modifier(FloatingSidebarDetail(shell: shell, on: form == .floating))
                .overlay {
                    if form.passing && model.window.sidebarVisible {
                        // Not a second Hide Sidebar for VoiceOver: the card has the escape gesture.
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { model.window.sidebarVisible = false }
                            .gesture(SidebarPan(opening: false, slide: slide) { open in
                                if !open { model.window.sidebarVisible = false }
                            })
                            .accessibilityHidden(true)
                            .debugFrame("sidebar-outside")
                    }
                }
            if slide.present {
                SidebarCard(shell: shell, sidebar: sidebar, slide: slide, form: form, width: cardWidth)
            }
        }
        .onChange(of: cardWidth, initial: true) { _, w in slide.travels(TouchSidebar.travel(w)) }
        .onChange(of: reduceMotion, initial: true) { _, r in slide.reduceMotion = r }
        .onChange(of: model.window.sidebarVisible, initial: true) { old, v in slide.set(open: v, animated: old != v) }
    }
}

/// The detail beside the card: its room times how much of the card is in (`SidebarFit.inset`). Over
/// the plates the room is 0: nothing moves. While the card moves beside the plates (a finger, the
/// spring) the layout is held: the pane area's size is reported once the card is at rest.
private struct SidebarRoom: ViewModifier {
    let slide: EdgePanelSlide
    let room: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(.leading, SidebarFit.inset(room: Double(room), shown: Double(slide.shown)))
            .holdsLayout(room > 0 && slide.moving)
    }
}

/// Touch: the tab row's own room at its leading edge: the card's (`SidebarForm.tabRowRoom`) times how much of the card
/// is in, so the row starts where the floating card ends and follows it as it comes and goes, the sidebar's button
/// beside it (the inspector's panel and the row's end: `InspectorTabRowRoom`).
struct SidebarTabRowRoom: ViewModifier {
    let slide: EdgePanelSlide?
    let room: CGFloat

    func body(content: Content) -> some View {
        content.padding(.leading, slide.map { CGFloat(SidebarFit.inset(room: Double(room), shown: Double($0.shown))) } ?? 0)
    }
}

/// Touch, the floating card's detail: its frame for `FloatingSidebarWatch`, the watch on the window, and what it hides
/// while the card floats (the model's visibility; nothing while the card has another form or this layout is gone). The
/// system's bar on a side (the window's buttons in it, `ScreenPlaces.WindowBar`) keeps the card wherever the detail ends.
private struct FloatingSidebarDetail: ViewModifier {
    let shell: Shell
    let on: Bool
    @Environment(\.screenPlaces) private var places

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { FloatingSidebarWatch.shared.detail = $0 }
            .onChange(of: places.sideBar?.frame, initial: true) { _, f in FloatingSidebarWatch.shared.keep("sideBar", f) }
            .background { if on { FloatingSidebarWatch.Installer().accessibilityHidden(true) } }
            .onChange(of: on, initial: true) { _, on in watch(on) }
            .onDisappear { FloatingSidebarWatch.shared.hide = nil }
    }

    private func watch(_ on: Bool) {
        guard on else { FloatingSidebarWatch.shared.hide = nil; return }
        let model = shell.model
        FloatingSidebarWatch.shared.hide = {
            if model.window.sidebarVisible { model.window.sidebarVisible = false }
        }
    }
}

/// Touch, the floating sidebar: what hides it by itself (`FloatingSidebarHides`). A touch that begins on the window's
/// detail (the tab row, the plates, the inspector) outside the card and the sidebar's button, as it begins (on the tab
/// row as it ends), and a key typed into a pane (`PadKeyMonitor.passedOn`). Neither is taken: the touch goes on to what
/// it began on (the first tap on a plate focuses it, a tap on a tab selects it), the key to the pane. What is presented
/// over the window (a sheet, a popover, a menu, an alert) is not the detail: a touch there keeps it, also where it lies
/// over the plates. One recognizer on the window that only watches (`TouchSpy`: it never recognizes, cancels or delays
/// a touch).
@MainActor final class FloatingSidebarWatch {
    static let shared = FloatingSidebarWatch()

    /// Set while the card floats: hides it.
    var hide: (@MainActor () -> Void)?
    /// The detail's frame in the window's coordinates.
    var detail: CGRect?
    /// The tab row's frame in the window's coordinates (`floatingSidebarRow`).
    var row: CGRect?
    /// Where a touch keeps the card, in the window's coordinates: the card, the sidebar's button (`keepsFloatingSidebar`).
    private var kept: [String: CGRect] = [:]
    /// The touch on the tab row that hides the card when it ends.
    private var pending: ObjectIdentifier?
    private weak var window: UIWindow?

    func keep(_ id: String, _ frame: CGRect?) { kept[id] = frame }

    func install(on window: UIWindow) {
        guard self.window !== window else { return }
        window.addGestureRecognizer(TouchSpy { [weak self] t in self?.seen(t) })
        self.window = window
        PadKeyMonitor.passedOn = { [weak self] key in self?.typed(key) }
    }

    private func seen(_ t: UITouch) {
        switch t.phase {
        case .began: began(t)
        case .ended:
            guard pending == ObjectIdentifier(t) else { return }
            pending = nil
            hide?()
        default: break
        }
    }

    private func began(_ t: UITouch) {
        pending = nil
        guard let hide, let window = t.window, let detail, let root = window.rootViewController,
              root.presentedViewController == nil, t.view?.isDescendant(of: root.view) == true else { return }
        let p = t.location(in: window)
        switch FloatingSidebarHides.touch(x: Double(p.x), y: Double(p.y), detail: Self.rect(detail),
                                          kept: kept.values.map(Self.rect), row: row.map(Self.rect)) {
        case .never: break
        case .now: hide()
        case .whenItEnds: pending = ObjectIdentifier(t)
        }
    }

    private func typed(_ key: UIKey) {
        guard let hide else { return }
        if FloatingSidebarHides.key(usage: key.keyCode.rawValue, command: key.modifierFlags.contains(.command),
                                    paneHolds: KeyboardHandoff.paneHolds) {
            hide()
        }
    }

    private static func rect(_ r: CGRect) -> PaneGeometry.Rect {
        PaneGeometry.Rect(x: Double(r.minX), y: Double(r.minY), width: Double(r.width), height: Double(r.height))
    }

    /// Puts the watch's recognizer on the window this view is in.
    struct Installer: UIViewRepresentable {
        final class Probe: UIView {
            override func didMoveToWindow() {
                super.didMoveToWindow()
                if let window { FloatingSidebarWatch.shared.install(on: window) }
            }
        }

        func makeUIView(context: Context) -> Probe {
            let v = Probe()
            v.isUserInteractionEnabled = false
            return v
        }

        func updateUIView(_ v: Probe, context: Context) {}
    }
}

private struct SidebarCard: View {
    let shell: Shell
    let sidebar: AnyView
    let slide: EdgePanelSlide
    let form: SidebarForm
    let width: CGFloat

    @Environment(\.screenPlaces) private var places

    private typealias Layout = DesignTokens.Layout
    private var model: AppModel { shell.model }

    /// Where the system leaves a band beside its status items at the top (the inner screen held tall): how far above
    /// the safe area's top the content begins, so that its search field stands in that band, level with the status
    /// items, instead of under the band's empty room. Only while the card ends left of the band's end; the band starts
    /// clear of the display's rounded corner, and the field is further in. Nil: the content keeps the safe area.
    private var contentRaise: Double? {
        guard let band = places.topBand, Layout.macSidebarInset + width <= band.frame.maxX else { return nil }
        return band.raise(row: SidebarSearchRow.height, above: SidebarSearchRow.above)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DesignTokens.Radius.plate, style: .continuous)
        let over = form.liesOver
        sidebar
            .environment(\.sidebarOverlays, over)
            .environment(\.sidebarFloats, form == .floating)
            .environment(\.sidebarContentRaise, contentRaise)
            .frame(width: width)
            .frame(maxHeight: .infinity)
            .clipShape(shape)
            .background { Color.clear.yahuiSurface(.plate, in: shape).yahuiShadow(over ? .toast : .plate) }
            // Esc and ⌘. (it holds the keyboard while it is open over the plates for a moment), and VoiceOver's escape
            // gesture. Floating, the keyboard stays where it is: a key typed into a pane hides it.
            .background {
                if form.passing && model.window.sidebarVisible {
                    KeyHolder(title: L10n.t("menu.hideSidebar")) { model.window.sidebarVisible = false }
                        .frame(width: 1, height: 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .gesture(SidebarPan(opening: false, enabled: over, slide: slide) { open in
                if !open { model.window.sidebarVisible = false }
            })
            .accessibilityElement(children: .contain)
            .accessibilityAction(.escape) { if over { model.window.sidebarVisible = false } }
            .accessibilityIdentifier("sidebar.\(form.rawValue)")
            .debugFrame("sidebar-card")
            .padding([.leading, .top, .bottom], Layout.macSidebarInset)
            // A touch that begins on it, its gap to the window's edges included, keeps it floating (where it is drawn:
            // inside its slide's offset).
            .keepsFloatingSidebar("card")
            // The card's frame from the window's edges; its content keeps the safe area (the window
            // controls and the status bar at the top, the home indicator at the bottom), save the band beside the status
            // items (`contentRaise`).
            .ignoresSafeArea(.container, edges: [.top, .bottom, .leading])
            .modifier(CardSlot(slide: slide))
    }
}

/// The card at its place less the part not yet in (or, with Reduce Motion, faded by that part).
private struct CardSlot: ViewModifier {
    let slide: EdgePanelSlide
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let s = slide.shown
        content
            .offset(x: reduceMotion ? 0 : -(1 - s) * slide.travel)
            .opacity(reduceMotion ? min(1, s) : 1)
    }
}

/// Touch: the strip at the pane area's left edge that brings the hidden sidebar in with the finger.
struct SidebarEdgeSwipe: ViewModifier {
    let shell: Shell
    let slide: EdgePanelSlide?

    /// The plates' outer gap and their content inset, short of the plate header's controls.
    static let edge: CGFloat = 16

    func body(content: Content) -> some View {
        let model = shell.model
        content.overlay(alignment: .leading) {
            if let slide, !model.window.sidebarVisible {
                Color.clear
                    .frame(width: Self.edge)
                    .contentShape(Rectangle())
                    .gesture(SidebarPan(opening: true, slide: slide) { open in
                        if open { model.window.sidebarVisible = true }
                    })
                    .accessibilityHidden(true)
                    .debugFrame("sidebar-edge")
            }
        }
    }
}

/// A horizontal swipe that moves the sidebar card with the finger: to the right from the window's
/// edge (opening), to the left on the card or beside it (closing). Its first movement decides
/// whether it is one (a scroll is not); it can turn back midway, and a release settles by position
/// or speed, `settled` hearing where it went. A list row's own swipe (its actions) keeps a swipe
/// that starts on the row, and so does a row that scrolls sideways (the filter chips when they do not fit).
/// A UIKit recognizer for those rules: a SwiftUI drag cannot wait for the list's swipe to fail.
private struct SidebarPan: UIGestureRecognizerRepresentable {
    let opening: Bool
    var enabled = true
    let slide: EdgePanelSlide
    let settled: (Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let r = UIPanGestureRecognizer()
        r.maximumNumberOfTouches = 1
        r.delegate = context.coordinator
        updateUIGestureRecognizer(r, context: context)
        return r
    }

    func updateUIGestureRecognizer(_ r: UIPanGestureRecognizer, context: Context) {
        context.coordinator.opening = opening
        context.coordinator.enabled = enabled
    }

    func handleUIGestureRecognizerAction(_ r: UIPanGestureRecognizer, context: Context) {
        let dx = r.translation(in: r.view).x
        switch r.state {
        case .began:
            slide.begin()
            slide.change(dx)
        case .changed:
            slide.change(dx)
        case .ended:
            settled(slide.end(velocity: r.velocity(in: r.view).x))
        case .cancelled, .failed:
            if slide.dragging { settled(slide.end(velocity: 0)) }
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var opening = false
        var enabled = true

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard enabled, let pan = g as? UIPanGestureRecognizer else { return false }
            let t = pan.translation(in: pan.view)
            let d = t == .zero ? pan.velocity(in: pan.view) : t
            return abs(d.x) > abs(d.y) && (opening ? d.x > 0 : d.x < 0)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
            if String(describing: type(of: other)).contains("SwipeAction") { return true }
            guard let s = other.view as? UIScrollView, other === s.panGestureRecognizer else { return false }
            return s.contentSize.width > s.bounds.width + 1
        }
    }
}
#endif
