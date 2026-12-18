import Foundation
import Testing
@testable import AppState

/// The selected tab moved along the touch tab strip: the slot under the capsule, the tabs making room,
/// the one `tab.move` a release sends, the order held until the catalog brings it, and whether the tab
/// may move at all. Widths as the strip gives them by touch: the selected tab 148, the others 114.
@Suite("Tab slide")
struct TabSlideTests {
    let ids = ["A", "B", "C", "D"]
    let widths = [148.0, 114, 114, 114]

    /// The slot changes when the capsule's centre passes a neighbour's middle, one neighbour after another.
    @Test func theSlotFollowsTheCentrePastANeighboursMiddle() {
        // From A's centre to B's middle: 74 + 57.
        #expect(TabSlide.slot(from: 0, dx: 131, widths: widths) == 0, "exactly at B's middle: not yet")
        #expect(TabSlide.slot(from: 0, dx: 132, widths: widths) == 1)
        #expect(TabSlide.slot(from: 0, dx: 245, widths: widths) == 1, "C's middle is 114 further")
        #expect(TabSlide.slot(from: 0, dx: 246, widths: widths) == 2)
        #expect(TabSlide.slot(from: 0, dx: 5000, widths: widths) == 3, "not past the last")
        #expect(TabSlide.slot(from: 0, dx: -50, widths: widths) == 0, "not before the first")
        let left = [114.0, 114, 148, 114]
        #expect(TabSlide.slot(from: 2, dx: -131, widths: left) == 2)
        #expect(TabSlide.slot(from: 2, dx: -132, widths: left) == 1)
        #expect(TabSlide.slot(from: 2, dx: -246, widths: left) == 0)
    }

    /// The tabs passed slide over by the carried tab's width (a selection tick each time the slot
    /// changes); back short of the middle, they come back.
    @Test func neighboursMakeRoomAndComeBack() throws {
        var s = try #require(TabSlide(tab: "A", ids: ids, widths: widths, movable: true))
        #expect(s.move(100) == false && s.to == 0 && s.offset == 100, "the capsule follows the finger, the slot stays")
        #expect(s.move(140) == true, "past B's middle: a tick")
        #expect(s.to == 1 && s.shift(0) == 140)
        #expect(s.shift(1) == -148, "B slides into A's place")
        #expect(s.shift(2) == 0 && s.shift(3) == 0)
        #expect(s.order == ["B", "A", "C", "D"])
        #expect(s.move(150) == false, "same slot: no tick")
        #expect(s.move(100) == true && s.to == 0, "back short of B's middle")
        #expect(s.shift(1) == 0 && s.order == ids)
        var d = try #require(TabSlide(tab: "C", ids: ids, widths: [114, 114, 148, 114], movable: true))
        d.move(-260)
        #expect(d.to == 0 && d.shift(0) == 148 && d.shift(1) == 148 && d.shift(3) == 0)
        #expect(d.order == ["C", "A", "B", "D"])
    }

    /// The release sends one move when the slot changed: before the tab that follows it there (nil: the
    /// end); released over the slot it started in, nothing.
    @Test func theReleaseSendsOneMoveOnlyWhenTheSlotChanged() throws {
        var s = try #require(TabSlide(tab: "A", ids: ids, widths: widths, movable: true))
        #expect(s.commit == nil, "not moved")
        s.move(140)
        #expect(s.commit == TabSlide.Move(tab: "A", before: "C"))
        s.move(300)
        #expect(s.commit == TabSlide.Move(tab: "A", before: "D"))
        s.move(5000)
        #expect(s.commit == TabSlide.Move(tab: "A", before: nil), "to the end")
        s.move(30)
        #expect(s.commit == nil, "back over its own slot: nothing to send")
        var d = try #require(TabSlide(tab: "D", ids: ids, widths: [114, 114, 114, 148], movable: true))
        d.move(-132)
        #expect(d.commit == TabSlide.Move(tab: "D", before: "C"))
        #expect(TabSlide(tab: "E", ids: ids, widths: widths, movable: true) == nil, "not in the row")
        #expect(TabSlide(tab: "A", ids: ids, widths: [148], movable: true) == nil, "a width missing")
    }

    /// A finger off the strip (above, below, beyond either end) takes the tabs back to their places and a
    /// release there sends nothing; back on the strip, the slot follows the capsule again.
    @Test func offTheStripTheReleaseSendsNothing() throws {
        var s = try #require(TabSlide(tab: "A", ids: ids, widths: widths, movable: true))
        #expect(s.move(300) == true && s.to == 2)
        #expect(s.move(300, inside: false) == true && s.to == 0 && s.offset == 300, "the capsule stays under the finger")
        #expect(s.commit == nil && s.order == ids && s.shift(1) == 0)
        s.move(5000, inside: false)
        #expect(s.commit == nil, "beyond the end")
        #expect(s.move(300) == true && s.commit == TabSlide.Move(tab: "A", before: "D"))
    }

    /// Past the first or last slot the capsule follows a share of the finger's way.
    @Test func pastTheEndsARubberBand() throws {
        var s = try #require(TabSlide(tab: "A", ids: ids, widths: widths, movable: true))
        s.move(-100)
        #expect(s.offset == -100 * TabSlide.rubber && s.to == 0)
        s.move(442)
        #expect(s.offset == 342 + 100 * TabSlide.rubber && s.to == 3)
    }

    /// A tab that cannot move gives a little and goes nowhere; its release sends nothing.
    @Test func aRefusedTabGivesALittle() throws {
        var s = try #require(TabSlide(tab: "A", ids: ids, widths: widths, movable: false))
        #expect(s.move(100) == false && s.offset == 15 && s.to == 0)
        s.move(1000)
        #expect(s.offset == TabSlide.maxGive && s.to == 0)
        s.move(-1000)
        #expect(s.offset == -TabSlide.maxGive)
        #expect(s.commit == nil && s.order == ids && s.shift(1) == 0)
    }

    /// Held near an end of the strip, the strip scrolls under the capsule, faster the nearer.
    @Test func nearAnEndTheStripScrolls() {
        #expect(TabSlide.edgeSpeed(x: 300, room: 600) == 0, "in the middle: still")
        #expect(TabSlide.edgeSpeed(x: 44, room: 600) == 0)
        #expect(TabSlide.edgeSpeed(x: 22, room: 600) == 250, "half way into the start's edge: half speed, earlier tabs come in")
        #expect(TabSlide.edgeSpeed(x: 0, room: 600) == 500)
        #expect(TabSlide.edgeSpeed(x: -80, room: 600) == 500, "past the end of the strip: full speed")
        #expect(TabSlide.edgeSpeed(x: 578, room: 600) == -250, "near the end: later tabs come in")
        #expect(TabSlide.edgeSpeed(x: 700, room: 600) == -500)
        #expect(TabSlide.edgeSpeed(x: 10, room: 80) == 0, "a strip narrower than both edges: never")
    }

    /// The committed order is drawn until the catalog brings it; an older order meanwhile is not drawn.
    /// A failed or refused command lets it go (by its number: a late answer for an earlier hold does
    /// nothing), and so do other tabs.
    @Test func theOrderIsHeldUntilTheCatalogBringsIt() {
        var h = TabOrderHold()
        #expect(h.shown(["A", "B", "C"]) == ["A", "B", "C"], "nothing held: the catalog's")
        let first = h.hold(["B", "A", "C"])
        h.catalog(["A", "B", "C"])
        #expect(h.shown(["A", "B", "C"]) == ["B", "A", "C"], "an older order from the catalog is not drawn")
        h.catalog(["B", "A", "C"])
        #expect(h.order == nil, "the catalog brought it: let go")
        let second = h.hold(["C", "A", "B"])
        h.release(first)
        #expect(h.order == ["C", "A", "B"], "an earlier hold's answer lets nothing go")
        h.release(second)
        #expect(h.order == nil && h.shown(["A", "B", "C"]) == ["A", "B", "C"], "failed: the catalog's order again")
        h.hold(["B", "A", "C"])
        #expect(h.shown(["A", "B", "C", "D"]) == ["A", "B", "C", "D"], "a tab added: the catalog's")
        h.catalog(["A", "C"])
        #expect(h.order == nil, "a tab closed: let go")
    }
}

/// Whether the strip's drag may move a tab: by `tab.move` and the machine, never by the backend.
@Suite("Tab slide availability") @MainActor
struct TabSlideAvailabilityTests {
    @Test func movesWhereTabMoveRuns() async {
        let m = await startedModel(managedClient())
        #expect(m.canSlideTab("m1", "t1") == .enabled)
        #expect(m.canSlideTab("m1", "t3") == .enabled, "alone in its workspace: it may move, it has nowhere to go")
        #expect(m.canSlideTab("m1", "nope") == .hidden)
    }

    @Test func refusedWithTheReason() async {
        let c = managedClient { $0.runtimes[0].capabilities.removeAll { $0 == "tab.move" } }
        let m = await startedModel(c)
        #expect(m.canSlideTab("m1", "t1") == .disabled("Herdr doesn’t support this here."), "no tab.move in the runtime")
        let on = managedClient()
        let n = await startedModel(on)
        on.machineList = [MachineInfo(id: "m1", label: "mac", reachable: false)]
        on.send(.machines)
        await settle { n.connection.machine("m1")?.reachable == false }
        #expect(n.canSlideTab("m1", "t1") == .disabled("mac is offline"))
    }
}
