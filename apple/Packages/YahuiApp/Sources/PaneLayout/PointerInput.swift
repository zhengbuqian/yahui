#if os(iOS)
import GameController
#endif
import Foundation
import Observation
import SwiftUI

/// Whether a pointer (trackpad or mouse) is attached. Touch rules hide what only hover can show;
/// with a pointer, hover comes back: a control shown on hover can be clicked while it is shown.
/// Always true on the Mac.
@MainActor @Observable public final class PointerInput {
    public static let shared = PointerInput()

    public private(set) var attached: Bool

    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        #if os(iOS)
        attached = !GCMouse.mice().isEmpty
        for name in [NSNotification.Name.GCMouseDidConnect, .GCMouseDidDisconnect] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let now = !GCMouse.mice().isEmpty
                    if now != self.attached { self.attached = now }
                }
            })
        }
        #else
        attached = true
        #endif
    }

    /// A control shown only on hover is shown now: hovered, or always without a pointer (touch).
    public func showsHoverControl(hovered: Bool) -> Bool { hovered || !attached }
}

extension View {
    /// iPad with a pointer: the system's lift effect over a round control, in `shape`.
    /// No change on the Mac (its controls show hover their own way).
    public func pointerLift<S: Shape>(in shape: S) -> some View {
        #if os(iOS)
        return contentShape(.hoverEffect, shape).hoverEffect(.lift)
        #else
        return self
        #endif
    }
}
