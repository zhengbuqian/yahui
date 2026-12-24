import Foundation
import Testing
@testable import AppState

@MainActor
@Suite("Chat renderer & multi-observer")
struct ChatRendererAndObserverTests {
    @Test func perPaneRendererTogglesIndependently() {
        let store = ChatStore(storage: MemoryStorage())
        // The panes start from the web page (the setting's Web), whatever the default.
        store.useRenderer(.web)
        #expect(store.renderer(machineId: "m1", paneId: "p1") == .web)
        #expect(store.renderer(machineId: "m1", paneId: "p2") == .web)

        store.toggleRenderer(machineId: "m1", paneId: "p1")
        #expect(store.renderer(machineId: "m1", paneId: "p1") == .zerokit)
        #expect(store.renderer(machineId: "m1", paneId: "p2") == .web)

        store.toggleRenderer(machineId: "m1", paneId: "p1")
        #expect(store.renderer(machineId: "m1", paneId: "p1") == .web)

        store.toggleSplitRenderer(machineId: "m1", paneId: "p1")
        #expect(store.renderer(machineId: "m1", paneId: "p1") == .split)
        #expect(store.renderer(machineId: "m1", paneId: "p2") == .web)

        store.toggleSplitRenderer(machineId: "m1", paneId: "p1")
        #expect(store.renderer(machineId: "m1", paneId: "p1") == .zerokit)
    }

    @Test func sessionFansOutToSinkAndExtraObservers() {
        let h = FakeConversation()
        h.head = ConversationHeaderValue(
            conversationId: "conv-1",
            agentKind: "codex",
            generation: "g1",
            revision: "1",
            title: "Demo",
            capabilitiesJSON: #"{"available":["prompt.submit"]}"#
        )
        h.stamps = ["i1": "1"]
        h.itemJSON = [
            "i1": #"{"id":"i1","position":"100","revision":"1","kind":"user_message","blocks":[{"type":"text","body":{"text":"hello"}}]}"#
        ]

        let session = ChatSession(machineId: "m1", conversationId: "conv-1", handle: h)
        var sinkPushes: [ChatPush] = []
        var observerPushes: [ChatPush] = []

        session.sink = { sinkPushes.append($0) }
        let observerId = session.addObserver { observerPushes.append($0) }

        #expect(sinkPushes.contains { if case .apply = $0 { return true } else { return false } })
        #expect(observerPushes.contains { if case .apply = $0 { return true } else { return false } })

        let sinkCountBeforePatch = sinkPushes.count
        let observerCountBeforePatch = observerPushes.count

        h.stamps["i2"] = "2"
        h.itemJSON["i2"] = #"{"id":"i2","position":"200","revision":"2","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"world"}}]}"#
        session.refresh()

        #expect(sinkPushes.count > sinkCountBeforePatch)
        #expect(observerPushes.count > observerCountBeforePatch)

        session.removeObserver(observerId)
        let obsCountAfterRemove = observerPushes.count
        h.stamps["i3"] = "3"
        h.itemJSON["i3"] = #"{"id":"i3","position":"300","revision":"3","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"more"}}]}"#
        session.refresh()

        #expect(observerPushes.count == obsCountAfterRemove)
        #expect(sinkPushes.count > sinkCountBeforePatch + 1)
    }
}
