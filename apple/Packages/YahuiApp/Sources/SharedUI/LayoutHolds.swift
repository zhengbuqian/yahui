import AppState
import SwiftUI
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

// The motions views run hold the layout (`LayoutRest`) while they run, so no terminal size is
// reported until the layout is at rest.

extension View {
    /// Holds the layout while `active` (a finger or the pointer moving something): released when
    /// it turns false or the view leaves.
    public func holdsLayout(_ active: Bool) -> some View { modifier(LayoutHolder(active: active)) }
}

private struct LayoutHolder: ViewModifier {
    let active: Bool
    @State private var hold: LayoutHold?

    func body(content: Content) -> some View {
        content
            .onAppear { take(active) }
            .onChange(of: active) { _, a in take(a) }
            .onDisappear { take(false) }
    }

    private func take(_ on: Bool) {
        let h = LayoutRest.shared.held(hold, while: on)
        if h !== hold { hold = h }
    }
}

extension LayoutRest {
    /// A pointer button is down (the Mac: a divider or a window edge dragged); a size measured
    /// meanwhile waits for its release. Never on touch.
    public static var pointerDown: Bool {
        #if os(macOS)
        NSEvent.pressedMouseButtons != 0
        #else
        false
        #endif
    }

    /// The pane area measured at a new size: held until it has stayed there for `settle` (and the
    /// pointer button is up), so the frames of a motion with no end event are not reported.
    public func areaChanged() {
        hold(.paneArea, for: Self.settle, while: { Self.pointerDown })
    }

    /// Holds the layout while `motion`'s spring animation moves it (nothing with Reduce Motion: `spring` nil).
    public func hold(_ motion: Motion, settling spring: Spring?) {
        guard let spring else { return }
        hold(motion, for: .seconds(spring.settlingDuration))
    }
}

#if os(iOS)
extension View {
    /// The app's root: the software keyboard moving and the window changing size (a rotation, a
    /// foldable screen opened) hold the layout for their animation.
    public func holdsLayoutForSystemMotion() -> some View { modifier(SystemMotionHolds()) }
}

private struct SystemMotionHolds: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var window: CGSize?

    func body(content: Content) -> some View {
        content
            .background {
                // The window's whole size (the keyboard's inset left out: the keyboard has its own hold).
                Color.clear
                    .ignoresSafeArea()
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { s in
                        // A rotation animates for about this long (the frames of a live resize: `areaChanged`).
                        if let w = window, w != s, !reduceMotion { LayoutRest.shared.hold(.window, for: .milliseconds(500)) }
                        window = s
                    }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { n in
                let d = (n.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0
                LayoutRest.shared.hold(.keyboard, for: .seconds(d))
            }
    }
}
#endif
