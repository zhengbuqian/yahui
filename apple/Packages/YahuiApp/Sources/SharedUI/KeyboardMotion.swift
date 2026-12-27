#if os(iOS)
import QuartzCore
import SwiftUI
import UIKit

/// The software keyboard's motion as a SwiftUI animation, from the curve and the duration its frame change announces
/// (`UIResponder.keyboardWillChangeFrameNotification`): a view laid out on the keyboard's edge from a published
/// keyboard frame is moved in a transaction with it, so it travels with the keyboard's top edge from the first frame to
/// the last. The keyboard's own curve is none of `UIView.AnimationCurve`'s: with it the keyboard moves as a critically
/// damped spring of its own, whatever duration is announced (0.383 s rising on an iPad, 0 put away with its key; the
/// same motion each time). That motion runs on the keyboard's clock (`KeyboardClock`), not from the frame SwiftUI
/// first draws it in: a busy main thread at the motion's start delays SwiftUI's first frame, not the keyboard. Another
/// curve moves for the duration announced, and at once when none is announced.
public enum KeyboardMotion {

    /// Asked as the keyboard's frame change is announced, in the same run of the main thread.
    @MainActor public static func animation(duration: Double, curve: Int) -> Animation? {
        switch curve {
        case UIView.AnimationCurve.easeInOut.rawValue: return duration > 0 ? .easeInOut(duration: duration) : nil
        case UIView.AnimationCurve.easeIn.rawValue: return duration > 0 ? .easeIn(duration: duration) : nil
        case UIView.AnimationCurve.easeOut.rawValue: return duration > 0 ? .easeOut(duration: duration) : nil
        case UIView.AnimationCurve.linear.rawValue: return duration > 0 ? .linear(duration: duration) : nil
        default: return Animation(KeyboardSpring(clock: .start(duration: duration, curve: curve)))
        }
    }
}

/// The keyboard's spring (measured in the Simulator, iPhone and iPad, rising and falling: a critically damped spring of
/// 0.267 s response is within 2 pt of the keyboard's top at every frame), on the keyboard's clock (`KeyboardClock`):
/// each frame takes the keyboard's progress at the time that frame is shown, so a frame SwiftUI draws late shows the
/// box where the keyboard is.
struct KeyboardSpring: CustomAnimation {
    let clock: KeyboardClock

    static let response = 0.267
    /// Past this the rest of the way is under a tenth of a point (`progress` > 0.9999).
    static let settled = 0.5

    static func progress(_ t: Double) -> Double {
        let w = 2 * Double.pi / response * max(0, t)
        return 1 - (1 + w) * exp(-w)
    }

    func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
        let t = clock.elapsed
        return t >= Self.settled ? nil : value.scaled(by: Self.progress(t))
    }

    static func == (a: KeyboardSpring, b: KeyboardSpring) -> Bool { a.clock === b.clock }
    func hash(into h: inout Hasher) { h.combine(ObjectIdentifier(clock)) }
}

/// The keyboard's clock for one motion. A view of no size in the key window is moved with the curve and duration the
/// change announced, in the same commit as the keyboard: its animation begins exactly where the keyboard's does. A
/// display link keeps the time of the frame being prepared (its target), which is the time the frame is shown at.
/// SwiftUI may evaluate the animation on its own render thread: the times are kept under a lock, and the marker is read
/// on the main thread only.
final class KeyboardClock: @unchecked Sendable {
    @MainActor private static let marker = UIView(frame: .zero)
    @MainActor private static var shown = false
    private struct Times { var begin: CFTimeInterval?; var target: CFTimeInterval?; var interval: CFTimeInterval = 1.0 / 60 }
    private let lock = NSLock()
    private var times = Times()
    private let announced = CACurrentMediaTime()
    private var link: CADisplayLink?  // on the main thread only

    @MainActor static func start(duration: Double, curve: Int) -> KeyboardClock {
        let clock = KeyboardClock()
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow)
        if let window, marker.superview !== window {
            marker.isUserInteractionEnabled = false
            marker.isHidden = true
            window.addSubview(marker)
        }
        shown.toggle()
        let y: CGFloat = shown ? 1 : 0
        UIView.animate(withDuration: duration, delay: 0, options: UIView.AnimationOptions(rawValue: UInt(curve) << 16)) {
            marker.frame = CGRect(x: 0, y: y, width: 0, height: 0)
        }
        let link = CADisplayLink(target: Tick(clock), selector: #selector(Tick.frame(_:)))
        link.add(to: .main, forMode: .common)
        clock.link = link
        return clock
    }

    /// Where the keyboard's motion is in the frame being prepared (0 until its commit).
    var elapsed: Double {
        if Thread.isMainThread { MainActor.assumeIsolated { readBegin() } }
        let t = lock.withLock { times }
        guard let begin = t.begin else { return 0 }
        // The display link's last target is the frame now on its way to the screen; SwiftUI's frame is the next one.
        // After the main thread was held up, the last target is old: the frame is the one after now.
        return max(t.target ?? 0, CACurrentMediaTime()) + t.interval - begin
    }

    @MainActor private func readBegin() {
        guard lock.withLock({ times.begin == nil }),
              let a = Self.marker.layer.animationKeys()?.first.flatMap({ Self.marker.layer.animation(forKey: $0) }), a.beginTime > 0
        else { return }
        let begin = Self.marker.layer.convertTime(a.beginTime, to: nil)
        lock.withLock { if times.begin == nil { times.begin = begin } }
    }

    @MainActor func frame(_ l: CADisplayLink) {
        // A change that gave the marker no animation at all (a turn of the device announces no motion the marker
        // takes) begins at its announcement; an animation not committed yet (frames may come before the keyboard's
        // commit) is waited for.
        readBegin()
        let marked = !(Self.marker.layer.animationKeys() ?? []).isEmpty
        let begin = lock.withLock {
            times.target = l.targetTimestamp
            times.interval = l.targetTimestamp - l.timestamp
            if times.begin == nil, !marked { times.begin = announced }
            return times.begin
        }
        if let begin, l.targetTimestamp - begin > KeyboardSpring.settled { l.invalidate(); link = nil }
    }

    /// The display link's target, holding the clock weakly. The main run loop calls it (the link is added there).
    @MainActor private final class Tick: NSObject {
        weak var clock: KeyboardClock?
        init(_ c: KeyboardClock) { clock = c }
        @objc func frame(_ l: CADisplayLink) {
            if let clock { clock.frame(l) } else { l.invalidate() }
        }
    }
}
#endif
