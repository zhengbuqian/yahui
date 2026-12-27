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
/// `n=<samples> h=<window height> d=<duration>/<curve>;… s=<change>/<ms>/<field bottom>/<keyboard view top>/<announced top>;…`,
/// `d` what each frame change announced, `change` counting the frame changes of the motion.
@MainActor final class KeyboardMotionProbe: UIView {
    private static var shared: KeyboardMotionProbe?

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
        if superview !== window {
            window.addSubview(self)
            window.addSubview(announced)
            UIView.performWithoutAnimation { announced.frame = CGRect(x: 0, y: window.bounds.height, width: 0, height: 0) }
        }
        window.bringSubviewToFront(self)
        // The field the keyboard came up for, while it is on screen: a tap on the page that puts the keyboard away
        // makes the page's own view the first responder.
        if field?.window == nil || field?.isFirstResponder == false, let f = Self.find(in: window, { $0.isFirstResponder && !Self.inWebView($0) }) {
            field = f
        }
        let now = CACurrentMediaTime()
        if link == nil {
            samples = []
            announcements = []
            change = 0
            since = now
            let l = CADisplayLink(target: self, selector: #selector(tick))
            l.add(to: .main, forMode: .common)
            link = l
        }
        change += 1
        announcements.append(String(format: "%.3f/%u", duration, curve))
        sample(now)
        let top = min(window.bounds.height, window.convert(end, from: window.screen.coordinateSpace).minY)
        UIView.animate(withDuration: duration, delay: 0, options: UIView.AnimationOptions(rawValue: curve << 16)) {
            self.announced.frame = CGRect(x: 0, y: top, width: 0, height: 0)
        }
        until = now + 1.0
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        sample(now)
        if now > until {
            l.invalidate()
            link = nil
        }
    }

    /// A view's frame as drawn now, in `window`'s points.
    private func drawn(_ v: UIView, in window: UIWindow) -> CGRect? {
        guard let own = v.window else { return nil }
        let l = v.layer.presentation() ?? v.layer
        let r = l.convert(l.bounds, to: own.layer.presentation() ?? own.layer)
        return own === window ? r : window.convert(r, from: own)
    }

    private func sample(_ now: CFTimeInterval) {
        guard let window = Self.windows.first(where: \.isKeyWindow), samples.count < 300 else { return }
        let fieldBottom = field.flatMap { drawn($0, in: window)?.maxY }
        let keyboard = Self.windows.lazy.filter { $0 !== window }
            .compactMap { Self.find(in: $0) { NSStringFromClass(type(of: $0)) == "UIKeyboardItemContainerView" } }.first
        let view = keyboard.flatMap { drawn($0, in: window)?.minY }
        let f = { (v: CGFloat?) in v.map { String(format: "%.1f", $0) } ?? "-" }
        samples.append("\(change)/\(Int((now - since) * 1000))/\(f(fieldBottom))/\(f(view))/\(f(drawn(announced, in: window)?.minY))")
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
