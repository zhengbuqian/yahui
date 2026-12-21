#if os(iOS)
import AppState
import DesignSystem
import QuartzCore
import SwiftUI
import UIKit
import ZeroKitCore
import ZeroKitIOS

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
        view.host(controller, isLight: theme.appearance == .light)
        if changed { controller.requestRender(immediateWake: true) }
    }

    public static func dismantleUIView(_ view: ZeroKitTouchChatHostView, coordinator: ()) { view.host(nil, isLight: false) }
}

/// Holds the library's canvas (it fills this view, safe areas included: the content draws under the glass top bar
/// and starts below it, `contentTop`) and the pan that scrolls the chat. While the app is not active the controller
/// requests no renders and its touch motion is stopped.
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
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setAppActive(false) }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setAppActive(true) }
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
        if let controller, adapter.isActive, controller.canvasHost !== canvas { controller.canvasHost = canvas }
        if canvas.isLightMode != isLight { canvas.isLightMode = isLight }
    }

    private func setAppActive(_ active: Bool) {
        guard let canvas, adapter.isActive != active else { return }
        adapter.isActive = active
        guard let chat = adapter.chat else { return }
        if active {
            chat.canvasHost = canvas
            canvas.requestRender(immediateWake: true)
        } else {
            chat.stopTouchMotion()
            if chat.canvasHost === canvas { chat.canvasHost = nil }
        }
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
/// down to `contentTop` at least) as content insets, gives it taps, touches and the pan, and does nothing while the app is
/// not active.
@MainActor final class ZeroKitTouchChatAdapter: NSObject, ZeroKitIOSPageController, UIGestureRecognizerDelegate {
    weak var chat: ZeroKitChatController?
    var isActive = true
    /// The canvas, for its place in the window.
    weak var view: UIView?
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
        guard isActive, let chat else { return false }
        setInsets(chat, safeArea)
        return chat.step(dt: dt, viewportPt: viewportPt, now: now)
    }

    func buildScene(ctx: RenderContext, viewportPt: CGSize, safeArea: UIEdgeInsets, scale: Float, isLightMode: Bool,
                    activeTouchPt: CGPoint?, pressedID: String?) {
        guard let chat else { return }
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
        guard isActive, let chat else { return false }
        #if DEBUG
        let before = Self.describe(chat)
        #endif
        chat.touchBegan(now: CACurrentMediaTime())
        #if DEBUG
        lastDown = "\(before)>\(Self.describe(chat))"
        #endif
        // Claimed, so the lift is reported too.
        return true
    }

    func handleTouchEnded(id: ObjectIdentifier, pointPt: CGPoint, time: CFTimeInterval, cancelled: Bool) {
        guard let chat else { return }
        chat.touchEnded(now: CACurrentMediaTime())
        #if DEBUG
        lastUp = Self.describe(chat)
        #endif
    }

    #if DEBUG
    /// `phase@offset` of the touch scroller.
    static func describe(_ chat: ZeroKitChatController) -> String {
        "\(chat.touchScroller.phase)@\(String(format: "%.1f", chat.scroll.offset))"
    }

    /// The UI tests' reading: the scroller now, the last touch-down (before>after) and lift, the taps acted on and
    /// dropped, the content's top inset, and whether the chat follows the latest message.
    var debugState: String {
        guard let chat else { return "none" }
        return "now=\(Self.describe(chat)) max=\(String(format: "%.1f", chat.scroll.maxOffset)) down=\(lastDown) up=\(lastUp) "
            + "taps=\(taps) dropped=\(droppedTaps) insetTop=\(String(format: "%.1f", chat.contentInsetTop)) "
            + "safeTop=\(String(format: "%.1f", lastSafeTop)) contentTop=\(contentTop.map { String(format: "%.1f", $0) } ?? "nil") "
            + "viewTop=\(String(format: "%.1f", view?.convert(CGPoint.zero, to: nil).y ?? -1)) follow=\(chat.isAutoFollow ? 1 : 0)"
    }
    #endif

    @objc func onPan(_ pan: UIPanGestureRecognizer) {
        guard let chat, let view = pan.view else { return }
        let now = CACurrentMediaTime()
        switch pan.state {
        case .began:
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
        guard isActive, let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return false }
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
