import CoreGraphics
import DesignSystem
import Testing
@testable import ShellUI

/// The sidebar's selection capsule: its frame at every depth, how it follows the selection, and
/// the motion it runs (lift, travel, settle; a fade with Reduce Motion); the hover capsule's rule,
/// what counts as a drag, and its surface. The look and the motion on screen are checked by real
/// clicks, not here.
@Suite("Sidebar selection capsule")
struct SidebarSelectionCapsuleTests {
    private let listWidth: CGFloat = 260
    private let inset = SidebarMetrics.listInset

    /// A row at `depth`, as the list lays it out: the indent moves where its content starts.
    private func row(depth: Int, y: CGFloat = 56, height: CGFloat = SidebarMetrics.rowHeight) -> CGRect {
        let x = inset + CGFloat(depth) * SidebarMetrics.indent
        return CGRect(x: x, y: y, width: listWidth - inset - x, height: height)
    }

    // MARK: Geometry

    @Test func theCapsuleHasOneLengthAtEveryDepth() {
        let frames = (0...4).map { SidebarSelectionGeometry.frame(row: row(depth: $0), listWidth: listWidth) }
        for f in frames {
            #expect(f.minX == inset)
            #expect(f.width == listWidth - 2 * inset)
        }
        #expect(Set(frames.map(\.width)).count == 1)
    }

    @Test func theCapsuleTakesTheRowsTopAndHeight() {
        let r = row(depth: 2, y: 112, height: 44)
        let f = SidebarSelectionGeometry.frame(row: r, listWidth: listWidth)
        #expect(f.minY == 112)
        #expect(f.height == 44)
        #expect(SidebarSelectionGeometry.frame(row: row(depth: 0), listWidth: listWidth).height == SidebarMetrics.rowHeight)
    }

    @Test func aListNarrowerThanItsInsetsGivesNoNegativeWidth() {
        #expect(SidebarSelectionGeometry.frame(row: row(depth: 0), listWidth: inset).width == 0)
    }

    // MARK: Following the selection

    private func at(_ id: String, depth: Int = 0, y: CGFloat) -> SidebarSelectionTarget {
        SidebarSelectionTarget(rowId: id, frame: SidebarSelectionGeometry.frame(row: row(depth: depth, y: y), listWidth: listWidth))
    }

    @Test func anotherRowOfTheSameListTravels() {
        let move = SidebarSelectionMotion.move(from: at("a", y: 0), to: at("b", depth: 3, y: 84), sameList: true, reduceMotion: false)
        #expect(move == .travel)
    }

    @Test func reduceMotionFadesInsteadOfTravelling() {
        let move = SidebarSelectionMotion.move(from: at("a", y: 0), to: at("b", y: 84), sameList: true, reduceMotion: true)
        #expect(move == .fade)
    }

    @Test func aFilterOrSearchChangePlacesWithoutTravel() {
        #expect(SidebarSelectionMotion.move(from: at("a", y: 0), to: at("b", y: 84), sameList: false, reduceMotion: false) == .place)
        #expect(SidebarSelectionMotion.move(from: at("a", y: 0), to: at("b", y: 84), sameList: false, reduceMotion: true) == .place)
    }

    @Test func theSameRowMovingInTheListIsPlaced() {
        // Rows opened above it, the column resized: the capsule stays with the row, no travel.
        #expect(SidebarSelectionMotion.move(from: at("a", y: 0), to: at("a", y: 140), sameList: true, reduceMotion: false) == .place)
        #expect(SidebarSelectionMotion.move(from: at("a", y: 0), to: at("a", y: 0), sameList: true, reduceMotion: false) == .none)
    }

    @Test func aRowComingIntoViewIsPlacedAndALeavingOneHidden() {
        // Out of the lazy list's loaded rows (or not in the list): no anchor, no capsule.
        #expect(SidebarSelectionMotion.move(from: at("a", y: 0), to: nil, sameList: true, reduceMotion: false) == .hide)
        #expect(SidebarSelectionMotion.move(from: nil, to: nil, sameList: true, reduceMotion: false) == .none)
        #expect(SidebarSelectionMotion.move(from: nil, to: at("b", y: 84), sameList: true, reduceMotion: false) == .place)
    }

    // MARK: Motion

    @Test func aTravelLiftsThenTravelsThenSettles() {
        let phases = SidebarSelectionMotion.phases(.travel)
        #expect(phases.map(\.kind) == [.lift, .travel, .settle])
        #expect(phases.map(\.duration) == [DesignTokens.Motion.selectionLift, DesignTokens.Motion.selectionTravel, DesignTokens.Motion.selectionSettle])
        #expect(DesignTokens.Motion.selectionLift == 0.08)
        #expect(DesignTokens.Motion.selectionSettle == 0.12)

        let (lift, travel, settle) = (phases[0], phases[1], phases[2])
        #expect(lift.pose.scale == 1.03)
        #expect(lift.pose.shadowRadius > SidebarSelectionPose.rest.shadowRadius)
        #expect(lift.pose.shadowY > SidebarSelectionPose.rest.shadowY)
        #expect(travel.pose == lift.pose)
        #expect(settle.pose == .rest)
        #expect(SidebarSelectionPose.rest.scale == 1)
        #expect(phases.allSatisfy { $0.opacity == 1 })
    }

    @Test func reduceMotionHasNoLiftAndNoTravel() {
        let phases = SidebarSelectionMotion.phases(.fade)
        #expect(phases.map(\.kind) == [.fadeOut, .fadeIn])
        #expect(phases.map(\.opacity) == [0, 1])
        #expect(phases.allSatisfy { $0.pose == .rest })
    }

    @Test func placingRunsNoMotion() {
        #expect(SidebarSelectionMotion.phases(.place).isEmpty)
        #expect(SidebarSelectionMotion.phases(.hide).isEmpty)
        #expect(SidebarSelectionMotion.phases(.none).isEmpty)
    }

    @Test func theCapsuleIsTintedGlassWithTheSelectionColour() {
        guard case .glass(_, let tint, let fill, _) = SurfaceToken.sidebarSelection.style(.standard) else {
            Issue.record("the selection capsule is not glass")
            return
        }
        #expect(tint == .nativeRowSelectedGlassTint)
        #expect(fill == nil)
    }

    // MARK: Hover capsule

    private func hover(_ id: String, depth: Int = 0, y: CGFloat = 56, selected: Bool = false, held: Bool = false) -> SidebarSelectionTarget? {
        SidebarHoverRule.target(line: id, row: row(depth: depth, y: y), listWidth: listWidth, selected: selected, held: held)
    }

    /// The selection capsule's shape at the hovered line's own frame, keyed by the line: moving to
    /// another line gives another capsule (it fades there), never the same one travelling.
    @Test func aHoveredLineGetsOneCapsuleOfTheSelectionsShapeAtItsOwnFrame() {
        let lines: [(id: String, depth: Int, y: CGFloat)] = [("a", 0, 0), ("b", 3, 84), ("c", 1, 140)]
        for (id, depth, y) in lines {
            let frame = SidebarSelectionGeometry.frame(row: row(depth: depth, y: y), listWidth: listWidth)
            #expect(hover(id, depth: depth, y: y) == SidebarSelectionTarget(rowId: id, frame: frame))
        }
        #expect(hover("a", y: 0)?.rowId != hover("b", y: 84)?.rowId)
    }

    @Test func theSelectedRowGetsNoHoverCapsule() {
        #expect(hover("a", selected: true) == nil)
        #expect(hover("a", selected: true, held: true) == nil)
    }

    @Test func noHoverCapsuleWhileADragIsInFlightOrAMenuIsOpen() {
        #expect(hover("a", held: true) == nil)
        #expect(hover("a") != nil, "the same line once the drag or the menu ended")
    }

    /// A press that moves past the slop is a drag until its release; a system drag takes the
    /// release from the app, and the first move with no button held ends it.
    @Test func aDragIsAPressMovedPastTheSlopUntilTheButtonIsUp() {
        var drag = SidebarPointerDrag()
        #expect(!drag.dragging)
        drag.take(.down(CGPoint(x: 40, y: 20)))
        drag.take(.dragged(CGPoint(x: 41, y: 21)))
        #expect(!drag.dragging, "a click that shakes is no drag")
        drag.take(.dragged(CGPoint(x: 40, y: 20 + SidebarPointerDrag.slop)))
        #expect(drag.dragging)
        drag.take(.dragged(CGPoint(x: 41, y: 21)))
        #expect(drag.dragging, "back near where it began: still the drag")
        drag.take(.up)
        #expect(!drag.dragging)

        drag.take(.down(CGPoint(x: 40, y: 20)))
        drag.take(.dragged(CGPoint(x: 90, y: 20)))
        #expect(drag.dragging)
        drag.take(.moved)
        #expect(!drag.dragging, "a row dragged: its release went to the system drag")
    }

    @Test func aPressBeforeTheEventsWereWatchedThatMovesIsADrag() {
        var drag = SidebarPointerDrag()
        drag.take(.dragged(CGPoint(x: 40, y: 20)))
        #expect(drag.dragging)
    }

    @Test func theHoverCapsuleFadesExceptWithReduceMotion() {
        #expect(SidebarHoverRule.fade(reduceMotion: false) != nil)
        #expect(SidebarHoverRule.fade(reduceMotion: true) == nil)
        #expect(DesignTokens.Motion.durFast == 0.14)
    }

    /// Clear glass with no shadow of its own, weaker than the selection capsule against the sidebar
    /// and still seen, in both appearances, and the same with every pane background and glass
    /// appearance (small glass, as the selection capsule). How strong a glass looks is not in the
    /// tokens (clear glass alone is brighter in dark than the selection capsule), so the tint per
    /// appearance is what is held here; the look itself is measured on screen. Light: the
    /// selection's colour at no more than half its alpha. Dark: black, which takes the clear glass
    /// down to a little above the sidebar (at 30% it measured about a third of the selection's
    /// contrast; label-coloured, as in light, it measured more than twice the selection's).
    @Test func theHoverCapsuleIsWeakerThanTheSelectionInBothThemes() {
        guard case .glass(let hoverGlass, let hoverTint?, nil, false) = SurfaceToken.sidebarHover.style(.standard),
              case .glass(let selectionGlass, let selectionTint?, nil, false) = SurfaceToken.sidebarSelection.style(.standard) else {
            Issue.record("the hover or the selection capsule is not tinted glass")
            return
        }
        #expect(hoverGlass == .clear && selectionGlass == .regular)
        #expect(hoverTint == .nativeRowHoverGlassTint)
        #expect(Set(Theme.all.map(\.appearance)) == [.light, .dark])
        for theme in Theme.all {
            let (h, s) = (theme.value(hoverTint), theme.value(selectionTint))
            switch theme.appearance {
            case .light:
                guard case .system(let hk, let ha) = h, case .system(let sk, let sa) = s else {
                    Issue.record("\(theme.id): the tints are not the label colour")
                    continue
                }
                #expect(hk == sk, "\(theme.id): the selection's colour")
                #expect(ha > 0 && ha <= sa / 2 + 1e-9, "\(theme.id): hover \(ha), selection \(sa)")
            case .dark:
                guard case .hex(let rgba) = h else {
                    Issue.record("\(theme.id): the hover tint is not a fixed colour")
                    continue
                }
                #expect(rgba >> 8 == 0, "\(theme.id): black")
                let a = Double(rgba & 0xFF) / 255
                #expect(a >= 0.25 && a <= 0.35, "\(theme.id): \(a)")
            }
        }
        for option in PaneBackground.Option.allCases {
            let background = PaneBackground(option, opacity: 0.8, hasBehindWindowLayer: true)
            for level in GlassAppearance.allCases {
                #expect(SurfaceToken.sidebarHover.style(level, background) == SurfaceToken.sidebarHover.style(.standard), "\(option) \(level)")
            }
        }
    }
}
