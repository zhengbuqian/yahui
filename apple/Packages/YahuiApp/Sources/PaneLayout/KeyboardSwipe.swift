#if os(iOS)
import UIKit
#endif
import AppState
import SwiftUI

extension View {
    /// Touch: a swipe down that starts on `content` (the focused plate's
    /// content, in the window's space) takes the docked keyboard down when the
    /// finger reaches it (`TouchLayout.swipeTakesKeyboardDown`). The swipe is
    /// watched beside every other gesture and never cancels one, so the
    /// terminal or the transcript scrolls as usual. Nothing on the Mac.
    func swipeDownTakesKeyboard(content: CGRect?) -> some View {
        #if os(iOS)
        return background(KeyboardSwipeInstaller())
            .onChange(of: content, initial: true) { _, r in KeyboardSwipe.shared.content = r }
            .onDisappear { KeyboardSwipe.shared.content = nil }
        #else
        return self
        #endif
    }
}

#if os(iOS)
/// One pan recognizer on the window, recognized together with every other.
@MainActor final class KeyboardSwipe: NSObject, UIGestureRecognizerDelegate {
    static let shared = KeyboardSwipe()

    /// The focused plate's content in the window's space; nil: no swipe takes the keyboard.
    var content: CGRect?
    private var start: CGPoint?
    private weak var window: UIWindow?

    func install(on window: UIWindow) {
        guard self.window !== window else { return }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        pan.delegate = self
        window.addGestureRecognizer(pan)
        self.window = window
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        guard let view = pan.view else { return }
        let p = pan.location(in: view)
        switch pan.state {
        case .began:
            let t = pan.translation(in: view)
            start = CGPoint(x: p.x - t.x, y: p.y - t.y)
        case .changed:
            guard let s = start, let content else { return }
            let rect = PaneGeometry.Rect(x: content.minX, y: content.minY, width: content.width, height: content.height)
            if TouchLayout.swipeTakesKeyboardDown(start: (Double(s.x), Double(s.y)), y: Double(p.y),
                                                  velocityY: Double(pan.velocity(in: view).y), content: rect,
                                                  keyboardTop: SoftwareKeyboard.shared.docked.map { Double($0.minY) }) {
                start = nil
                // Not the resign action sent to nil: a terminal performs no action but copy and paste, so it
                // went past the terminal up the responder chain and the keyboard stayed.
                view.endEditing(true)
            }
        default:
            start = nil
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// Puts `KeyboardSwipe`'s recognizer on the window this view is in.
private struct KeyboardSwipeInstaller: UIViewRepresentable {
    final class Probe: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { KeyboardSwipe.shared.install(on: window) }
        }
    }

    func makeUIView(context: Context) -> Probe {
        let v = Probe()
        v.isUserInteractionEnabled = false
        return v
    }

    func updateUIView(_ uiView: Probe, context: Context) {}
}
#endif
