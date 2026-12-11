import AppState
import Foundation
import Testing
@testable import TerminalSession

/// A screen that records the terminals focused while it shows the pool's view.
@MainActor private final class FakeScreen: SessionScreen {
    var focused: [String] = []
    func terminalFocused(_ terminalId: String) { focused.append(terminalId) }
}

@MainActor
private func waitFor(_ cond: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
    let deadline = ContinuousClock.now + .seconds(20)
    while ContinuousClock.now < deadline {
        if cond() { return }
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(2))
    }
    if !cond() { Issue.record("timed out waiting for the condition", sourceLocation: sourceLocation) }
}

/// The iPhone's screens and the iPad's window share one pool and take turns: a size-class
/// change shows one and removes the other, in either order.
@Suite("Shared session pool") @MainActor
struct SharedSessionPoolTests {
    /// The surface factory holds it unowned: kept for the whole test.
    let surf = Surfaces()

    /// The window appears before the iPhone's pane screen has gone (the Duo unfolded): the pane
    /// screen leaving late does not hide the view the window shows now. Then the window leaves (folded
    /// to Home): its view is hidden, kept connected, and shown again when a screen asks for the tab.
    @Test func aScreenThatLeavesLateKeepsTheOtherOnesView() async {
        let c = FakeViewClient()
        c.mode = .rendered
        c.visibility = true
        let shared = SharedSessionPool(pool: TerminalSessionPool(makeSurface: surf.factory))
        let phone = FakeScreen(), window = FakeScreen()
        shared.follow(c)
        let a = shared.display(for: phone, client: c, machineId: "m", tabId: "t1")!
        a.open(cols: 40, rows: 30)
        await waitFor { a.phase == .open }
        #expect(shared.current(for: phone) === a && shared.current(for: window) == nil)

        // The window shows the same tab: the same view, now the window's.
        #expect(shared.display(for: window, client: c, machineId: "m", tabId: "t1") === a)
        #expect(shared.current(for: window) === a && shared.current(for: phone) == nil)
        shared.leave(phone)
        #expect(shared.pool.current === a && !a.hidden, "the late leave of the pane screen hides nothing")

        shared.leave(window)
        #expect(shared.pool.current == nil && a.hidden && shared.pool.hidden.map(\.tabId) == ["t1"])
        #expect(c.views[0].closes == 0, "hidden, still connected")
        #expect(shared.display(for: phone, client: c, machineId: "m", tabId: "t1") === a)
        #expect(c.opened.map(\.tab) == ["t1"], "no second view")
    }

    /// The iPhone's pane screen appears before the window has gone (the Duo folded) and shows
    /// another tab: the window leaving late leaves the pane screen's view alone.
    @Test func theWindowLeavingLateLeavesThePaneScreensView() async {
        let c = FakeViewClient()
        c.mode = .rendered
        c.visibility = true
        let shared = SharedSessionPool(pool: TerminalSessionPool(makeSurface: surf.factory))
        let phone = FakeScreen(), window = FakeScreen()
        shared.follow(c)
        let a = shared.display(for: window, client: c, machineId: "m", tabId: "t1")!
        a.open(cols: 120, rows: 40)
        await waitFor { a.phase == .open }
        let b = shared.display(for: phone, client: c, machineId: "m", tabId: "t2")!
        #expect(a.hidden, "the window's tab is hidden by the pane screen's display")
        shared.leave(window)
        #expect(shared.pool.current === b && shared.current(for: phone) === b)
    }

    /// A terminal taking the keyboard is the business of the screen that shows the view.
    @Test func focusGoesToTheScreenThatShowsTheView() {
        let shared = SharedSessionPool(pool: TerminalSessionPool(makeSurface: surf.factory))
        let c = FakeViewClient()
        let phone = FakeScreen(), window = FakeScreen()
        shared.display(for: phone, client: c, machineId: "m", tabId: "t1")
        shared.terminalFocused("x1")
        shared.display(for: window, client: c, machineId: "m", tabId: "t1")
        shared.terminalFocused("x2")
        #expect(phone.focused == ["x1"] && window.focused == ["x2"])
        // Leaving hides the view; the screen that showed it last still hears of its terminals.
        shared.leave(window)
        shared.terminalFocused("x3")
        #expect(window.focused == ["x2", "x3"] && phone.focused == ["x1"])
    }

    /// A new client closes every view once, and the kept surfaces with them, whichever screen
    /// sees it first; the other screen seeing the same client closes nothing more.
    @Test func aNewClientClosesEveryViewOnce() async {
        let c = FakeViewClient()
        c.mode = .rendered
        c.visibility = true
        let shared = SharedSessionPool(pool: TerminalSessionPool(makeSurface: surf.factory))
        var dropped = 0
        shared.onNewClient = { dropped += 1 }
        let phone = FakeScreen(), window = FakeScreen()
        shared.follow(c)
        #expect(dropped == 1)
        let a = shared.display(for: window, client: c, machineId: "m", tabId: "t1")!
        a.open(cols: 80, rows: 24)
        await waitFor { a.phase == .open }
        shared.follow(c)
        #expect(dropped == 1 && shared.pool.current === a, "the same client closes nothing")

        let c2 = FakeViewClient()
        shared.follow(c2)
        await waitFor { c.views[0].closes == 1 }
        #expect(dropped == 2 && shared.pool.current == nil)
        let b = shared.display(for: phone, client: c2, machineId: "m", tabId: "t1")!
        shared.follow(c2)
        #expect(dropped == 2 && shared.pool.current === b, "the other screen sees the same new client: nothing more closes")
        shared.follow(nil)
        #expect(dropped == 3 && shared.pool.current == nil)
    }
}
