import Testing
@testable import PaneLayout

/// The plate sizes by input: a pointer attached to a touch screen brings hover back but never changes a
/// header's height (every terminal would be resized for it).
@Suite("Plate metrics")
struct PlateMetricsTests {
    @Test func aPointerOnATouchScreenKeepsTheHeaderHeight() {
        let touch = PlateMetrics.input(pointer: false, touchScreen: true)
        let pointer = PlateMetrics.input(pointer: true, touchScreen: true)
        #expect(pointer.header == touch.header)
        #expect(pointer.header == PlateMetrics.touchSizes.header)
        #expect(pointer.control == touch.control && pointer.controlHit == touch.controlHit)
        // Hover comes back with the pointer; without one, the touch rules.
        #expect(touch.touch && !pointer.touch)
    }

    @Test func theMacKeepsItsOwnSizes() {
        #expect(PlateMetrics.input(pointer: true, touchScreen: false) == .pointer)
    }
}
