import DesignSystem
import Testing

/// The dim behind the iPhone pane screen's tab list and pane switcher (`native-popup-dim`): black, a little
/// in a light theme and twice that in a dark one. How much of it is drawn (the popup's progress) is the pane
/// screen's; its look on screen is checked by screenshots, not here.
@Suite struct PopupDimTokenTests {
    @Test func blackAt12PercentLightAnd24Dark() {
        #expect(Set(Theme.all.map(\.appearance)) == [.light, .dark])
        for theme in Theme.all {
            guard case .hex(let rgba) = theme.value(.nativePopupDim) else {
                Issue.record("\(theme.id): the dim is not a fixed colour")
                continue
            }
            #expect(rgba >> 8 == 0, "\(theme.id): black")
            let alpha = Double(rgba & 0xFF) / 255
            let wanted = theme.appearance == .dark ? 0.24 : 0.12
            #expect(abs(alpha - wanted) < 0.005, "\(theme.id): \(alpha)")
        }
    }
}
