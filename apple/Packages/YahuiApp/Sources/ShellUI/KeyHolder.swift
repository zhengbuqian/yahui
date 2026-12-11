#if os(iOS)
import AppState
import PaneLayout
import SwiftUI
import UIKit

/// Esc and ⌘. for a passing panel over the plates (the tab overview). While it is on screen it holds the
/// keyboard, as a popover does: a terminal under it would take the keys otherwise. When it goes, the
/// keyboard goes back to what had it, if that is still in the window and `givesBack()` (asked then) says so.
/// It never raises the software keyboard itself: it has no input view, so while it holds the keyboard
/// the software one is down, and it comes back only with what had it.
struct KeyHolder: UIViewRepresentable {
    let title: String
    var givesBack: () -> Bool = { true }
    let close: () -> Void

    func makeUIView(context: Context) -> HolderView {
        let v = HolderView()
        updateUIView(v, context: context)
        return v
    }

    func updateUIView(_ v: HolderView, context: Context) {
        v.title = title
        v.close = close
        v.givesBack = givesBack
    }

    static func dismantleUIView(_ v: HolderView, coordinator: ()) { v.release() }

    final class HolderView: UIView {
        var title = ""
        var close: () -> Void = {}
        var givesBack: () -> Bool = { true }
        private weak var previous: UIResponder?
        private var holding = false
        /// A pane's terminal or chat page held the keyboard when this view took it.
        private var fromPane = false

        override var canBecomeFirstResponder: Bool { true }

        override var keyCommands: [UIKeyCommand]? {
            let esc = UIKeyCommand(title: title, action: #selector(closeKey), input: UIKeyCommand.inputEscape)
            esc.wantsPriorityOverSystemBehavior = true
            return [esc, UIKeyCommand(title: title, action: #selector(closeKey), input: ".", modifierFlags: .command)]
        }

        @objc private func closeKey() { close() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return release() }
            // Over the plates: no pinch reaches them meanwhile.
            PlatePinch.shared.cover(self)
            Task { @MainActor [weak self] in
                guard let self, self.window != nil, !self.holding else { return }
                self.previous = FirstResponder.current
                self.fromPane = KeyboardHandoff.paneHolds
                self.holding = self.becomeFirstResponder()
            }
        }

        /// Lets the keyboard go. Taken from a pane: to the focused pane's view, wherever the focus went
        /// meanwhile. Otherwise back to what had it before, if that is still on screen and `givesBack()`.
        func release() {
            guard holding else { return }
            holding = false
            let back = givesBack()
            if isFirstResponder { resignFirstResponder() }
            if fromPane {
                KeyboardHandoff.passOn()
            } else if back, let p = previous, p !== self, (p as? UIView)?.window != nil {
                p.becomeFirstResponder()
            }
        }
    }
}

/// The window's first responder (UIKit has no getter): the responder a nil-targeted action reaches.
@MainActor enum FirstResponder {
    fileprivate static weak var found: UIResponder?

    static var current: UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.yahuiFindFirstResponder), to: nil, from: nil, for: nil)
        return found
    }
}

extension UIResponder {
    @objc fileprivate func yahuiFindFirstResponder() { FirstResponder.found = self }
}
#endif
