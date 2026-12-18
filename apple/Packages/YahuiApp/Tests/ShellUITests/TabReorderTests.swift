import CoreGraphics
import Testing
@testable import ShellUI

/// Reordering tabs by a drag: the dragged tab passes a neighbour once it covers more than half of
/// it, the neighbours it passed make room by its width, and the release commits the order shown
/// as one `tab.move`. The drag itself is checked by real drags, not here.
@Suite("Tab reorder")
struct TabReorderTests {
    let ids = ["A", "B", "C"]
    let widths: [CGFloat] = [100, 100, 100]

    /// `[A B C]`, A dragged right: past half of B the preview is `[B A C]`; back within half, `[A B C]`.
    @Test func aNeighbourMakesRoomPastItsMiddleAndComesBack() {
        #expect(TabReorder.target(from: 0, dx: 50, widths: widths) == 0, "exactly half: not yet")
        #expect(TabReorder.target(from: 0, dx: 51, widths: widths) == 1)
        #expect(TabReorder.shift(1, from: 0, to: 1, draggedWidth: 100) == -100, "B slides into A's place")
        #expect(TabReorder.shift(2, from: 0, to: 1, draggedWidth: 100) == 0, "C stays")
        #expect(TabReorder.order(ids, from: 0, to: 1) == ["B", "A", "C"])
        #expect(TabReorder.target(from: 0, dx: 49, widths: widths) == 0, "dragged back within half")
        #expect(TabReorder.shift(1, from: 0, to: 0, draggedWidth: 100) == 0, "B back in its place")
    }

    /// Several neighbours one after another, in both directions; tabs of different widths.
    @Test func severalNeighboursAndBothDirections() {
        #expect(TabReorder.target(from: 0, dx: 151, widths: widths) == 2)
        #expect(TabReorder.target(from: 0, dx: 1000, widths: widths) == 2, "not past the last")
        #expect(TabReorder.target(from: 2, dx: -51, widths: widths) == 1)
        #expect(TabReorder.target(from: 2, dx: -151, widths: widths) == 0)
        #expect(TabReorder.target(from: 2, dx: -1000, widths: widths) == 0, "not past the first")
        #expect(TabReorder.shift(0, from: 2, to: 0, draggedWidth: 100) == 100)
        #expect(TabReorder.shift(1, from: 2, to: 0, draggedWidth: 100) == 100)
        #expect(TabReorder.shift(2, from: 2, to: 0, draggedWidth: 100) == 0, "the dragged tab follows the pointer instead")
        let mixed: [CGFloat] = [60, 200, 40]
        #expect(TabReorder.target(from: 0, dx: 99, widths: mixed) == 0)
        #expect(TabReorder.target(from: 0, dx: 101, widths: mixed) == 1)
        #expect(TabReorder.target(from: 0, dx: 221, widths: mixed) == 2)
        #expect(TabReorder.shift(1, from: 0, to: 2, draggedWidth: 60) == -60)
    }

    /// The release commits the preview: one `tab.move` before the tab that follows it there.
    @Test func theReleaseCommitsThePreviewAsOneMove() {
        #expect(TabReorder.move(ids, from: 0, to: 1) == TabReorder.Move(tab: "A", before: "C"))
        #expect(TabReorder.move(ids, from: 0, to: 2) == TabReorder.Move(tab: "A", before: nil), "to the end")
        #expect(TabReorder.move(ids, from: 2, to: 0) == TabReorder.Move(tab: "C", before: "A"))
        #expect(TabReorder.move(ids, from: 1, to: 1) == nil, "dropped where it was: nothing to send")
        #expect(TabReorder.order(ids, from: 2, to: 0) == ["C", "A", "B"])
    }

    /// A release outside the capsule (over the sidebar, above or below the tab bar, far past its end) has no
    /// target: the tab stays where it was and nothing is sent. Inside it, the capsule's padding included, the
    /// tab lands as the pointer's way along the row says.
    @Test func aReleaseOutsideTheCapsuleLandsNowhere() {
        // Three 100 pt tabs in a 300 × 32 row; the capsule's 4 pt padding around it.
        let area = CGRect(x: -4, y: -4, width: 308, height: 40)
        // C (picked up at x 250) let go over the sidebar, left of the tab bar.
        #expect(TabReorder.target(from: 2, dx: -450, widths: widths, location: CGPoint(x: -200, y: 16), area: area) == nil)
        // Below and above the tab bar, over A.
        #expect(TabReorder.target(from: 2, dx: -200, widths: widths, location: CGPoint(x: 50, y: 80), area: area) == nil)
        #expect(TabReorder.target(from: 2, dx: -200, widths: widths, location: CGPoint(x: 50, y: -30), area: area) == nil)
        // A (picked up at x 50) let go far to the right of the tab bar.
        #expect(TabReorder.target(from: 0, dx: 850, widths: widths, location: CGPoint(x: 900, y: 16), area: area) == nil)
        // Inside: over A, and on the capsule's padding left of A.
        #expect(TabReorder.target(from: 2, dx: -200, widths: widths, location: CGPoint(x: 50, y: 16), area: area) == 0)
        #expect(TabReorder.target(from: 2, dx: -252, widths: widths, location: CGPoint(x: -2, y: 16), area: area) == 0)
        #expect(TabReorder.target(from: 0, dx: 250, widths: widths, location: CGPoint(x: 300, y: 2), area: area) == 2)
    }
}
