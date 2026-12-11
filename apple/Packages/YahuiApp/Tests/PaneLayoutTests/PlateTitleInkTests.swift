import DesignSystem
import Testing
@testable import PaneLayout

/// How the focused plate is told from the others by its title.
@Suite("Plate title ink") @MainActor
struct PlateTitleInkTests {
    /// On a touch screen the plates are opaque: an unfocused plate's title is in the secondary ink.
    @Test func onATouchScreenOnlyTheFocusedTitleIsFullInk() {
        #expect(PlateHeader.titleInk(focused: true, touchScreen: true) == .nativeText)
        #expect(PlateHeader.titleInk(focused: false, touchScreen: true) == .nativeSecondary)
    }

    /// The Mac tells focus by the plate's glass: every title stays full ink.
    @Test func theMacKeepsEveryTitleFullInk() {
        #expect(PlateHeader.titleInk(focused: true, touchScreen: false) == .nativeText)
        #expect(PlateHeader.titleInk(focused: false, touchScreen: false) == .nativeText)
    }
}
