import Foundation
import Testing
@testable import AppState

/// A watched conversation whose live activity says it works is shown as working in the Agents rows and on
/// the phone, even while the backend's status says idle; an unwatched one keeps the backend's status. The
/// activity is the main session's: tasks still running do not make it working.
@MainActor @Suite struct LiveWorkingTests {
    @Test func aWatchedConversationThatWorksIsNotShownIdle() async {
        let c = zoomClient()
        let m = await startedModel(c)
        let cat = m.catalog.catalog("m1")!
        let t = cat.terminals[1]
        #expect(t.chatBinding?.conversationId == "conv-2")
        let row = SidebarRow(id: "a2", kind: .agent, title: "claude", machineId: "m1", runtimeId: "r1", terminalId: t.id,
                             status: SidebarRowStatus(state: "idle", attention: false, terminalId: t.id))
        var idle = t
        idle.status = "idle"
        // Not watched (or not working): the backend's idle.
        #expect(m.withLiveStatus(row).status?.state == "idle")
        #expect(m.withRequests(idle, machineId: "m1").status == "idle")
        // The live state says working.
        #expect(ChatSession.liveWorking(liveJSON: #"{"activity":{"state":"working"}}"#))
        #expect(!ChatSession.liveWorking(liveJSON: #"{"activity":{"state":"idle"}}"#))
        m.chats.setWorking(true, key: ChatStore.key("m1", "conv-2"))
        #expect(m.withLiveStatus(row).status?.state == "working")
        #expect(m.withLiveStatus(row).status?.reason == nil, "working by the conversation has no reason word")
        #expect(SidebarCaption.of(m.withLiveStatus(row), showAgentStatus: true)?.hasSuffix("working") == true)
        #expect(m.withRequests(idle, machineId: "m1").status == "working")
        m.chats.setWorking(false, key: ChatStore.key("m1", "conv-2"))
        #expect(m.withLiveStatus(row).status?.state == "idle")
    }

    /// No hub reaches the machine (or its catalog is stale): the Agents row never shows its agent as working, neither
    /// by the backend's last status nor by its conversation, whose held activity is stale (03.03 §8 "Unreachable").
    /// Other states stay as last known.
    @Test func aRowOfAnUnreachableMachineIsNeverShownWorking() async {
        let m = await startedModel(zoomClient())
        let t = m.catalog.catalog("m1")!.terminals[1]
        func row(_ state: String, reachable: Bool = false, stale: Bool = false) -> SidebarRow {
            SidebarRow(id: "a2", kind: .agent, title: "claude", machineId: "m1", runtimeId: "r1", terminalId: t.id,
                       reachable: reachable, stale: stale, status: SidebarRowStatus(state: state, attention: false, terminalId: t.id))
        }
        #expect(m.withLiveStatus(row("working", reachable: true)).status?.state == "working")
        #expect(m.withLiveStatus(row("working")).status == nil, "unreachable: not working")
        #expect(SidebarCaption.of(m.withLiveStatus(row("working")), showAgentStatus: true)?.hasSuffix("working") != true)
        #expect(m.withLiveStatus(row("working", reachable: true, stale: true)).status == nil, "stale: not working")
        #expect(m.withLiveStatus(row("blocked")).status?.state == "blocked")
        m.chats.setWorking(true, key: ChatStore.key("m1", "conv-2"))
        #expect(m.withLiveStatus(row("idle")).status?.state == "idle", "its conversation's last word is not current either")
        // The activity the client holds while the machine is unreachable is stale: not working.
        #expect(ChatSession.liveWorking(liveJSON: #"{"activity":{"state":"working","freshness":"live"}}"#))
        #expect(!ChatSession.liveWorking(liveJSON: #"{"activity":{"state":"working","freshness":"stale"}}"#))
    }

    /// The main session is idle while two background shells and a sub-agent waiting on them still run: the
    /// live state is not working, and the Agents row keeps the backend's idle.
    @Test func tasksStillRunningDoNotMakeTheRowWorking() async {
        let live = #"{"activity":{"state":"idle","observed_at":"2026-01-01T10:00:00Z"},"requests":[],"queue":[],"#
            + #""tasks":[{"id":"c/task-2","kind":"background_shell","state":"running","launched_by":"t:1.0"},"#
            + #"{"id":"c/agent-1","kind":"background_agent","state":"waiting_background","launched_by":"t:1.1"},"#
            + #"{"id":"c/task-3","kind":"background_shell","state":"running","parent_task_id":"c/agent-1"}]}"#
        #expect(!ChatSession.liveWorking(liveJSON: live))
        let c = zoomClient()
        let m = await startedModel(c)
        let t = m.catalog.catalog("m1")!.terminals[1]
        let row = SidebarRow(id: "a2", kind: .agent, title: "claude", machineId: "m1", runtimeId: "r1", terminalId: t.id,
                             status: SidebarRowStatus(state: "idle", attention: false, terminalId: t.id))
        m.chats.setWorking(ChatSession.liveWorking(liveJSON: live), key: ChatStore.key("m1", "conv-2"))
        #expect(m.withLiveStatus(row).status?.state == "idle")
    }
}
