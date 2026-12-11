#if os(iOS)
import AppState
import SwiftUI
import UIKit

// The exits every sheet and cover has on iPhone and iPad: its own visible Cancel, ✕ or Done; Esc
// and ⌘. with a hardware keyboard; and for a sheet a swipe down, which closes it unless that would
// lose typed input (then it asks first) or a submit is under way (then it stays).

extension View {
    /// Esc and ⌘. run `action`, the view's Cancel, ✕ or Done (`title` names it in the ⌘ list).
    public func closeKeys(_ title: String = L10n.t("common.cancel"), _ action: @escaping () -> Void) -> some View {
        background {
            ZStack {
                Button(title, action: action).keyboardShortcut(.cancelAction)
                Button(title, action: action).keyboardShortcut(".", modifiers: .command)
            }
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// A touch sheet: form-sized (on iPhone the system's full sheet), Esc and ⌘. cancel, and a swipe
    /// down follows `swipe` (`SheetSwipe.rule`). `cancel` is the sheet's own Cancel.
    public func touchSheet(swipe: SheetSwipe, cancel: @escaping () -> Void) -> some View {
        modifier(TouchSheetExits(swipe: swipe, cancel: cancel))
    }
}

private struct TouchSheetExits: ViewModifier {
    let swipe: SheetSwipe
    let cancel: () -> Void
    @State private var asking = false

    func body(content: Content) -> some View {
        content
            .closeKeys { if swipe != .holds { cancel() } }
            .presentationSizing(.form)
            .interactiveDismissDisabled(swipe != .closes)
            .background(DismissAttempt { if swipe == .asks { asking = true } }.allowsHitTesting(false))
            .confirmationDialog(L10n.t("sheet.discard.title"), isPresented: $asking, titleVisibility: .visible) {
                Button(L10n.t("sheet.discard.confirm"), role: .destructive, action: cancel)
                    .accessibilityIdentifier("sheet.discard")
                Button(L10n.t("sheet.discard.keep"), role: .cancel) {}
            }
    }
}

/// Tells when a swipe down was refused (`interactiveDismissDisabled`): UIKit reports the attempt to
/// the sheet's presentation controller delegate, which SwiftUI owns; this hooks in front of it and
/// passes everything on.
private struct DismissAttempt: UIViewRepresentable {
    let attempted: () -> Void

    func makeCoordinator() -> Proxy { Proxy() }

    func makeUIView(context: Context) -> Probe {
        let v = Probe()
        v.proxy = context.coordinator
        return v
    }

    func updateUIView(_ v: Probe, context: Context) {
        context.coordinator.attempted = attempted
        v.hook()
    }

    final class Probe: UIView {
        weak var proxy: Proxy?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            hook()
        }

        /// The presented controller this view is in, its delegate replaced by the proxy (again
        /// after SwiftUI sets its own).
        func hook() {
            guard window != nil, let proxy else { return }
            var r: UIResponder? = self
            while let next = r, !(next is UIViewController) { r = next.next }
            guard var vc = r as? UIViewController else { return }
            while let parent = vc.parent { vc = parent }
            guard vc.presentingViewController != nil, let pc = vc.presentationController else { return }
            if pc.delegate !== proxy {
                proxy.original = pc.delegate
                pc.delegate = proxy
            }
        }
    }

    @MainActor final class Proxy: NSObject, UIAdaptivePresentationControllerDelegate {
        var attempted: () -> Void = {}
        /// SwiftUI's own delegate, which gets every call.
        nonisolated(unsafe) weak var original: (any UIAdaptivePresentationControllerDelegate)?

        func presentationControllerDidAttemptToDismiss(_ p: UIPresentationController) {
            original?.presentationControllerDidAttemptToDismiss?(p)
            attempted()
        }

        nonisolated override func responds(to s: Selector!) -> Bool {
            super.responds(to: s) || (original?.responds(to: s) ?? false)
        }

        nonisolated override func forwardingTarget(for s: Selector!) -> Any? {
            original?.responds(to: s) == true ? original : super.forwardingTarget(for: s)
        }
    }
}
#endif
