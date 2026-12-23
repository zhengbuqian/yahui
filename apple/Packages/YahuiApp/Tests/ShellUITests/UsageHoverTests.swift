#if os(macOS)
import AppState
import CoreGraphics
import Testing
@testable import ShellUI

/// The usage slot is one hover region, the gaps between the meters included: its card is every shown
/// provider's, kept while the pointer moves from one meter to another. It goes when the pointer leaves the slot
/// or when what is drawn no longer lies under the pointer (such a view reports no leave), and it does not come
/// back until the pointer moves onto the slot again.
@Suite("Usage hover")
struct UsageHoverTests {
    /// Two meters side by side, and the ring, in the window (the pointer's space).
    private let a = CGRect(x: 100, y: 600, width: 40, height: 22)
    private let b = CGRect(x: 146, y: 600, width: 40, height: 22)
    private let ring = CGRect(x: 170, y: 603, width: 16, height: 16)
    private let shown = [ProviderUsageInfo(machineId: "machine-a", agentKind: "codex", account: "first@example.com", windows: []),
                         ProviderUsageInfo(machineId: "machine-a", agentKind: "codex", account: "second@example.com", windows: [])]

    private func on(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }

    /// The two meters drawn, the pointer on the first.
    private func onFirstMeter() -> UsageHover {
        var h = UsageHover()
        h.drawn([shown[0].id: a, shown[1].id: b])
        h.pointer(on(a))
        return h
    }

    @Test func theCardIsEveryShownProviderAnywhereOnTheMeters() {
        var h = onFirstMeter()
        #expect(h.card(shown) == shown)
        h.pointer(CGPoint(x: 143, y: 611))
        #expect(h.card(shown) == shown, "between the meters")
        h.pointer(on(b))
        #expect(h.card(shown) == shown)
        h.pointer(nil)
        #expect(h.card(shown).isEmpty, "out of the slot")
    }

    @Test func theRingsCardIsEveryShownProvider() {
        var h = UsageHover()
        h.drawn([UsageHover.ring: ring])
        h.pointer(on(ring))
        #expect(h.card(shown) == shown)
    }

    @Test func aMeterThatLeavesFromUnderThePointerTakesTheCardAlong() {
        var h = onFirstMeter()
        h.drawn([shown[1].id: b])
        #expect(h.card(shown).isEmpty, "gone while the pointer rests on it")
        h.drawn([shown[0].id: a, shown[1].id: b])
        #expect(h.card(shown).isEmpty, "back, the pointer not moved")
    }

    @Test func aMeterThatLeavesElsewhereKeepsTheCard() {
        var h = UsageHover()
        h.drawn([shown[0].id: a, shown[1].id: b])
        h.pointer(on(b))
        h.drawn([shown[1].id: b])
        #expect(h.card(shown) == shown, "the pointer still on what is drawn")
    }

    @Test func theSlotSwitchingToTheRingAndBackLeavesNoCard() {
        var h = onFirstMeter()
        h.drawn([UsageHover.ring: ring])
        #expect(h.card(shown).isEmpty, "the ring, the pointer not on it")
        h.drawn([shown[0].id: a, shown[1].id: b])
        #expect(h.card(shown).isEmpty, "the meters again")
    }

    @Test func theRingThatGoesTakesItsCardAlong() {
        var h = UsageHover()
        h.drawn([UsageHover.ring: ring])
        h.pointer(on(ring))
        h.drawn([:])
        #expect(h.card(shown).isEmpty, "the ring's last window reset")
        h.drawn([UsageHover.ring: ring])
        #expect(h.card(shown).isEmpty, "a new reading draws it again")
    }

    @Test func theSlotThatHidesLeavesNoCard() {
        var h = onFirstMeter()
        h.pointer(nil)
        h.drawn([shown[0].id: a, shown[1].id: b])
        #expect(h.card(shown).isEmpty)
    }

    @Test func aMeterThatMovesKeepsTheCard() {
        var h = onFirstMeter()
        h.drawn([shown[0].id: a.offsetBy(dx: -30, dy: 0), shown[1].id: b])
        #expect(h.card(shown) == shown, "its percent appeared and it grew")
    }
}
#endif
