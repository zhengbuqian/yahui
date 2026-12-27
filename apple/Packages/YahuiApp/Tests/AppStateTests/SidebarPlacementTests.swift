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

    /// A fold that divides the window left and right: the card runs from its gap at the window's edge to the
    /// fold's strip, and the detail gives up everything up to the strip's far side less the plates' own gap.
    @Test func aDividingFoldGivesTheSidebarItsHalf() {
        let strip = CGRect(x: 455.5, y: 0, width: 40, height: 669)
        let small = SidebarFit(cellWidth: 6, plateInset: 6, gap: 8, sidebarWidth: 328)
        let h = small.halves(window: 867, fold: .init(frame: strip, active: true))
        #expect(h?.cardWidth == 447.5 && h?.room == 487.5)
        #expect(small.halves(window: 867, fold: .init(frame: strip, active: false)) == nil, "open flat: nothing divides")
        #expect(small.halves(window: 867, fold: nil) == nil)
        let across = CGRect(x: 0, y: 455.5, width: 669, height: 40)
        #expect(small.halves(window: 669, fold: .init(frame: across, active: true)) == nil, "a fold across divides above and below")
        // Whatever the cell: the halves are the fold's, not the plates' threshold's.
        #expect(fit.halves(window: 867, fold: .init(frame: strip, active: true)) == h)
        // A half narrower than the card: the usual placement.
        #expect(small.halves(window: 867, fold: .init(frame: CGRect(x: 200, y: 0, width: 40, height: 669), active: true)) == nil)
    }

    /// The card's width is 0.3 of the window's, 260 to 320 pt: an iPhone Duo held wide (867 pt beside the system's
    /// bar) gets 260 and leaves the plates 68 pt more than the widest card did; every iPad held wide keeps 320.
    @Test func theCardsWidthFromTheWindows() {
        func card(_ w: Double) -> Double { TouchSidebarWidth.card(window: w, least: 260, most: 320) }
        #expect(card(867) == 260, "iPhone Duo held wide")
        #expect(card(951) == 285, "the Duo's whole width, were the bar not there")
        #expect(card(669) == 260, "the Duo held tall")
        #expect(card(834) == 260, "11-inch portrait")
        #expect(card(1032) == 310, "13-inch portrait")
        for w in [1133.0, 1180, 1194, 1210, 1366, 1376] { #expect(card(w) == 320, "held wide: \(w)") }
        // The Duo held wide: one plate at the threshold still fits beside the narrower card.
        let duo = SidebarFit(cellWidth: 10.5, plateInset: 6, gap: 8, sidebarWidth: card(867) + 8)
        #expect(duo.placement(window: 867) == .beside && duo.room(.beside) == 268)
    }

    /// The pane area beside the card follows it: its inset is the room times how much of the card is in.
    @Test func theAreaFollowsTheCard() {
        #expect(SidebarFit.inset(room: 328, shown: 0) == 0)
        #expect(SidebarFit.inset(room: 328, shown: 0.5) == 164)
        #expect(SidebarFit.inset(room: 328, shown: 1.2) == 328, "pulled past its place: no more room")
        #expect(SidebarFit.inset(room: 0, shown: 1) == 0, "over the plates: nothing moves")
    }
}
