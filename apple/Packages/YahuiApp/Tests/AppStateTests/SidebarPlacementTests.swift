import Foundation
import Testing
@testable import AppState

/// Touch: the sidebar beside the plates while one plate at the fold threshold still fits beside it,
/// otherwise over them; and the pane area beside the card while it moves.
@Suite("Sidebar placement")
struct SidebarPlacementTests {
    /// The iPad simulator's cell (about 10.5 pt), the plate inset and gap, the card and its gap.
    let fit = SidebarFit(cellWidth: 10.5, plateInset: 6, gap: 8, sidebarWidth: 328)

    @Test func onePlateAtTheThresholdIsTheLine() {
        #expect(fit.foldColumns == 44)
        #expect(fit.plateArea == 44 * 10.5 + 12 + 16)
        #expect(fit.placement(window: 328 + fit.plateArea) == .beside, "exactly one plate: beside")
        #expect(fit.placement(window: 328 + fit.plateArea - 1) == .over)
    }

    @Test func windowsByWidth() {
        #expect(fit.placement(window: 1376) == .beside, "13-inch landscape")
        #expect(fit.placement(window: 1194) == .beside, "11-inch landscape")
        #expect(fit.placement(window: 1032) == .beside, "13-inch portrait")
        #expect(fit.placement(window: 834) == .beside, "11-inch portrait")
        #expect(fit.placement(window: 800) == .over, "a narrowed window")
        #expect(fit.placement(window: 700) == .over)
    }

    /// A larger font makes a plate at the threshold wider: the line moves with the cell.
    @Test func theCellDecides() {
        var big = fit
        big.cellWidth = 14
        #expect(big.placement(window: 834) == .over)
        #expect(big.placement(window: 1032) == .beside)
    }

    @Test func overThePlatesItTakesNoRoom() {
        #expect(fit.room(.beside) == 328)
        #expect(fit.room(.over) == 0)
    }

    /// The pane area beside the card follows it: its inset is the room times how much of the card is in.
    @Test func theAreaFollowsTheCard() {
        #expect(SidebarFit.inset(room: 328, shown: 0) == 0)
        #expect(SidebarFit.inset(room: 328, shown: 0.5) == 164)
        #expect(SidebarFit.inset(room: 328, shown: 1.2) == 328, "pulled past its place: no more room")
        #expect(SidebarFit.inset(room: 0, shown: 1) == 0, "over the plates: nothing moves")
    }
}
