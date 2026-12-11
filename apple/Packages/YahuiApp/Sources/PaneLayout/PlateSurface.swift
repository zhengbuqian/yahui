import DesignSystem
import SwiftUI

extension View {
    /// A plate's ground, behind the content: on the Mac the plate surface (`surface-plate`,
    /// `surface-plate-focused` when `focused`), Liquid Glass or the flat fill the Pane background
    /// setting picks (`PaneBackground`). On the iPad and the iPhone an opaque fill of the window's
    /// canvas: glass blurs what lies around it, and beside a resizable window that is the
    /// wallpaper, which tinted the plates near the window's edges. Glass stays for the parts drawn
    /// as glass (the tab row's capsules, the sidebar card, the right sidebar).
    public func plateSurface(focused: Bool = false, in shape: some Shape) -> some View {
        modifier(PlateSurface(focused: focused, shape: shape))
    }
}

private struct PlateSurface<S: Shape>: ViewModifier {
    let focused: Bool
    let shape: S
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        #if os(macOS)
        content.yahuiSurface(focused ? .plateFocused : .plate, in: shape)
        #else
        content.background { shape.fill(theme.color(.nativeCanvas)) }
        #endif
    }
}
