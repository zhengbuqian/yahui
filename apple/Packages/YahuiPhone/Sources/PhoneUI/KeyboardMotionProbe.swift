#if os(iOS) && DEBUG
import QuartzCore
import UIKit

/// The UI tests' reading of the message box against the keyboard while the keyboard moves (debug builds with
/// `YAHUI_UITEST_KEYBOARD`): from each keyboard frame change, for a second after the last one, in every display frame,
/// the bottom of the field the keyboard came up for (the box's) and the keyboard's top, as drawn (their layers'
/// presentation, in the key window's points). The keyboard's top is read twice: the system's keyboard view in the app's
/// text effects window (`UIKeyboardItemContainerView`; `-` while there is none), and the frame each change announces,
/// moved with the duration and curve it announces (a view of no size, as the system moves the keyboard). A view of no
/// size in the key window gives the last motion as its accessibility value (`keyboard.motion`):
/// `n=<samples> h=<window height> d=<duration>/<curve>;… s=<change>/<ms>/<field bottom>/<keyboard view top>/<announced top>/<chat bottom>;…`,
/// `d` what each frame change announced, `change` counting the frame changes of the motion. A popup pulled out on the
/// pane screen (`watch()`, from the pull) is read the same way, for two seconds after the finger's last move: then the
/// field is the message box's (no keyboard is up), and with it the bottom of the shown chat as drawn (its ZeroKit view
/// or its page), which steps back with the content.
@MainActor final class KeyboardMotionProbe: UIView {
    private static var shared: KeyboardMotionProbe?

    /// A finger pulls a popup out on the pane screen, or let go of it: read the frames from now on.
    static func watch() { shared?.pullMoved() }

    static func startIfAsked() {
        guard shared == nil, ProcessInfo.processInfo.environment["YAHUI_UITEST_KEYBOARD"] != nil else { return }
        let probe = KeyboardMotionProbe()
        shared = probe
        NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { n in
            let end = n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
            let duration = n.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0
            let curve = n.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt ?? 0
            MainActor.assumeIsolated { probe.keyboardWillMove(end: end, duration: duration, curve: curve) }
        }
    }

    private var link: CADisplayLink?
    private var until: CFTimeInterval = 0
    private var since: CFTimeInterval = 0
    private var change = 0
    private weak var field: UIView?
    private weak var chat: UIView?
    private let announced = UIView()
    private var samples: [String] = []
    private var announcements: [String] = []

    private init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = "keyboard motion"
        accessibilityIdentifier = "keyboard.motion"
        announced.isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var accessibilityValue: String? {
        get {
            let h = Self.windows.first(where: \.isKeyWindow).map { String(format: "%.1f", $0.bounds.height) } ?? "-"
            return "n=\(samples.count) h=\(h) d=\(announcements.joined(separator: ";")) s=" + samples.joined(separator: ";")
        }
        set {}
    }

    private static var windows: [UIWindow] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
    }

    private func keyboardWillMove(end: CGRect?, duration: Double, curve: UInt) {
        guard let window = Self.windows.first(where: \.isKeyWindow), let end else { return }
        attach(to: window)
        // The field the keyboard came up for, while it is on screen: a tap on the page that puts the keyboard away
        // makes the page's own view the first responder.
        if field?.window == nil || field?.isFirstResponder == false, let f = Self.find(in: window, { $0.isFirstResponder && !Self.inWebView($0) }) {
            field = f
        }
        let now = CACurrentMediaTime()
        begin(now)
        change += 1
        announcements.append(String(format: "%.3f/%u", duration, curve))
        sample(now)
        let top = min(window.bounds.height, window.convert(end, from: window.screen.coordinateSpace).minY)
        UIView.animate(withDuration: duration, delay: 0, options: UIView.AnimationOptions(rawValue: curve << 16)) {
            self.announced.frame = CGRect(x: 0, y: top, width: 0, height: 0)
        }
        until = now + 1.0
    }

    private func attach(to window: UIWindow) {
        if superview !== window {
            window.addSubview(self)
            window.addSubview(announced)
            UIView.performWithoutAnimation { announced.frame = CGRect(x: 0, y: window.bounds.height, width: 0, height: 0) }
        }
        window.bringSubviewToFront(self)
    }

    /// A motion begins unless one is being read: the samples start again.
    private func begin(_ now: CFTimeInterval) {
        guard link == nil else { return }
        samples = []
        announcements = []
        change = 0
        since = now
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.add(to: .main, forMode: .common)
        link = l
    }

    private func pullMoved() {
        guard let window = Self.windows.first(where: \.isKeyWindow) else { return }
        attach(to: window)
        let now = CACurrentMediaTime()
        if link == nil {
            // The message box's field (the lowest text field on screen outside the chat) and the shown chat.
            field = Self.all(in: window) { $0 is UITextInput && !Self.inWebView($0) && !Self.inChat($0) && Self.onScreen($0, in: window) }
                .max { (drawn($0, in: window)?.maxY ?? 0) < (drawn($1, in: window)?.maxY ?? 0) }
            let page: AnyClass? = NSClassFromString("WKWebView")
            chat = Self.all(in: window) { v in
                (v.accessibilityIdentifier == "pane.chat.zerokit" || page.map { v.isKind(of: $0) } == true) && Self.onScreen(v, in: window)
            }.max { $0.bounds.width < $1.bounds.width }
            begin(now)
            change += 1
            sample(now)
        }
        until = max(until, now + 2.0)
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        sample(now)
        if now > until {
            l.invalidate()
            link = nil
        }
    }

    /// A view's frame as drawn now, in `window`'s points (nil while a layer on its way up was not drawn yet: a layer
    /// put in by a commit not shown yet has no presentation).
    private func drawn(_ v: UIView, in window: UIWindow) -> CGRect? {
        guard let own = v.window else { return nil }
        var up: CALayer? = v.layer
        while let l = up, l !== own.layer {
            if l.presentation() == nil { return nil }
            up = l.superlayer
        }
        let l = v.layer.presentation() ?? v.layer
        let r = l.convert(l.bounds, to: own.layer.presentation() ?? own.layer)
        return own === window ? r : window.convert(r, from: own)
    }

    private func sample(_ now: CFTimeInterval) {
        guard let window = Self.windows.first(where: \.isKeyWindow), samples.count < 600 else { return }
        let fieldBottom = field.flatMap { drawn($0, in: window)?.maxY }
        let keyboard = Self.windows.lazy.filter { $0 !== window }
            .compactMap { Self.find(in: $0) { NSStringFromClass(type(of: $0)) == "UIKeyboardItemContainerView" } }.first
        let view = keyboard.flatMap { drawn($0, in: window)?.minY }
        let f = { (v: CGFloat?) in v.map { String(format: "%.1f", $0) } ?? "-" }
        let chatBottom = chat.flatMap { drawn($0, in: window)?.maxY }
        samples.append("\(change)/\(Int((now - since) * 1000))/\(f(fieldBottom))/\(f(view))/\(f(drawn(announced, in: window)?.minY))/\(f(chatBottom))")
    }

    /// Inside the ZeroKit chat (its own text views are not the message box's field).
    private static func inChat(_ view: UIView) -> Bool {
        var v: UIView? = view
        while let u = v {
            if u.accessibilityIdentifier == "pane.chat.zerokit" { return true }
            v = u.superview
        }
        return false
    }

    /// Shown, and in the window's width as drawn (not a neighbour page of the tab pager).
    private static func onScreen(_ view: UIView, in window: UIWindow) -> Bool {
        var v: UIView? = view
        while let u = v {
            if u.isHidden || u.alpha < 0.01 { return false }
            v = u.superview
        }
        let r = view.convert(view.bounds, to: window)
        return r.width > 1 && r.midX > window.bounds.minX && r.midX < window.bounds.maxX
    }

    private static func all(in view: UIView, _ match: (UIView) -> Bool) -> [UIView] {
        (match(view) ? [view] : []) + view.subviews.flatMap { all(in: $0, match) }
    }

    private static func inWebView(_ view: UIView) -> Bool {
        var v: UIView? = view
        while let u = v {
            if NSStringFromClass(type(of: u)).hasPrefix("WK") { return true }
            v = u.superview
        }
        return false
    }

    private static func find(in view: UIView, _ match: (UIView) -> Bool) -> UIView? {
        if match(view) { return view }
        for s in view.subviews { if let r = find(in: s, match) { return r } }
        return nil
    }
}
#endif
