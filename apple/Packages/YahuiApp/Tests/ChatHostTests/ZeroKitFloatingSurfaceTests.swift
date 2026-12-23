import DesignSystem
import Testing
@testable import ChatHost

/// The Latest pill floats over the conversation: its fill is the pane's surface, opaque, light in the light
/// appearance and dark in the dark one, so the text under it does not show through.
@MainActor struct ZeroKitFloatingSurfaceTests {
    @Test(arguments: [true, false])
    func theLatestPillsFillIsOpaqueSurface(light: Bool) {
        let fill = ResolvedColors(theme: Theme.system(for: light ? .light : .dark), isLight: light).floatingSurface
        #expect(fill.w == 1, "opaque: \(fill)")
        let luma = 0.2126 * fill.x + 0.7152 * fill.y + 0.0722 * fill.z
        if light {
            #expect(luma > 0.95, "the light surface: \(fill)")
        } else {
            #expect(luma < 0.15, "the dark surface: \(fill)")
        }
    }
}
