import Foundation
import Testing
@testable import AppState

// Whether the window draws a terminal of a tab (`AppModel.drawsTerminal`), and whether a screen
// that shows one pane of the displayed tab does (`AppModel.onePaneTabWithoutTerminal`): without one
// it holds no view of the tab, so it never takes the tab's size or focus in the runtime.

/// t1 (p1, p2) with both panes' terminals bound to a conversation: both show their chat.
@MainActor
private func chatClient() -> FakeClient {
    managedClient { cat in
        cat.terminals[0].agentKind = "codex"
        cat.terminals[0].chatBinding = .bound(conversationId: "conv-1", token: "t", agentKind: "codex", agentName: nil)
        cat.terminals[1].chatBinding = .bound(conversationId: "conv-2", token: "t", agentKind: "claude", agentName: nil)
    }
}

@Suite("A tab drawn without a terminal") @MainActor
struct ChatOnlyTabTests {
    @Test func everyPaneInChatDrawsNoTerminal() async {
        let m = await zoomModel(chatClient())
        #expect(m.paneMode("m1", "p1") == .chat && m.paneMode("m1", "p2") == .chat)
        #expect(!m.drawsTerminal(in: m.displayedTab!))
        // One pane switched to its terminal: the tab draws it; switched back, it does not.
        m.togglePaneMode("m1", "p2")
        #expect(m.drawsTerminal(in: m.displayedTab!))
        m.togglePaneMode("m1", "p2")
        #expect(!m.drawsTerminal(in: m.displayedTab!))
    }

    @Test func aMixedTabDrawsItsTerminal() async {
        // p1 a shell, p2 in its chat.
        let m = await zoomModel(zoomClient())
        #expect(m.paneMode("m1", "p2") == .chat)
        #expect(m.drawsTerminal(in: m.displayedTab!))
    }

    /// A chat pane shown alone hides the terminals behind it: this window's maximize and Herdr's
    /// zoom alike. Restored, they are drawn again.
    @Test func aChatPaneShownAloneHidesTheTerminals() async {
        // Without Herdr's zoom (p1 a shell, p2 in its chat): this window's maximize.
        let m = await zoomModel(managedClient {
            $0.terminals[1].chatBinding = .bound(conversationId: "conv-2", token: "t", agentKind: "claude", agentName: nil)
        })
        #expect(m.drawsTerminal(in: m.displayedTab!))
        m.toggleMaximize("m1", "p2")
        #expect(m.shownAlone(in: m.displayedTab!) == "p2")
        #expect(!m.drawsTerminal(in: m.displayedTab!))
        m.toggleMaximize("m1", "p2")
        #expect(m.drawsTerminal(in: m.displayedTab!))

        let z = await zoomModel(zoomClient(zoomed: "p2"))
        #expect(z.shownAlone(in: z.displayedTab!) == "p2" && z.paneMode("m1", "p2") == .chat)
        #expect(!z.drawsTerminal(in: z.displayedTab!), "Herdr's zoom on a chat pane")
        // A terminal shown alone is drawn.
        let t = await zoomModel(zoomClient(zoomed: "p1"))
        #expect(t.drawsTerminal(in: t.displayedTab!))
    }

    /// A folded pane's header is in the grid and a tap unfolds it: a folded terminal counts.
    @Test func aFoldedTerminalCounts() async {
        let m = await zoomModel(zoomClient())
        let tab = m.displayedTab!
        m.window.focusPane("p2", in: tab.id)
        m.window.fold(["p1"], in: tab)
        m.window.setPaneFit(PaneFit(folded: ["p1"]), in: tab.id)
        #expect(m.window.pinnedFolds(in: tab).contains("p1"))
        #expect(m.drawsTerminal(in: m.displayedTab!))
    }

    /// A pane being created: a shell's counts at once; an agent's draws its starting chat.
    @Test func aPaneBeingCreated() async {
        let m = await zoomModel(chatClient())
        _ = m.showPending(machineId: "m1", runtimeId: "r1", workspaceId: "w1", tabId: "t1", place: .split(origin: "p1", direction: .down),
                          launch: AgentLaunchRequest(agent: "claude", yolo: false, name: "Claude Code"), originTab: nil)
        #expect(m.displayedTab?.paneIds.count == 3)
        #expect(!m.drawsTerminal(in: m.displayedTab!), "an agent's starting chat")
        let shell = m.showPending(machineId: "m1", runtimeId: "r1", workspaceId: "w1", tabId: "t1",
                                  place: .split(origin: "p2", direction: .right), launch: nil, originTab: nil)
        #expect(m.displayedTab?.paneIds.contains(shell.id) == true)
        #expect(m.drawsTerminal(in: m.displayedTab!), "a shell being created")
    }

    /// A pane with no agent is always a terminal, whatever mode was set for it; a pane of another
    /// kind has none.
    @Test func aShellIsAlwaysATerminalAnotherKindNever() async {
        let m = await zoomModel(chatClient())
        m.window.selectTab("t2", in: "w1")
        m.chats.setMode(.chat, machineId: "m1", paneId: "p3")
        #expect(m.paneMode("m1", "p3") == .terminal)
        #expect(m.drawsTerminal(in: m.displayedTab!))
        let browser = m.catalog.catalog("m1")!.tab("t3")!
        #expect(!m.drawsTerminal(in: browser, machineId: "m1"))
    }

    /// A screen that shows one pane of the displayed tab, its focused pane (the iPhone's), draws no
    /// terminal of the tab while that pane shows its chat or has no terminal; the tab's other panes
    /// do not count.
    @Test func theFocusedPaneAloneDecidesForAOnePaneScreen() async {
        // p1 a shell, p2 in its chat.
        let m = await zoomModel(zoomClient())
        m.window.focusPane("p1", in: "t1")
        #expect(m.onePaneTabWithoutTerminal == nil)
        m.window.focusPane("p2", in: "t1")
        #expect(m.onePaneTabWithoutTerminal == "t1", "on the chat pane, though the tab has a terminal")
        #expect(m.drawsTerminal(in: m.displayedTab!), "the window draws p1's terminal")
        m.togglePaneMode("m1", "p2")
        #expect(m.onePaneTabWithoutTerminal == nil, "p2 shows its terminal")
        m.togglePaneMode("m1", "p2")
        #expect(m.onePaneTabWithoutTerminal == "t1")
        // Another tab displayed: the rule names that one (a shell: none).
        m.window.selectTab("t2", in: "w1")
        #expect(m.onePaneTabWithoutTerminal == nil)
        // A pane of another kind.
        m.select(rowId: "n-w2")
        #expect(m.displayedTab?.id == "t3" && m.onePaneTabWithoutTerminal == "t3")
        #expect(!m.drawsTerminal("m1", paneId: "p4"))
    }

    /// A focused pane being created: an agent's draws its starting chat; a shell's counts as its terminal.
    @Test func aFocusedPaneBeingCreated() async {
        let m = await zoomModel(zoomClient())
        let agent = m.showPending(machineId: "m1", runtimeId: "r1", workspaceId: "w1", tabId: "t1", place: .split(origin: "p1", direction: .down),
                                  launch: AgentLaunchRequest(agent: "claude", yolo: false, name: "Claude Code"), originTab: nil)
        #expect(m.window.focusedPane(in: m.displayedTab!) == agent.id)
        #expect(m.onePaneTabWithoutTerminal == "t1")
        let shell = m.showPending(machineId: "m1", runtimeId: "r1", workspaceId: "w1", tabId: "t1",
                                  place: .split(origin: "p1", direction: .right), launch: nil, originTab: nil)
        #expect(m.window.focusedPane(in: m.displayedTab!) == shell.id)
        #expect(m.onePaneTabWithoutTerminal == nil)
    }
}
