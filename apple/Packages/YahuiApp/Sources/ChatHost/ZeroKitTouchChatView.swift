import CoreGraphics
import ZeroKitCore
#if os(iOS)
import AppState
import DesignSystem
import QuartzCore
import SwiftUI
import UIKit
import ZeroKitIOS
#endif

/// When a touch on the chat puts the keyboard away (the message box gives up the focus), as a tap on a
/// conversation does anywhere: a tap (lifted within the canvas's tap slop of where it came down, not cancelled,
/// no drag begun meanwhile) that stopped no moving scroll and came down on nothing that acts on a tap. A message's
/// body acts on none; a button, link, toggle or image does, and keeps the keyboard.
struct ZeroKitTouchKeyboardRule {
    /// The canvas's tap slop (pt): a touch that moves further is not a tap.
    static let slop: CGFloat = 8
    /// The touches down that may put the keyboard away, where each came down.
    private var downs: [ObjectIdentifier: CGPoint] = [:]

    /// A finger came down at `point`. `caught`: it stopped a moving scroll; `hit`: the role of the region under it.
    mutating func began(_ id: ObjectIdentifier, at point: CGPoint, caught: Bool, hit: AXRole?) {
        downs[id] = caught || hit.map(Self.acts) == true ? nil : point
    }

    /// A drag began: no touch down now is a tap.
    mutating func dragBegan() { downs.removeAll() }

    /// The touch lifted at `point` (or was cancelled): true when it puts the keyboard away.
    mutating func ended(_ id: ObjectIdentifier, at point: CGPoint, cancelled: Bool) -> Bool {
        guard let down = downs.removeValue(forKey: id), !cancelled else { return false }
        return hypot(point.x - down.x, point.y - down.y) <= Self.slop
    }

    /// The roles of the regions that act on a tap.
    static func acts(_ role: AXRole) -> Bool {
        switch role {
        case .button, .toggle, .tab, .slider, .popUpButton, .menu, .menuItem, .link, .image, .textField, .textArea, .searchField:
            true
        default:
            false
        }
    }
}

#if os(iOS)

/// A chat drawn by ZeroKit on touch: the library's canvas for one `ZeroKitChatController`, scrolled by the finger.
public struct ZeroKitTouchChatView: UIViewRepresentable {
    let controller: ZeroKitChatController
    let session: ChatSession?
    /// The pane's launch as JSON while an agent is being started.
    let launchJSON: String?
    let theme: Theme
    let showFrameRate: Bool
    /// Where the content starts, in the window (SwiftUI's global space): the bottom of the bars drawn over the
    /// view's top, the status bar's included. The view's own top safe area when that is lower; nil: only that.
    let contentTop: CGFloat?
    /// False for a pane drawn beside the shown one (the iPhone's tab pager): drawn, not touchable.
    let interactive: Bool

    public init(controller: ZeroKitChatController, session: ChatSession?, launchJSON: String?, theme: Theme,
                showFrameRate: Bool, contentTop: CGFloat? = nil, interactive: Bool = true) {
        self.controller = controller; self.session = session; self.launchJSON = launchJSON
        self.theme = theme; self.showFrameRate = showFrameRate; self.contentTop = contentTop; self.interactive = interactive
    }

    public func makeUIView(context: Context) -> ZeroKitTouchChatHostView { ZeroKitTouchChatHostView() }

    public func updateUIView(_ view: ZeroKitTouchChatHostView, context: Context) {
        view.isUserInteractionEnabled = interactive
        view.setIdentifier(interactive ? "pane.chat.zerokit" : "pane.chat.zerokit.neighbour")
        view.contentTop = contentTop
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

/// Holds the library's canvas (it fills this view, safe areas included: the content draws under the glass top bar
/// and starts below it, `contentTop`) and the pan that scrolls the chat. The canvas is suspended while the app is in
/// the background, where no GPU work is allowed: from did-enter-background to will-enter-foreground. While the app is
/// only inactive (Control Centre, a banner, the app switcher opening) it keeps drawing, so the last frame shown, which
/// the system's snapshot takes, is current. A tap on the chat puts the keyboard away (`ZeroKitTouchKeyboardRule`).
public final class ZeroKitTouchChatHostView: UIView {
    private let canvas: ZeroKitIOSCanvasView?
    private let adapter = ZeroKitTouchChatAdapter()
    private var observers: [NSObjectProtocol] = []
    #if DEBUG
    private let probe = ZeroKitTouchStateProbe()
    #endif

    /// Where the content starts in the window (`ZeroKitTouchChatView.contentTop`).
    var contentTop: CGFloat? {
        get { adapter.contentTop }
        set {
            guard adapter.contentTop != newValue else { return }
            adapter.contentTop = newValue
            canvas?.requestRender(immediateWake: true)
        }
    }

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
        adapter.view = canvas
        canvas.followSystemAppearance = false
        canvas.controller = adapter
        makeTransparent(canvas)
        insertSubview(canvas, at: 0)
        let pan = UIPanGestureRecognizer(target: adapter, action: #selector(ZeroKitTouchChatAdapter.onPan(_:)))
        pan.delegate = adapter
        pan.maximumNumberOfTouches = 1
        canvas.addGestureRecognizer(pan)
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

    func setIdentifier(_ id: String) {
        accessibilityIdentifier = id
        #if DEBUG
        probe.accessibilityIdentifier = id + ".state"
        #endif
    }

    func host(_ controller: ZeroKitChatController?, isLight: Bool) {
        guard let canvas else { return }
        if adapter.chat !== controller {
            if let old = adapter.chat, old.canvasHost === canvas { old.canvasHost = nil }
            adapter.chat = controller
        }
        if let controller, controller.canvasHost !== canvas { controller.canvasHost = canvas }
        if canvas.isLightMode != isLight { canvas.isLightMode = isLight }
    }

    /// Suspends the canvas (no frame, no GPU work; requests are dropped) or resumes it (one frame of the content now).
    /// A touch motion ends where it is on suspend, so it does not run on in the background and jump on return.
    private func setSuspended(_ suspended: Bool) {
        guard let canvas, canvas.isSuspended != suspended else { return }
        if suspended { adapter.chat?.stopTouchMotion() }
        #if DEBUG
        adapter.noteSuspended(suspended)
        #endif
        canvas.isSuspended = suspended
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        guard let canvas else { return }
        if canvas.frame != bounds { canvas.frame = bounds }
        makeTransparent(canvas)
    }

    /// The chat draws no background of its own (as on the Mac's glass plate): the pane's background shows through.
    private func makeTransparent(_ canvas: ZeroKitIOSCanvasView) {
        if canvas.isOpaque { canvas.isOpaque = false }
        if canvas.metalLayer.isOpaque { canvas.metalLayer.isOpaque = false }
        if canvas.metalLayer.backgroundColor != nil { canvas.metalLayer.backgroundColor = nil }
    }
}

/// The library's touch page controller over the chat controller: steps and draws it with the safe area (at the top,
/// down to `contentTop` at least) as content insets, and gives it taps, touches and the pan; a tap on nothing that
/// acts on it puts the keyboard away (`ZeroKitTouchKeyboardRule`). The canvas calls none of it while suspended.
@MainActor final class ZeroKitTouchChatAdapter: NSObject, ZeroKitIOSPageController, UIGestureRecognizerDelegate {
    weak var chat: ZeroKitChatController?
    /// The canvas, for its place in the window and its last scene (what a touch comes down on).
    weak var view: UIView?
    private var keyboard = ZeroKitTouchKeyboardRule()
    /// Where the content starts in the window: below the bars over the canvas's top, which its own safe area
    /// leaves out (they are SwiftUI's).
    var contentTop: CGFloat?
    #if DEBUG
    /// The last touch as the UI tests read it (`ZeroKitTouchStateProbe`).
    var lastDown = ""
    var lastUp = ""
    var taps = 0
    var droppedTaps = 0
    var lastSafeTop: CGFloat = 0
    /// Frames built (`buildScene`), how often the canvas was suspended, and the frame count and scroll position when
    /// it last was suspended and resumed.
    var frames = 0
    var suspends = 0
    var framesAtSuspend = -1
    var framesAtResume = -1
    var offsetAtSuspend: Float = -1

    func noteSuspended(_ on: Bool) {
        if on {
            suspends += 1
            framesAtSuspend = frames
            offsetAtSuspend = chat?.scroll.offset ?? -1
        } else {
            framesAtResume = frames
        }
    }
    #endif

    /// `contentTop` from the canvas's top (its place in the window now: the pager and a popup move it).
    var barsInset: CGFloat {
        guard let contentTop, let view, view.window != nil else { return 0 }
        return max(0, contentTop - view.convert(CGPoint.zero, to: nil).y)
    }

    private func setInsets(_ chat: ZeroKitChatController, _ safeArea: UIEdgeInsets) {
        #if DEBUG
        lastSafeTop = safeArea.top
        #endif
        chat.contentInsetTop = Float(max(safeArea.top, barsInset))
        chat.contentInsetBottom = Float(safeArea.bottom)
    }

    func step(dt: Float, viewportPt: CGSize, safeArea: UIEdgeInsets, now: CFTimeInterval) -> Bool {
        guard let chat else { return false }
        setInsets(chat, safeArea)
        return chat.step(dt: dt, viewportPt: viewportPt, now: now)
    }

    func buildScene(ctx: RenderContext, viewportPt: CGSize, safeArea: UIEdgeInsets, scale: Float, isLightMode: Bool,
                    activeTouchPt: CGPoint?, pressedID: String?) {
        guard let chat else { return }
        #if DEBUG
        frames += 1
        #endif
        setInsets(chat, safeArea)
        // A finger that stopped a moving scroll presses nothing.
        ctx.pressedElementID = chat.swallowsTouchTap ? nil : pressedID
        chat.buildScene(ctx: ctx, viewportPt: viewportPt, scale: scale, isLightMode: isLightMode,
                        hoveredID: nil, focusedID: nil, pointerPt: nil)
    }

    func handleTap(id: String, pointPt: CGPoint) {
        guard let chat else { return }
        guard chat.takeTouchTap() else {
            #if DEBUG
            droppedTaps += 1
            #endif
            return
        }
        #if DEBUG
        taps += 1
        #endif
        chat.handleAction(id: id, pointPt: pointPt, modifiers: [], clickCount: 1)
    }

    /// Every finger coming down (before any recogniser has decided): a moving scroll stops here.
    func handleTouchBegan(id: ObjectIdentifier, pointPt: CGPoint, time: CFTimeInterval) -> Bool {
        guard let chat else { return false }
        #if DEBUG
        let before = Self.describe(chat)
        #endif
        chat.touchBegan(now: CACurrentMediaTime())
        #if DEBUG
        lastDown = "\(before)>\(Self.describe(chat))"
        #endif
        // What the canvas takes the tap for: the region under the finger in the scene drawn.
        let hit = (view as? ZeroKitIOSCanvasView)?.lastScene?.hitTest(pointPt: pointPt)
        keyboard.began(id, at: pointPt, caught: chat.swallowsTouchTap, hit: hit?.role)
        // Claimed, so the lift is reported too.
        return true
    }

    func handleTouchEnded(id: ObjectIdentifier, pointPt: CGPoint, time: CFTimeInterval, cancelled: Bool) {
        guard let chat else { return }
        chat.touchEnded(now: CACurrentMediaTime())
        #if DEBUG
        lastUp = Self.describe(chat)
        #endif
        if keyboard.ended(id, at: pointPt, cancelled: cancelled) { view?.window?.endEditing(true) }
    }

    #if DEBUG
    /// `phase@offset` of the touch scroller.
    static func describe(_ chat: ZeroKitChatController) -> String {
        "\(chat.touchScroller.phase)@\(String(format: "%.1f", chat.scroll.offset))"
    }

    /// The UI tests' reading: the scroller now, the last touch-down (before>after) and lift, the taps acted on and
    /// dropped, the content's top inset, whether the chat follows the latest message, the canvas's frames and
    /// suspension (`noteSuspended`), the viewport's height, and the latest item's text (`lastItem`, its spaces as
    /// `_`).
    var debugState: String {
        guard let chat else { return "none" }
        return "now=\(Self.describe(chat)) max=\(String(format: "%.1f", chat.scroll.maxOffset)) down=\(lastDown) up=\(lastUp) "
            + "taps=\(taps) dropped=\(droppedTaps) insetTop=\(String(format: "%.1f", chat.contentInsetTop)) "
            + "safeTop=\(String(format: "%.1f", lastSafeTop)) contentTop=\(contentTop.map { String(format: "%.1f", $0) } ?? "nil") "
            + "viewTop=\(String(format: "%.1f", view?.convert(CGPoint.zero, to: nil).y ?? -1)) follow=\(chat.isAutoFollow ? 1 : 0) "
            + "suspended=\((view as? ZeroKitIOSCanvasView)?.isSuspended == true ? 1 : 0) frames=\(frames) "
            + "suspends=\(suspends) framesAtSuspend=\(framesAtSuspend) framesAtResume=\(framesAtResume) "
            + "offsetAtSuspend=\(String(format: "%.1f", offsetAtSuspend)) "
            + "viewHeight=\(String(format: "%.1f", view?.bounds.height ?? -1)) items=\(chat.timeline.orderedEntries.count) "
            + "lastItem=\(Self.oneWord(chat.timeline.orderedEntries.last?.rawMarkdown ?? ""))"
    }

    /// `s` as one word of the reading: whitespace as `_`.
    static func oneWord(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: "_")
    }
    #endif

    @objc func onPan(_ pan: UIPanGestureRecognizer) {
        guard let chat, let view = pan.view else { return }
        let now = CACurrentMediaTime()
        switch pan.state {
        case .began:
            keyboard.dragBegan()
            chat.touchPanBegan(fingerY: pan.translation(in: view).y, now: now)
        case .changed:
            chat.touchPanChanged(fingerY: pan.translation(in: view).y)
        case .ended:
            chat.touchPanEnded(fingerVelocityY: pan.velocity(in: view).y, now: now)
        case .cancelled, .failed:
            chat.touchPanEnded(fingerVelocityY: 0, now: now)
        default:
            break
        }
    }

    /// Vertical drags scroll the chat; sideways ones are left to what is around it (the tab pager). A touch at the
    /// screen's left edge waits for the back swipe (its delegate requires that of every other gesture there).
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return false }
        let v = pan.velocity(in: view)
        return abs(v.y) >= abs(v.x)
    }
}

#if DEBUG
/// The touch scroller's state for the UI tests (`ZeroKitTouchChatAdapter.debugState`), read when asked: an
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
