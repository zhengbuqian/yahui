import Foundation
import Testing
@testable import AppState

@Suite("Sidebar motion")
struct SidebarMotionTests {
    // MARK: - The sidebar's room

    /// The column's width is kept only while it is shown at rest: the frames of a slide are not widths.
    @Test func theWidthIsKeptOnlyWhileShownAtRest() {
        var c = SidebarColumnWidth(sidebarVisible: true, width: 270)
        c.measured(260, visible: true)
        #expect(c.width == 260)
        c.measured(120, visible: false)
        #expect(c.width == 260, "a frame of the slide out")
        c.settle(visible: false)
        c.measured(300, visible: false)
        #expect(c.width == 260, "hidden: nothing to measure")
        c.measured(150, visible: true)
        #expect(c.width == 260, "a frame of the slide in")
        c.settle(visible: true)
        c.measured(280, visible: true)
        #expect(c.width == 280)
    }

    @Test func aSidebarNeverShownOpensAtItsExpectedWidth() {
        let c = SidebarColumnWidth(sidebarVisible: false, width: 270)
        #expect(c.width == 270 && !c.moving(visible: false) && c.moving(visible: true))
    }

    // MARK: - Peek

    private func shown() -> SidebarPeek {
        var p = SidebarPeek()
        guard case .startDwell(let t) = p.send(.enteredEdge).effect else { fatalError() }
        p.send(.dwellElapsed(timer: t, buttonDown: false))
        return p
    }

    @Test func restingAtTheEdgeShowsAndPassingDoesNot() {
        var p = SidebarPeek()
        let e = p.send(.enteredEdge).effect
        #expect(p.phase == .armed)
        #expect(p.send(.enteredEdge).effect == .none, "a move while armed keeps the running dwell")
        p.send(.leftEdge)
        guard case .startDwell(let t) = e else { Issue.record("no dwell"); return }
        p.send(.dwellElapsed(timer: t, buttonDown: false))
        #expect(p.phase == .hidden, "a pass-through: the dwell's end finds it hidden")
        #expect(shown().phase == .shown)
    }

    @Test func aDragAtTheEdgeNeverOpens() {
        var p = SidebarPeek()
        guard case .startDwell(let t) = p.send(.enteredEdge).effect else { Issue.record("no dwell"); return }
        p.send(.dwellElapsed(timer: t, buttonDown: true))
        #expect(p.phase == .hidden)
    }

    @Test func leavingHidesAfterGraceAndComingBackKeepsIt() {
        var p = shown()
        guard case .startGrace(let t1) = p.send(.leftPanel).effect else { Issue.record("no grace"); return }
        #expect(p.phase == .leaving && p.visible)
        p.send(.enteredPanel)
        p.send(.graceElapsed(timer: t1))
        #expect(p.phase == .shown, "back within the grace")
        guard case .startGrace(let t2) = p.send(.leftPanel).effect else { Issue.record("no grace"); return }
        p.send(.graceElapsed(timer: t1))
        #expect(p.phase == .leaving, "a stale timer is ignored")
        p.send(.graceElapsed(timer: t2))
        #expect(p.phase == .hidden)
        guard case .startDwell = p.send(.enteredEdge).effect else { Issue.record("the edge opens it again"); return }
    }

    /// Switching workspace from the panel keeps it: it leaves only after the pointer does.
    @Test func aPickedRowKeepsThePanelUntilThePointerLeaves() {
        var p = shown()
        p.send(.rowPicked)
        #expect(p.phase == .shown, "a pick keeps the panel")
        p.send(.rowPicked)
        #expect(p.phase == .shown, "so does the next one")
        guard case .startGrace(let t) = p.send(.leftPanel).effect else { Issue.record("no grace"); return }
        p.send(.graceElapsed(timer: t))
        #expect(p.phase == .hidden, "the pointer left: gone after the grace")
        // A pick during a grace (a stale exit while the list redraws): the pointer is in the panel.
        var q = shown()
        guard case .startGrace(let t2) = q.send(.leftPanel).effect else { Issue.record("no grace"); return }
        q.send(.rowPicked)
        q.send(.graceElapsed(timer: t2))
        #expect(q.phase == .shown && q.pointerInside)
    }

    @Test func escapeHides() {
        var p = shown()
        let esc = p.send(.escape(atEdge: false))
        #expect(esc.handled && p.phase == .hidden)
        #expect(!p.send(.escape(atEdge: false)).handled, "Esc passes on when nothing shows")
    }

    @Test func aMenuOrARenameKeepsIt() {
        var p = shown()
        p.send(.hold(.menu, true))
        #expect(p.send(.leftPanel).effect == .none && p.phase == .shown, "a context menu keeps it")
        #expect(!p.send(.escape(atEdge: false)).handled, "Esc closes the menu, not the panel")
        guard case .startGrace(let t) = p.send(.hold(.menu, false)).effect else { Issue.record("no grace"); return }
        p.send(.hold(.rename, true))
        p.send(.graceElapsed(timer: t))
        #expect(p.phase == .shown, "a rename field keeps it")
        guard case .startGrace(let t2) = p.send(.hold(.rename, false)).effect else { Issue.record("no grace"); return }
        p.send(.graceElapsed(timer: t2))
        #expect(p.phase == .hidden)
    }

    @Test func aHoldEndedWithThePointerInsideKeepsIt() {
        var p = shown()
        p.send(.hold(.rename, true))
        #expect(p.send(.hold(.rename, false)).effect == .none && p.phase == .shown)
    }

    @Test func holdsWhileHiddenDoNothing() {
        var p = SidebarPeek()
        p.send(.hold(.menu, true))
        #expect(p.holds.isEmpty)
        #expect(p.send(.hold(.menu, false)).effect == .none)
    }

    @Test func toggleSidebarHandsOver() {
        var p = shown()
        p.send(.hold(.menu, true))
        p.send(.reset)
        #expect(p.phase == .hidden && p.holds.isEmpty)
    }

    @Test func dismissedAtTheEdgeItWaitsForThePointerToLeave() {
        var p = shown()
        p.send(.escape(atEdge: true))
        #expect(p.send(.enteredEdge).effect == .none, "uncovered under a still pointer: no reopening")
        p.send(.leftEdge)
        guard case .startDwell = p.send(.enteredEdge).effect else { Issue.record("back at the edge it opens"); return }
        var q = shown()
        q.send(.escape(atEdge: false))
        guard case .startDwell = q.send(.enteredEdge).effect else { Issue.record("dismissed away from the edge: no wait"); return }
    }
}
