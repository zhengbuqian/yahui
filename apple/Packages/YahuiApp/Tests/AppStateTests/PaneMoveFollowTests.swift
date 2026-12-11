import Foundation
import Testing
@testable import AppState

/// A pane moved to a new tab or workspace: `pane.move` answers with the pane's id only (on every backend), so
/// the window follows the pane to the tab the catalog lists it in. Once, and not when the user selected
/// another workspace or tab in the meantime.
@Suite("Following a moved pane") @MainActor
struct PaneMoveFollowTests {
    /// The catalog after p1 moved from t1 into a new tab t9 of w1, under `id`.
    static func movedToNewTab(_ id: String = "p1") -> (inout CatalogSnapshot) -> Void {
        { cat in
            cat.workspaces[0].tabIds.append("t9")
            cat.tabs[0].paneIds = ["p2"]
            cat.tabs[0].layout = .pane("p2")
            cat.tabs.append(TabInfo(id: "t9", workspaceId: "w1", runtimeId: "r1", label: "shell", order: 2, paneIds: [id], layout: .pane(id)))
            if let i = cat.panes.firstIndex(where: { $0.id == "p1" }) { cat.panes[i].id = id; cat.panes[i].tabId = "t9" }
        }
    }

    /// w1 shown on t1, p1 focused; `pane.move` answers with `answer`.
    static func model(_ c: FakeClient, answer: String = #"{"pane_id":"p1"}"#) async -> AppModel {
        c.submitResult = { kind in SubmitOutcome(commandId: "c", status: .accepted, resultJSON: kind == "pane.move" ? answer : nil) }
        let m = await startedModel(c)
        m.select(rowId: "n-w1")
        m.window.selectTab("t1", in: "w1")
        m.window.focusPane("p1", in: "t1")
        return m
    }

    @Test func theWindowFollowsOnceTheCatalogListsThePane() async {
        let c = managedClient()
        let m = await Self.model(c)
        await m.movePane("m1", "p1", to: .newTab)
        #expect(c.submits.last?.input == #"{"destination":{"new_tab_in":"w1"},"pane_id":"p1"}"#)
        #expect(m.displayedTab?.id == "t1", "the answer names no tab: the window waits for the catalog")
        await change(c, m, Self.movedToNewTab())
        #expect(m.window.selectedWorkspace == w1)
        #expect(m.displayedTab?.id == "t9")
        #expect(m.window.focusedPanes["t9"] == "p1")
    }

    @Test func theIdTheAnswerNamesIsFollowed() async {
        let c = managedClient()
        let m = await Self.model(c, answer: #"{"pane_id":"p7"}"#)
        await m.movePane("m1", "p1", to: .newTab)
        await change(c, m, Self.movedToNewTab("p7"))
        #expect(m.displayedTab?.id == "t9")
        #expect(m.window.focusedPanes["t9"] == "p7")
    }

    @Test func aCatalogBeforeTheAnswerIsFollowedOnce() async {
        let c = managedClient()
        let m = await Self.model(c)
        c.holds = ["pane.move"]
        let move = Task { await m.movePane("m1", "p1", to: .newTab) }
        await settle { !c.submits.isEmpty }
        await change(c, m, Self.movedToNewTab())
        #expect(m.displayedTab?.id == "t9", "the catalog showed the move before the answer came")
        m.window.selectTab("t2", in: "w1")
        c.release("pane.move")
        await move.value
        #expect(m.displayedTab?.id == "t2", "the answer does not select again")
    }

    @Test func onlyOnce() async {
        let c = managedClient()
        let m = await Self.model(c)
        await m.movePane("m1", "p1", to: .newTab)
        await change(c, m, Self.movedToNewTab())
        #expect(m.displayedTab?.id == "t9")
        m.window.selectTab("t1", in: "w1")
        await change(c, m) { $0.tabs[0].label = "uno" }
        #expect(m.displayedTab?.id == "t1")
    }

    @Test func notAfterTheUserSelectedAnotherTab() async {
        let c = managedClient()
        let m = await Self.model(c)
        await m.movePane("m1", "p1", to: .newTab)
        m.window.selectTab("t2", in: "w1")
        await change(c, m, Self.movedToNewTab())
        #expect(m.displayedTab?.id == "t2")
    }

    @Test func notAfterTheUserSelectedAnotherWorkspaceDuringTheMove() async {
        let c = managedClient()
        let m = await Self.model(c)
        c.holds = ["pane.move"]
        let move = Task { await m.movePane("m1", "p1", to: .newTab) }
        await settle { !c.submits.isEmpty }
        m.select(rowId: "n-w2")
        c.release("pane.move")
        await move.value
        await change(c, m, Self.movedToNewTab())
        #expect(m.window.selectedWorkspace == w2)
    }

    @Test func aRefusedMoveIsNotFollowed() async {
        let c = managedClient()
        let m = await Self.model(c)
        c.submitResult = { _ in SubmitOutcome(commandId: "c", status: .rejected, errorCode: "layout_conflict", errorMessage: "changed") }
        await m.movePane("m1", "p1", to: .newTab)
        await change(c, m, Self.movedToNewTab())
        #expect(m.displayedTab?.id == "t1", "moved by someone else")
    }

    /// The pane's tab closes before the catalog lists the pane in its new workspace: the model shows the
    /// neighbour tab meanwhile, which is not a selection of the user's.
    @Test func toANewWorkspaceThroughItsClosedTab() async {
        let c = managedClient()
        c.submitResult = { _ in SubmitOutcome(commandId: "c", status: .accepted, resultJSON: #"{"pane_id":"p3"}"#) }
        let m = await startedModel(c)
        m.select(rowId: "n-w1")
        m.window.selectTab("t2", in: "w1")
        await m.movePane("m1", "p3", to: .newWorkspace)
        #expect(c.submits.last?.input == #"{"destination":{"new_workspace":true},"pane_id":"p3"}"#)
        await change(c, m) { cat in
            cat.workspaces[0].tabIds = ["t1"]
            cat.tabs.removeAll { $0.id == "t2" }
            cat.panes.removeAll { $0.id == "p3" }
        }
        #expect(m.displayedTab?.id == "t1")
        await change(c, m) { cat in
            cat.workspaces.append(WorkspaceInfo(id: "w9", runtimeId: "r1", label: "shell", order: 3, tabIds: ["t9"]))
            cat.tabs.append(TabInfo(id: "t9", workspaceId: "w9", runtimeId: "r1", label: "shell", order: 0, paneIds: ["p3"], layout: .pane("p3")))
            cat.panes.append(PaneInfo(id: "p3", runtimeId: "r1", workspaceId: "w9", tabId: "t9", content: .terminal("x3")))
        }
        #expect(m.window.selectedWorkspace?.workspaceId == "w9")
        #expect(m.window.selectedTabs["w9"] == "t9")
        #expect(m.window.focusedPanes["t9"] == "p3")
    }
}
