import Foundation
import Testing
@testable import AppState

// `terminal.seen`: a `done` on screen while the user is at the window is looked at, once per `done`; decided by
// the panes shown, their terminals' statuses and the runtime's capability, never by the agent.

@Suite("Seen marks: what is sent")
struct SeenMarksRuleTests {
    static func p(_ id: String, _ t: String?, _ status: String?) -> SeenMarks.Pane { SeenMarks.Pane(id: id, terminalId: t, status: status) }
    static let panes = [p("p1", "x1", "done"), p("p2", "x2", "working"), p("p3", "x3", "done"), p("p4", nil, nil)]

    static func send(_ panes: [SeenMarks.Pane] = panes, alone: String? = nil, looking: Bool = true, capable: Bool = true,
                     sent: Set<String> = []) -> [String] {
        SeenMarks.toSend(panes: panes, alone: alone, looking: looking, capable: capable, sent: sent)
    }

    /// Every pane on screen whose terminal is `done`, in pane order; no other status, no pane without a terminal.
    @Test func donePanesOnScreen() {
        #expect(Self.send() == ["x1", "x3"])
        for s in ["idle", "working", "blocked", "error", "unknown"] {
            #expect(Self.send([Self.p("p1", "x1", s)]).isEmpty, "\(s)")
        }
    }

    /// A pane shown alone hides the others: only its own `done` counts.
    @Test func onlyThePaneShownAlone() {
        #expect(Self.send(alone: "p3") == ["x3"])
        #expect(Self.send(alone: "p2").isEmpty)
    }

    /// Not at the window (the Mac's window not key, the app not active): nothing.
    @Test func onlyWhileLooking() { #expect(Self.send(looking: false).isEmpty) }

    /// Only where the runtime has `terminal.seen`.
    @Test func onlyWithTheCapability() { #expect(Self.send(capable: false).isEmpty) }

    /// Once per `done`: a terminal sent for is not sent again; one terminal in two panes is sent once.
    @Test func oncePerDone() {
        #expect(Self.send(sent: ["x1"]) == ["x3"])
        #expect(Self.send([Self.p("p1", "x1", "done"), Self.p("p2", "x1", "done")]) == ["x1"])
    }
}

@Suite("Seen marks: the window") @MainActor
struct SeenMarksWindowTests {
    /// w1's t1 (p1 shell x1, p2 claude x2) with x1 and x2 `done`, t2 (p3, x3) `done` too; terminal.seen offered.
    func client(capable: Bool = true) -> FakeClient {
        managedClient(extra: capable ? [SeenMarks.kind] : []) { c in
            for i in c.terminals.indices where ["x1", "x2", "x3"].contains(c.terminals[i].id) { c.terminals[i].status = "done" }
        }
    }

    func model(_ c: FakeClient, key: Bool = true, tab: String = "t1") async -> AppModel {
        let m = await startedModel(c)
        m.window.windowActive = key
        m.select(workspace: WorkspaceRef(machineId: "m1", workspaceId: "w1"))
        m.window.selectTab(tab, in: "w1")
        await idle()
        return m
    }

    /// A few turns of the main actor: what would be sent has been.
    func idle() async {
        for _ in 0..<40 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    func seen(_ c: FakeClient) -> [String] {
        c.lock.withLock { c.submits }.filter { $0.kind == SeenMarks.kind }.compactMap { s in
            (try? JSONSerialization.jsonObject(with: Data(s.input.utf8)) as? [String: Any])?["terminal_id"] as? String
        }
    }

    /// The shown tab's `done` panes, the chat and the terminal alike; not the other tab's.
    @Test func theShownTabsDonePanes() async {
        let c = client()
        let m = await model(c, key: false)
        m.chats.setMode(.chat, machineId: "m1", paneId: "p2")
        m.chats.setMode(.terminal, machineId: "m1", paneId: "p1")
        m.window.windowActive = true
        await settle { seen(c).count >= 2 }
        #expect(Set(seen(c)) == ["x1", "x2"])
        #expect(!seen(c).contains("x3"), "another tab")
    }

    /// A tab shown: its `done` pane is looked at then.
    @Test func aTabShown() async {
        let c = client()
        let m = await model(c)
        await settle { seen(c).count >= 2 }
        m.window.selectTab("t2", in: "w1")
        await settle { seen(c).contains("x3") }
        #expect(seen(c).filter { $0 == "x3" }.count == 1)
    }

    /// A window that is not key looks at nothing; it becomes key: sent then.
    @Test func onlyTheKeyWindow() async {
        let c = client()
        let m = await model(c, key: false)
        await idle()
        #expect(seen(c).isEmpty)
        m.window.windowActive = true
        await settle { seen(c).count >= 2 }
        #expect(Set(seen(c)) == ["x1", "x2"])
    }

    /// A window not on screen (occluded, hidden) looks at nothing.
    @Test func notWhileHidden() async {
        let c = client()
        let m = AppModel(storage: MemoryStorage())
        m.window.windowVisible = false
        m.window.windowActive = true
        m.attach(c)
        await settle { m.refreshCount > 0 }
        m.select(workspace: WorkspaceRef(machineId: "m1", workspaceId: "w1"))
        m.window.selectTab("t1", in: "w1")
        await idle()
        #expect(seen(c).isEmpty)
    }

    /// A pane behind the one shown alone is not looked at.
    @Test func notBehindAPaneShownAlone() async {
        let c = client()
        let m = AppModel(storage: MemoryStorage())
        m.window.setMaximized("p2", in: "t1")
        m.attach(c)
        await settle { m.refreshCount > 0 }
        m.select(workspace: WorkspaceRef(machineId: "m1", workspaceId: "w1"))
        m.window.selectTab("t1", in: "w1")
        m.window.windowActive = true
        await settle { seen(c).contains("x2") }
        await idle()
        #expect(seen(c) == ["x2"])
    }

    /// Without the capability nothing is sent.
    @Test func onlyWithTheCapability() async {
        let c = client(capable: false)
        _ = await model(c)
        await idle()
        #expect(seen(c).isEmpty)
    }

    /// Once per `done`: nothing again while it is in flight or the catalog still says `done`; after the status
    /// comes back `idle`, the next `done` is sent for again.
    @Test func oncePerDone() async {
        let c = client()
        let m = await model(c)
        await settle { seen(c).count >= 2 }
        await change(c, m) { $0.tabs[0].label = "renamed" }
        await idle()
        #expect(seen(c).filter { $0 == "x1" }.count == 1, "still done: not sent again")
        await change(c, m) { cat in cat.terminals[cat.terminals.firstIndex { $0.id == "x1" }!].status = "idle" }
        await change(c, m) { cat in cat.terminals[cat.terminals.firstIndex { $0.id == "x1" }!].status = "done" }
        await settle { seen(c).filter { $0 == "x1" }.count == 2 }
        #expect(seen(c).filter { $0 == "x1" }.count == 2)
    }

    /// A `done` arriving for a pane on screen is looked at at once.
    @Test func aDoneArriving() async {
        let c = managedClient(extra: [SeenMarks.kind])
        let m = await model(c)
        await idle()
        #expect(seen(c).isEmpty)
        await change(c, m) { cat in cat.terminals[cat.terminals.firstIndex { $0.id == "x2" }!].status = "done" }
        await settle { seen(c) == ["x2"] }
        #expect(seen(c) == ["x2"])
    }
}
