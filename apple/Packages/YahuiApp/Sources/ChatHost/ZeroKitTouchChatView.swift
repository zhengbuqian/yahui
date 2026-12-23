#if os(iOS)
import AppState
import DesignSystem
import QuartzCore
import SwiftUI
import UIKit
import ZeroKitCore
import ZeroKitIOS

/// A chat drawn by ZeroKit on touch: the library's canvas for one `ZeroKitChatController` under a scroll view that
/// scrolls it.
public struct ZeroKitTouchChatView: UIViewRepresentable {
    let controller: ZeroKitChatController
    let session: ChatSession?
    /// The pane's launch as JSON while an agent is being started.
    let launchJSON: String?
    let theme: Theme
    let showFrameRate: Bool
    /// False for a pane drawn beside the shown one (the iPhone's tab pager): drawn, not touchable.
    let interactive: Bool

    public init(controller: ZeroKitChatController, session: ChatSession?, launchJSON: String?, theme: Theme,
                showFrameRate: Bool, interactive: Bool = true) {
        self.controller = controller; self.session = session; self.launchJSON = launchJSON
        self.theme = theme; self.showFrameRate = showFrameRate; self.interactive = interactive
    }

    public func makeUIView(context: Context) -> ZeroKitTouchChatHostView { ZeroKitTouchChatHostView() }

    public func updateUIView(_ view: ZeroKitTouchChatHostView, context: Context) {
        view.isUserInteractionEnabled = interactive
        view.scrollsToTop = interactive
        view.setIdentifier(interactive ? "pane.chat.zerokit" : "pane.chat.zerokit.neighbour")
        let changed = controller.theme.id != theme.id || controller.showFrameRate != showFrameRate
        controller.theme = theme
        controller.showFrameRate = showFrameRate
        controller.attach(session: session, launchJSON: launchJSON)
        controller.hostComposer()
        view.host(controller, isLight: theme.appearance == .light)
        if changed { controller.requestRender(immediateWake: true) }
    }

    public static func dismantleUIView(_ view: ZeroKitTouchChatHostView, coordinator: ()) { view.host(nil, isLight: false) }
}


/// The chat on touch: the library's canvas, which fills this view and never moves (its safe areas are the content's
/// insets), and over it a transparent scroll view that owns the scrolling. The scroll view draws nothing: its content
/// is as tall as the conversation as the controller lays it out, and the canvas draws the conversation at each offset
/// it takes (`ZeroKitChatController.setExternalOffset`), past the ends while it rubber-bands. The system gives it the
/// finger, the deceleration, the rubber band, catching a motion with a touch, its scroll indicator and the status bar
/// tap to the start. Touches hit the scroll view (the canvas takes none); its coordinates are the content's, so the
/// scroll views over wide blocks and boxes are placed where those are drawn and move with it. Over the whole content
/// lies the conversation's text for the system's selection (`ZeroKitTouchTextView`), and the scroll views over wide
/// blocks and boxes are its subviews, so the selection's handles are dragged over them too.
/// The canvas is suspended while the app is in the background, where no GPU work is allowed: from did-enter-background
/// to will-enter-foreground. While the app is only inactive (Control Centre, a banner, the app switcher opening) it keeps
/// drawing, so the last frame shown, which the system's snapshot takes, is current.
public final class ZeroKitTouchChatHostView: UIView {
    private let canvas: ZeroKitIOSCanvasView?
    private let scrollView = ZeroKitChatScrollView()
    private let textView = ZeroKitTouchTextView(frame: .zero)
    private let adapter = ZeroKitTouchChatAdapter()
    private var observers: [NSObjectProtocol] = []
    #if DEBUG
    private let probe = ZeroKitTouchStateProbe()
    #endif

    init() {
        canvas = try? ZeroKitIOSCanvasView(frame: .zero)
        super.init(frame: .zero)
        backgroundColor = .clear
        accessibilityIdentifier = "pane.chat.zerokit"
        #if DEBUG
        probe.adapter = adapter
        addSubview(probe)
        #endif
        guard let canvas else { return }
        adapter.canvas = canvas
        adapter.scrollView = scrollView
        adapter.textView = textView
        textView.canvas = canvas
        textView.touches = adapter
        canvas.followSystemAppearance = false
        canvas.controller = adapter
        canvas.isUserInteractionEnabled = false
        makeTransparent(canvas)
        insertSubview(canvas, at: 0)
        scrollView.delegate = adapter
        scrollView.touchTarget = adapter
        scrollView.addSubview(textView)
        addSubview(scrollView)
        setSuspended(UIApplication.shared.applicationState == .background)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSuspended(true) }
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSuspended(false) }
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    /// Whether a status bar tap scrolls this chat: only the shown pane's (a neighbour in the tab pager does not), so
    /// one scroll view on screen does.
    var scrollsToTop: Bool {
        get { scrollView.scrollsToTop }
        set { if scrollView.scrollsToTop != newValue { scrollView.scrollsToTop = newValue } }
    }

    func setIdentifier(_ id: String) {
        accessibilityIdentifier = id
        #if DEBUG
        probe.accessibilityIdentifier = id + ".state"
        #endif
    }

    func host(_ controller: ZeroKitChatController?, isLight: Bool) {
        guard let canvas else { return }
        if let controller, controller.inputIdiom != .touch { controller.inputIdiom = .touch }
        if adapter.chat !== controller {
            if let old = adapter.chat, old.canvasHost === canvas { old.canvasHost = nil }
            adapter.chat = controller
            textView.chat = controller
            controller?.resetExternalScroll(to: Float(scrollView.contentOffset.y))
        }
        if let controller, controller.canvasHost !== canvas { controller.canvasHost = canvas }
        if canvas.isLightMode != isLight { canvas.isLightMode = isLight }
    }

    /// Suspends the canvas (no frame, no GPU work; requests are dropped) or resumes it (one frame of the content now).
    /// A motion of the scroll view ends where it is on suspend (within the ends), so it does not run on in the
    /// background and jump on return.
    private func setSuspended(_ suspended: Bool) {
        guard let canvas, canvas.isSuspended != suspended else { return }
        if suspended { adapter.stopMotion() }
        #if DEBUG
        adapter.noteSuspended(suspended)
        #endif
        canvas.isSuspended = suspended
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        if scrollView.frame != bounds { scrollView.frame = bounds }
        adapter.fitTextView()
        guard let canvas else { return }
        if canvas.frame != bounds { canvas.frame = bounds }
        makeTransparent(canvas)
        adapter.apply()
    }

    /// The chat draws no background of its own (as on the Mac's glass plate): the pane's background shows through.
    private func makeTransparent(_ canvas: ZeroKitIOSCanvasView) {
        if canvas.isOpaque { canvas.isOpaque = false }
        if canvas.metalLayer.isOpaque { canvas.metalLayer.isOpaque = false }
        if canvas.metalLayer.backgroundColor != nil { canvas.metalLayer.backgroundColor = nil }
    }
}

/// The conversation's scroll view, and those over a wide block (sideways) or a box that scrolls inside the
/// conversation (`zone`): transparent, set up as the system's own scroll views with nothing added, except that
/// touches reach the conversation's content at once (the pressed look has its own delay) and are also given to its
/// `touchTarget`, which taps with them. The system cancels a touch when a scroll view's pan begins.
///
/// A zone's scroll view lies in the conversation's text (`ZeroKitTouchTextView`) and is never the view a touch hits:
/// its touches are the text's, so the text's own gestures (the long press, the double tap, a handle's drag) begin over
/// it as anywhere else, and the conversation's scroll view taps with them. Its pan is the text's
/// (`ZeroKitTouchChatAdapter.placeZones` adds it there) and begins only for a finger that came down inside it.
final class ZeroKitChatScrollView: UIScrollView {
    weak var touchTarget: ZeroKitTouchChatAdapter?
    /// For a scroll view over a wide block or a box: the zone's id, and whether it scrolls sideways.
    var zone: (id: String, sideways: Bool)?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return zone != nil && hit === self ? superview : hit
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if zone != nil, gestureRecognizer === panGestureRecognizer, let text = gestureRecognizer.view as? ZeroKitTouchTextView {
            let down = text.touchDown ?? gestureRecognizer.location(in: text)
            guard frame.contains(down) else { return false }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentInsetAdjustmentBehavior = .never
        delaysContentTouches = false
        isAccessibilityElement = false
        // As the web chat on the phone: a drag leaves the keyboard; a tap on the conversation puts it away.
        keyboardDismissMode = .none
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchTarget?.touchesBegan(touches, in: self)
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchTarget?.touchesMoved(touches)
        super.touchesMoved(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        touchTarget?.touchesEnded(touches, cancelled: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        touchTarget?.touchesEnded(touches, cancelled: true)
    }
}

/// The library's touch page controller over the chat controller: steps and draws it with the safe area as content
/// insets, keeps the scroll views and the controller in step, and taps with the first finger: the region under it
/// pressed (`ZeroKitTouchPress`) and, lifted over it, acted on; a tap on nothing that acts on it puts the keyboard
/// away. A touch that stops a moving scroll presses and taps nothing. The canvas calls none of it while suspended.
@MainActor final class ZeroKitTouchChatAdapter: NSObject, ZeroKitIOSPageController, UIScrollViewDelegate {
    weak var chat: ZeroKitChatController?
    weak var canvas: ZeroKitIOSCanvasView?
    weak var scrollView: ZeroKitChatScrollView?
    /// The conversation's text for the system's selection, as large as the content; the zones' scroll views are in it.
    weak var textView: ZeroKitTouchTextView?
    /// The touch selection's change count when the first finger came down: a touch that made a selection taps
    /// nothing and leaves the keyboard alone.
    private var selectionAtDown = 0
    /// The scroll views are being set from the controller: their offsets are not the user's.
    private var applying = false
    /// The conversation's scroll view runs an animation of its own (the Latest pill, a status bar tap).
    private var animating = false
    /// The scroll views over the sideways zones and boxes drawn, by zone id.
    private var zones: [String: ZeroKitChatScrollView] = [:]
    /// The pressed look of the control under the first finger, that finger, and whether its lift as a tap puts the
    /// keyboard away.
    private var press = ZeroKitTouchPress()
    private var pressTouch: ObjectIdentifier?
    /// The first finger, while the chat has it.
    private weak var pressing: UITouch?
    /// Whether that finger has lifted: its lift is being recognised (a tap), not a held press.
    var fingerLifted: Bool {
        guard let t = pressing else { return false }
        return t.phase == .ended || t.phase == .cancelled
    }
    private var putsKeyboardAway = false
    #if DEBUG
    /// The UI tests' reading (`ZeroKitTouchStateProbe`): touches down, taps acted on and
    /// the last one's region, frames built and the canvas's suspension, the largest jump of the content on screen
    /// a shift made, and the scroll view's speed (pt/s) just before and after the last shift it took while decelerating.
    var downs = 0
    var taps = 0
    var lastTap = ""
    var lastSafeTop: CGFloat = 0
    var frames = 0
    var suspends = 0
    var framesAtSuspend = -1
    var framesAtResume = -1
    var offsetAtSuspend: CGFloat = -1
    var shiftsWhileDecelerating = 0
    var keptDecelerating = 0
    var speedBeforeShift: CGFloat = 0
    var speedAfterShift: CGFloat = 0
    var maxJump: Float = 0
    /// The furthest the conversation's scroll view went past its start and past its end.
    var pastStart: CGFloat = 0
    var pastEnd: CGFloat = 0
    private var sample: (y: CGFloat, t: CFTimeInterval, speed: CGFloat)?
    private var awaitingSpeedAfterShift = false
    /// Where a shift taken while decelerating put the offset, until the scroll view's next step from it.
    private var shiftedTo: CGFloat?
    /// The largest such next step: a speed's worth when the deceleration went on from the shifted offset.
    var stepAfterShift: CGFloat = 0
    private var lastTopRow: (id: String, top: Float, y: CGFloat)?
    private var appliedSinceFrame: CGFloat = 0

    func noteSuspended(_ on: Bool) {
        if on {
            suspends += 1
            framesAtSuspend = frames
            offsetAtSuspend = scrollView?.contentOffset.y ?? -1
        } else {
            framesAtResume = frames
        }
    }
    #endif

    private func setInsets(_ chat: ZeroKitChatController, _ safeArea: UIEdgeInsets) {
        #if DEBUG
        lastSafeTop = safeArea.top
        #endif
        chat.contentInsetTop = Float(safeArea.top)
        chat.contentInsetBottom = Float(safeArea.bottom)
    }

    func step(dt: Float, viewportPt: CGSize, safeArea: UIEdgeInsets, now: CFTimeInterval) -> Bool {
        guard let chat else { return false }
        setInsets(chat, safeArea)
        let moving = chat.step(dt: dt, viewportPt: viewportPt, now: now)
        apply()
        // The pressed look appearing or a tap's flash ending need frames of their own.
        return moving || press.changes(after: now)
    }

    func buildScene(ctx: RenderContext, viewportPt: CGSize, safeArea: UIEdgeInsets, scale: Float, isLightMode: Bool,
                    activeTouchPt: CGPoint?, pressedID: String?) {
        guard let chat else { return }
        setInsets(chat, safeArea)
        ctx.pressedElementID = press.pressed(at: CACurrentMediaTime())
        chat.buildScene(ctx: ctx, viewportPt: viewportPt, scale: scale, isLightMode: isLightMode,
                        hoveredID: nil, focusedID: nil, pointerPt: nil)
        apply()
        fitTextView()
        placeZones(chat)
        textView?.controllerDidDraw()
        #if DEBUG
        frames += 1
        noteContentPosition(chat)
        #endif
    }

    /// Taps come from the scroll views' touches (`touchesEnded`), not the canvas.
    func handleTap(id: String, pointPt: CGPoint) {}

    // MARK: Scroll views

    /// Applies what the controller changed to the conversation's scroll view, in the turn of the frame that drew it:
    /// the content's height and the offset the content moved it to, set as the bounds' origin, which leaves a
    /// running deceleration running; then an animation it asks for (the Latest pill, the end while following).
    func apply() {
        guard let chat, let sv = scrollView, sv.bounds.width > 0, let change = chat.takeExternalScrollChange() else { return }
        applying = true
        let size = CGSize(width: sv.bounds.width, height: CGFloat(change.contentHeight))
        if sv.contentSize != size { sv.contentSize = size }
        let y = CGFloat(change.offset)
        #if DEBUG
        let decelerating = sv.isDecelerating
        appliedSinceFrame += y - sv.bounds.origin.y
        #endif
        if sv.bounds.origin.y != y {
            #if DEBUG
            switch Self.shiftBy {
            case "contentOffset": sv.contentOffset.y = y
            case "setContentOffset": sv.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            default: sv.bounds.origin.y = y
            }
            #else
            sv.bounds.origin.y = y
            #endif
        }
        applying = false
        #if DEBUG
        if decelerating && change.shift != 0 {
            shiftsWhileDecelerating += 1
            if sv.isDecelerating { keptDecelerating += 1 }
            speedBeforeShift = sample?.speed ?? 0
            sample = nil
            awaitingSpeedAfterShift = true
            shiftedTo = y
        }
        #endif
        if let target = change.animateTo, abs(sv.contentOffset.y - CGFloat(target)) > 0.5, !sv.isTracking {
            animating = true
            sv.setContentOffset(CGPoint(x: 0, y: CGFloat(target)), animated: true)
            noteMotion()
        }
    }

    /// The text view covers the content (at least the view), in the content's coordinates.
    func fitTextView() {
        guard let sv = scrollView, let tv = textView else { return }
        let frame = CGRect(x: 0, y: 0, width: sv.bounds.width, height: max(sv.contentSize.height, sv.bounds.height))
        if tv.frame != frame { tv.frame = frame }
    }

    #if DEBUG
    /// How a shift is applied, for comparing (`YAHUI_UITEST_SHIFT_BY`: `contentOffset`, `setContentOffset`; else the
    /// bounds' origin).
    static let shiftBy = ProcessInfo.processInfo.environment["YAHUI_UITEST_SHIFT_BY"] ?? "bounds"
    #endif

    /// The scroll view's motion ends where it is, within the ends.
    func stopMotion() {
        guard let sv = scrollView else { return }
        let maxY = max(0, sv.contentSize.height - sv.bounds.height)
        animating = false
        sv.setContentOffset(CGPoint(x: 0, y: min(max(sv.contentOffset.y, 0), maxY)), animated: false)
        for z in zones.values { z.setContentOffset(z.contentOffset, animated: false) }
        noteMotion()
    }

    /// Tells the controller whether the conversation's scroll view moves. `fingerUp`: the finger has just lifted.
    private func noteMotion(fingerUp: Bool = false) {
        guard let chat, let sv = scrollView else { return }
        let moving = animating || sv.isDecelerating || (!fingerUp && (sv.isTracking || sv.isDragging))
        guard chat.isExternalScrollMoving != moving else { return }
        chat.isExternalScrollMoving = moving
        apply()
    }

    /// Scroll views over the sideways zones and boxes the frame drew, where they were drawn, in the text view over
    /// the conversation's content (its coordinates are the content's), each with its content's size and the offset the
    /// controller draws: the system scrolls them (axis lock, nesting, rubber band) and their offsets go to the controller.
    /// Their pans are the text view's: touches there are the text's (`ZeroKitChatScrollView`).
    private func placeZones(_ chat: ZeroKitChatController) {
        guard let sv = scrollView, let container = textView else { return }
        let top = sv.bounds.origin.y
        var seen = Set<String>()
        func place(_ id: String, sideways: Bool, _ rect: CGRect, extra: CGFloat, offset: CGFloat) {
            seen.insert(id)
            let child: ZeroKitChatScrollView
            if let z = zones[id] {
                child = z
            } else {
                child = ZeroKitChatScrollView()
                child.zone = (id, sideways)
                child.scrollsToTop = false
                child.delegate = self
                zones[id] = child
                container.addSubview(child)
                container.addGestureRecognizer(child.panGestureRecognizer)
            }
            let moving = child.isTracking || child.isDecelerating
            applying = true
            let frame = rect.offsetBy(dx: 0, dy: top)
            if child.frame != frame { child.frame = frame }
            let size = sideways ? CGSize(width: rect.width + extra, height: rect.height) : CGSize(width: rect.width, height: rect.height + extra)
            if child.contentSize != size { child.contentSize = size }
            if !moving {
                let at = min(max(offset, 0), extra)
                let point = sideways ? CGPoint(x: at, y: 0) : CGPoint(x: 0, y: at)
                if child.contentOffset != point { child.contentOffset = point }
                if at != offset {
                    if sideways { chat.setExternalZoneOffset(id, x: Float(at)) } else { chat.setExternalBoxOffset(id, y: Float(at)) }
                }
            }
            applying = false
        }
        for z in chat.horizontalZones where z.maxOffset > 1 {
            place(z.id, sideways: true, z.rect, extra: CGFloat(z.maxOffset), offset: CGFloat(chat.horizontalScrollOffset(for: z.id)))
        }
        for z in chat.nestedVerticalZones where z.maxOffsetY > 0.5 {
            place(z.id, sideways: false, z.rectPt, extra: CGFloat(z.maxOffsetY), offset: CGFloat(chat.nestedVerticalOffsets[z.id] ?? 0))
        }
        for (id, child) in zones where !seen.contains(id) && !child.isTracking && !child.isDecelerating {
            container.removeGestureRecognizer(child.panGestureRecognizer)
            child.removeFromSuperview()
            zones[id] = nil
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !applying, let chat, let sv = scrollView as? ZeroKitChatScrollView else { return }
        if let zone = sv.zone {
            if zone.sideways { chat.setExternalZoneOffset(zone.id, x: Float(sv.contentOffset.x)) } else { chat.setExternalBoxOffset(zone.id, y: Float(sv.contentOffset.y)) }
            return
        }
        #if DEBUG
        noteSpeed(sv)
        pastStart = max(pastStart, -sv.contentOffset.y)
        pastEnd = max(pastEnd, sv.contentOffset.y - (sv.contentSize.height - sv.bounds.height))
        #endif
        // The offset first: a change of motion applies the controller's change, which must already hold it. Only the
        // finger, its deceleration and the scroll view's own animations count as the reader's scroll; UIKit keeping
        // the offset in range as the view or the content changes size does not (it leaves following on).
        chat.setExternalOffset(Float(sv.contentOffset.y), byUser: sv.isTracking || sv.isDecelerating || animating)
        noteMotion()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        if scrollView === self.scrollView {
            animating = false
            noteMotion()
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if scrollView === self.scrollView { noteMotion(fingerUp: true) }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        if scrollView === self.scrollView { noteMotion(fingerUp: true) }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        guard scrollView === self.scrollView else { return }
        animating = false
        noteMotion(fingerUp: true)
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        guard scrollView === self.scrollView else { return false }
        animating = true
        noteMotion()
        return true
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
        guard scrollView === self.scrollView else { return }
        animating = false
        noteMotion(fingerUp: true)
    }

    // MARK: Taps

    /// A finger came down on `view` (the conversation's scroll view; the first finger only). It stopped a moving
    /// scroll when one moved until now (the conversation, or the zone it came down in): then it presses and taps nothing.
    func touchesBegan(_ touches: Set<UITouch>, in view: ZeroKitChatScrollView) {
        guard pressTouch == nil, let touch = touches.first, let canvas, let chat else { return }
        let zoneStopped = zones.values.contains { $0.isDecelerating && $0.bounds.contains(touch.location(in: $0)) }
        let stopped = chat.isExternalScrollMoving || animating || view.isDecelerating || zoneStopped
        let p = touch.location(in: canvas)
        let hit = stopped ? nil : canvas.lastScene?.hitTest(pointPt: p)
        pressTouch = ObjectIdentifier(touch)
        pressing = touch
        selectionAtDown = chat.touchSelectionGeneration
        press.down(hit?.id, at: CACurrentMediaTime())
        putsKeyboardAway = !stopped && !(hit.map { ZeroKitTouchTargets.acts($0.role) } ?? false)
        if stopped {
            animating = false
            noteMotion()
        }
        #if DEBUG
        downs += 1
        #endif
        chat.requestRender(immediateWake: true)
    }

    /// The pressing finger moved: off its control the press ends.
    func touchesMoved(_ touches: Set<UITouch>) {
        guard let canvas, let touch = touches.first(where: { ObjectIdentifier($0) == pressTouch }), press.held != nil else { return }
        press.over(canvas.lastScene?.hitTest(pointPt: touch.location(in: canvas))?.id)
    }

    /// The first finger lifted (or the system took it, as when a scroll begins): lifted over the region it pressed,
    /// it taps that; lifted on a region that acts on no tap (or none), the keyboard goes. A touch that selected text
    /// (the system's long press or double tap) does neither.
    func touchesEnded(_ touches: Set<UITouch>, cancelled: Bool) {
        guard let touch = touches.first(where: { ObjectIdentifier($0) == pressTouch }), let canvas, let chat else { return }
        pressTouch = nil
        pressing = nil
        let selected = chat.touchSelectionGeneration != selectionAtDown && chat.touchSelection != nil
        let away = putsKeyboardAway && !cancelled && !selected
        putsKeyboardAway = false
        noteMotion(fingerUp: true)
        if cancelled || selected {
            press.cancel()
        } else {
            let p = touch.location(in: canvas)
            if let id = press.lift(over: canvas.lastScene?.hitTest(pointPt: p)?.id, at: CACurrentMediaTime()) {
                #if DEBUG
                taps += 1
                lastTap = id
                #endif
                chat.handleAction(id: id, pointPt: p, modifiers: [], clickCount: 1)
                apply()
                // A control that acted ends the selection, as a tap elsewhere does.
                if chat.touchSelection != nil, textView?.isFirstResponder == true { _ = textView?.resignFirstResponder() }
            }
            // A message's body taps too (its region acts on none): the keyboard still goes.
            if away { canvas.window?.endEditing(true) }
        }
        chat.requestRender(immediateWake: true)
    }

    #if DEBUG
    /// The scroll view's speed from one offset to the next; the first speed after a shift taken while decelerating.
    private func noteSpeed(_ sv: UIScrollView) {
        let now = CACurrentMediaTime(), y = sv.contentOffset.y
        if let from = shiftedTo {
            stepAfterShift = max(stepAfterShift, abs(y - from))
            shiftedTo = nil
        }
        if let s = sample, now - s.t > 0.001 {
            let speed = (y - s.y) / CGFloat(now - s.t)
            sample = (y, now, speed)
            if awaitingSpeedAfterShift {
                speedAfterShift = speed
                awaitingSpeedAfterShift = false
            }
        } else if sample == nil {
            sample = (y, now, 0)
        }
    }

    /// How far the row in the middle of the view moved on screen from the frame before other than as the scroll view
    /// moved it (its own motion, less what shifts applied): a shift that kept the content in place adds nothing.
    private func noteContentPosition(_ chat: ZeroKitChatController) {
        guard let sv = scrollView else { return }
        let y = sv.bounds.origin.y
        // Following, the content moves to show the end on purpose: not measured.
        if chat.isAutoFollow {
            lastTopRow = nil
            appliedSinceFrame = 0
            return
        }
        if let last = lastTopRow, let top = chat.screenTop(ofRow: last.id) {
            let moved = Float(y - last.y - appliedSinceFrame)
            maxJump = max(maxJump, abs(top - last.top + moved))
        }
        appliedSinceFrame = 0
        lastTopRow = chat.rowOnScreen(atY: Float(sv.bounds.height / 2)).map { ($0.id, $0.top, y) }
    }

    /// The UI tests' reading (`key=value`, space-separated).
    var debugState: String {
        guard let chat, let sv = scrollView else { return "none" }
        func f(_ v: CGFloat) -> String { String(format: "%.1f", v) }
        func f(_ v: Float) -> String { String(format: "%.1f", v) }
        let zoneOffsets = zones.values.filter { $0.zone?.sideways == true }.map { "\($0.zone!.id)@\(f($0.contentOffset.x))" }.sorted()
        return "y=\(f(sv.contentOffset.y)) cy=\(f(chat.scroll.offset)) max=\(f(chat.scroll.maxOffset)) "
            + "h=\(f(sv.contentSize.height)) vh=\(f(sv.bounds.height)) track=\(sv.isTracking ? 1 : 0) dec=\(sv.isDecelerating ? 1 : 0) "
            + "anim=\(animating ? 1 : 0) moving=\(chat.isExternalScrollMoving ? 1 : 0) follow=\(chat.isAutoFollow ? 1 : 0) "
            + "downs=\(downs) taps=\(taps) lastTap=\(lastTap.isEmpty ? "none" : lastTap) "
            + "insetTop=\(f(chat.contentInsetTop)) safeTop=\(f(lastSafeTop)) "
            + "indicator=\(sv.showsVerticalScrollIndicator ? 1 : 0) stt=\(scrollsToTopViews) "
            + "suspended=\(canvas?.isSuspended == true ? 1 : 0) frames=\(frames) suspends=\(suspends) "
            + "framesAtSuspend=\(framesAtSuspend) framesAtResume=\(framesAtResume) offsetAtSuspend=\(f(offsetAtSuspend)) "
            + "shiftsDec=\(shiftsWhileDecelerating) keptDec=\(keptDecelerating) v0=\(f(speedBeforeShift)) v1=\(f(speedAfterShift)) step=\(f(stepAfterShift)) "
            + "drift=\(f(chat.maxAnchorDriftPt)) pastStart=\(f(pastStart)) pastEnd=\(f(pastEnd)) jump=\(f(maxJump)) items=\(chat.timeline.orderedEntries.count) hx=\(zoneOffsets.joined(separator: ",")) "
            + "lastItem=\(Self.oneWord(chat.timeline.orderedEntries.last?.rawMarkdown ?? "")) "
            + (textView?.debugState ?? "sel=none")
    }

    /// The scroll views in the window a status bar tap may scroll (`scrollsToTop`, shown): type, top and height.
    var scrollsToTopViews: String {
        guard let window = canvas?.window else { return "none" }
        var found: [String] = []
        func walk(_ v: UIView) {
            if let s = v as? UIScrollView, s.scrollsToTop, !s.isHidden, s.alpha > 0 {
                let f = s.convert(s.bounds, to: nil)
                let name = String(describing: type(of: s)).filter { !" ,<>".contains($0) }.prefix(32)
                found.append("\(name)@\(Int(f.minY))+\(Int(f.height))")
            }
            v.subviews.forEach(walk)
        }
        walk(window)
        return found.isEmpty ? "none" : found.joined(separator: ",")
    }

    /// `s` as one word of the reading: whitespace as `_`.
    static func oneWord(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: "_")
    }
    #endif
}

#if DEBUG
/// The chat's scroll state for the UI tests (`ZeroKitTouchChatAdapter.debugState`), read when asked: an
/// accessibility element of two points, not drawn and not touchable.
final class ZeroKitTouchStateProbe: UIView {
    weak var adapter: ZeroKitTouchChatAdapter?

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = "touch state"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var accessibilityValue: String? {
        get { adapter?.debugState }
        set {}
    }
}
#endif
#endif
