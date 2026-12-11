import AppState
import Testing
@testable import PhoneState

// A tab row of the iPhone's tab list carried to another place by a long press and a drag: where the finger puts it
// (rows 52 pt with 6 pt between them, the list's scroll), what the release sends, the runtime's refusal, the list
// scrolling under a row held near its edges; and the pager's pages after a reorder. Tabs a…d.

@Suite struct TabListReorderTests {
    let ids = ["a", "b", "c", "d"]

    func lifted(_ tab: String, scroll: Double = 0, _ availability: Availability = .enabled) -> TabListReorder? {
        TabListReorder(tab: tab, ids: ids, heights: Array(repeating: 52, count: ids.count), spacing: 6, scroll: scroll,
                       availability: availability)
    }

    /// Down past the next row's middle: one place down, that row up by one row; the release moves the tab before the
    /// row after its new place.
    @Test func down() throws {
        var r = try #require(lifted("a"))
        let shortOfB = r.move(dy: 50, scroll: 0)
        #expect(!shortOfB, "short of b's middle: still its own place")
        let pastB = r.move(dy: 70, scroll: 0)
        #expect(pastB)
        #expect(r.place == "1" && r.order == ["b", "a", "c", "d"])
        #expect(r.shift(0) == 70 && r.shift(1) == -58 && r.shift(2) == 0, "a under the finger, b up by one row")
        #expect(r.commit == TabSlide.Move(tab: "a", before: "c"))
    }

    /// Up past two rows' middles: two places up.
    @Test func up() throws {
        var r = try #require(lifted("d"))
        r.move(dy: -130, scroll: 0)
        #expect(r.order == ["a", "d", "b", "c"])
        #expect(r.shift(1) == 58 && r.shift(2) == 58 && r.shift(0) == 0)
        #expect(r.commit == TabSlide.Move(tab: "d", before: "b"))
    }

    /// Past the first or the last tab the row follows the finger with resistance and stays at that end: the "+"
    /// row under the tabs is no place to drop.
    @Test func pastTheEnds() throws {
        var r = try #require(lifted("b"))
        r.move(dy: 1000, scroll: 0)
        #expect(r.order == ["a", "c", "d", "b"] && r.offset < 1000 && r.offset > 116)
        #expect(r.commit == TabSlide.Move(tab: "b", before: nil), "the end")
        r.move(dy: -1000, scroll: 0)
        #expect(r.order == ["b", "a", "c", "d"] && r.offset > -1000)
        #expect(r.commit == TabSlide.Move(tab: "b", before: "a"))
    }

    /// The list scrolled under the row: the row stays under the finger, so its way is the finger's plus the scroll.
    @Test func withTheListScrolled() throws {
        var r = try #require(lifted("a", scroll: 100))
        r.move(dy: 30, scroll: 100)
        #expect(r.place == "0")
        r.move(dy: 0, scroll: 170)
        #expect(r.place == "1" && r.offset == 70, "the finger still, the list scrolled 70 under it")
        r.move(dy: 70, scroll: 30)
        #expect(r.place == "0" && r.offset == 0, "the finger down 70, the list back up 70")
    }

    /// Dropped where it started (also after going and coming back): nothing is sent.
    @Test func droppedInPlaceSendsNothing() throws {
        let still = try #require(lifted("b"))
        #expect(still.commit == nil && still.order == ids)
        var back = try #require(lifted("b"))
        back.move(dy: 70, scroll: 0)
        #expect(back.commit != nil)
        back.move(dy: 5, scroll: 0)
        #expect(back.commit == nil && back.order == ids)
    }

    /// The runtime cannot move the tab: the row gives a little and keeps its place, nothing is sent, and the reason
    /// is there to show; a tab that cannot be carried at all is not lifted.
    @Test func theCapabilityGate() throws {
        var refused = try #require(lifted("a", .disabled("Not here.")))
        #expect(!refused.movable && refused.refusal == "Not here.")
        let moved = refused.move(dy: 200, scroll: 0)
        #expect(!moved)
        #expect(refused.place == "0" && refused.offset == TabSlide.maxGive && refused.commit == nil)
        #expect(lifted("a", .hidden) == nil)
        let movable = try #require(lifted("a"))
        #expect(movable.movable && movable.refusal == nil)
        #expect(lifted("x") == nil, "not among the rows")
    }

    /// Held near the list's bottom or top edge, the list scrolls (toward that end) when its rows do not fit, until it
    /// is at that end; never in the middle, nor when the rows fit.
    @Test func scrollsNearTheEdges() {
        #expect(TabListReorder.scrollSpeed(y: 395, height: 400, content: 380, scroll: 0) == 0, "the rows fit")
        let down = TabListReorder.scrollSpeed(y: 395, height: 400, content: 800, scroll: 0)
        #expect(down < 0)
        #expect(TabListReorder.scrolled(0, speed: down, dt: 0.1, height: 400, content: 800) > 0, "the later rows come in")
        #expect(TabListReorder.scrollSpeed(y: 395, height: 400, content: 800, scroll: 400) == 0, "at the bottom already")
        #expect(TabListReorder.scrollSpeed(y: 5, height: 400, content: 800, scroll: 0) == 0, "at the top already")
        let up = TabListReorder.scrollSpeed(y: 5, height: 400, content: 800, scroll: 100)
        #expect(up > 0)
        #expect(TabListReorder.scrolled(100, speed: up, dt: 0.1, height: 400, content: 800) < 100)
        #expect(TabListReorder.scrollSpeed(y: 200, height: 400, content: 800, scroll: 100) == 0, "the middle")
        #expect(TabListReorder.scrolled(10, speed: 500, dt: 1, height: 400, content: 800) == 0)
        #expect(TabListReorder.scrolled(390, speed: -500, dt: 1, height: 400, content: 800) == 400)
    }

    /// A reorder selects nothing: the shown tab stays the shown one, and the pager's kept pages keep their pages
    /// (keyed by tab), loaded ones still loaded whatever their new slot, while the pager moves and at rest.
    @Test func theShownTabAndTheKeptPagesSurviveAReorder() throws {
        let before = ["A", "B", "C", "D", "E"]
        var pages = TabPagerPages()
        pages.drew(pages.pages(current: "C", in: before, atRest: true))
        #expect(pages.loaded == ["B", "C", "D"])

        // B carried below D.
        var r = try #require(TabListReorder(tab: "B", ids: before, heights: Array(repeating: 52, count: 5), spacing: 6,
                                            scroll: 0, availability: .enabled))
        r.move(dy: 120, scroll: 0)
        let after = r.order
        #expect(after == ["A", "C", "D", "B", "E"] && r.commit == TabSlide.Move(tab: "B", before: "E"))

        let moving = pages.pages(current: "C", in: after, atRest: false)
        #expect(moving.first { $0.slot == 0 }?.tabId == "C", "C still shown")
        #expect(moving.filter(\.loaded).map(\.tabId).sorted() == ["B", "C", "D"], "nothing loads again, nothing dropped")
        #expect(moving.first { $0.tabId == "B" }?.slot == 2, "B two away now, its page kept")
        pages.drew(moving)
        let rest = pages.pages(current: "C", in: after, atRest: true)
        #expect(rest.filter(\.loaded).map(\.tabId).sorted() == ["A", "B", "C", "D"], "at rest the new neighbour A loads")
    }
}
