import AppState
import Foundation
import Testing
@testable import PhoneState

// `terminal.seen` on the iPhone and the iPad: the pane screen looks at its one pane, the iPad's window at the
// displayed tab's panes; only while the app is active and the lock does not cover it, only with the capability,
// once per `done`.

@MainActor @Suite struct SeenTests {
    let w1 = WorkspaceRef(machineId: "m1", workspaceId: "w1")

    /// MuteTests' machine: w1 with t1 (p1, x1) and t2 (p2a, x2a; p2b, x2b), every terminal `done`.
    func model(_ client: MuteClient? = nil, capabilities: [String] = ["terminal.seen"]) -> AppModel {
        MuteTests().model(client, statuses: ["x1": "done", "x2a": "done", "x2b": "done"], capabilities: capabilities)
    }

    func send(_ m: AppModel, _ scope: SeenScope?, active: Bool = true) -> [String] {
        guard let scope else { return [] }
        return SeenMarks.toSend(panes: scope.panes, alone: scope.alone, looking: active, capable: true, sent: [])
    }

    /// The pane screen: only the pane it shows, the displayed tab's focused pane; not the tab's other pane.
    @Test func thePaneScreensOnePane() {
        let m = model()
        let lock = AppLock(storage: MemoryStorage())
        m.window.selectTab("t2", in: "w1")
        m.window.focusPane("p2b", in: "t2")
        let s = PhoneOnScreen.seenScope(m, lock: lock, window: false, workspace: w1)
        #expect(s?.alone == "p2b")
        #expect(send(m, s) == ["x2b"])
        #expect(send(m, s, active: false).isEmpty, "the app not active")
    }

    /// Home's lists look at no pane; the lock's cover hides every pane.
    @Test func noPaneOnHomeOrUnderTheLock() {
        let m = model()
        let lock = AppLock(storage: MemoryStorage())
        #expect(PhoneOnScreen.seenScope(m, lock: lock, window: false, workspace: nil) == nil)
        lock.required = true
        lock.resignActive(background: false)
        #expect(!lock.showsContent)
        #expect(PhoneOnScreen.seenScope(m, lock: lock, window: false, workspace: w1) == nil)
        #expect(PhoneOnScreen.seenScope(m, lock: lock, window: true, workspace: w1) == nil)
    }

    /// The iPad's window: every pane of the displayed tab, as the Mac's window.
    @Test func theIPadWindowsPanes() {
        let m = model()
        let lock = AppLock(storage: MemoryStorage())
        m.select(workspace: w1)
        m.window.selectTab("t2", in: "w1")
        let s = PhoneOnScreen.seenScope(m, lock: lock, window: true, workspace: nil)
        #expect(s == m.windowSeenScope() && s?.alone == nil)
        #expect(send(m, s) == ["x2a", "x2b"])
    }

    /// Through the model: sent for the pane screen's pane once the app is active, with the capability only.
    @Test func sentWhileActiveWithTheCapability() async {
        let c = MuteClient()
        let m = model(c)
        let lock = AppLock(storage: MemoryStorage())
        m.window.selectTab("t1", in: "w1")
        m.seenScopeReader = { PhoneOnScreen.seenScope(m, lock: lock, window: false, workspace: self.w1) }
        #expect(await c.submitted(1).isEmpty, "the app not active yet")
        m.window.windowActive = true
        let sent = await c.submitted(1)
        #expect(sent["terminal.seen"]?["terminal_id"] as? String == "x1")

        let bare = MuteClient()
        let without = model(bare, capabilities: ["pane.close"])
        without.window.windowActive = true
        without.seenScopeReader = { PhoneOnScreen.seenScope(without, lock: lock, window: false, workspace: self.w1) }
        #expect(await bare.submitted(1).isEmpty, "no terminal.seen")
    }
}
