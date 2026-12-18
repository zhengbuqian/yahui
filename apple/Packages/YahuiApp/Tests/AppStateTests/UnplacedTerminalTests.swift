import Foundation
import Testing
@testable import AppState

/// Unplaced terminals: the peek, Open in New Tab, Open Beside / Open Below, their drops and Remove
/// Finished Terminals, decided by the runtime's capabilities and the catalog's fields.
@Suite("Unplaced terminals") @MainActor
struct UnplacedTerminalTests {
    /// x7: live, labelled with w2; x8: live, no workspace; x9: finished, labelled with w2.
    static func client(_ extra: [String] = ["tab.create:existing", "pane.split:existing", "terminal.unplace"]) -> FakeClient {
        managedClient(extra: extra) { cat in
            cat.terminals.append(TerminalInfo(id: "x7", runtimeId: "r1", label: "build", live: true, workspaceId: "w2"))
            cat.terminals.append(TerminalInfo(id: "x8", runtimeId: "r1", label: "logs", live: true))
            cat.terminals.append(TerminalInfo(id: "x9", runtimeId: "r1", label: "old", live: false, workspaceId: "w2"))
        }
    }

    @Test func theArrowKeysStepOntoLiveTerminalsOnly() {
        let row = SidebarItem(id: "n-w1", kind: .row, section: .machines, depth: 0)
        let live = SidebarItem(id: "terminal:m1:x7", kind: .terminal, section: .machines, depth: 1, machineId: "m1",
                               terminal: TerminalInfo(id: "x7", runtimeId: "r1", label: "build", live: true))
        let ended = SidebarItem(id: "terminal:m1:x9", kind: .terminal, section: .machines, depth: 1, machineId: "m1",
                                terminal: TerminalInfo(id: "x9", runtimeId: "r1", label: "done", live: false))
        let items = [row, live, ended]
        #expect(SidebarItems.selectable(items).map(\.id) == ["n-w1", "terminal:m1:x7"])
        #expect(SidebarItems.step(items, from: "n-w1", by: 1)?.id == "terminal:m1:x7")
        #expect(SidebarItems.step(items, from: "terminal:m1:x7", by: 1)?.id == "terminal:m1:x7", "the finished one is passed over")
    }

    @Test func returnOnALiveTerminalsLineShowsItAndKeepsTheSelection() async {
        let m = await startedModel(Self.client())
        m.select(rowId: "n-w1")
        #expect(!m.showPeekAtCursor(), "on no terminal's line Return goes to the selected row")
        #expect(m.peek == nil)
        m.sidebar.terminalCursor = SidebarTerminalCursor(line: "terminal:m1:x7", terminal: TerminalPeek(machineId: "m1", terminalId: "x7"))
        #expect(m.showPeekAtCursor())
        #expect(m.peek == TerminalPeek(machineId: "m1", terminalId: "x7"))
        #expect(m.window.selectedRowId == "n-w1", "the workspace stays selected")
        m.select(rowId: "n-w1")
        #expect(m.sidebar.terminalCursor == nil, "a selected row takes the keyboard's place")
    }

    static func cursor(_ id: String) -> SidebarTerminalCursor {
        SidebarTerminalCursor(line: SidebarItem.terminalId("m1", id), terminal: TerminalPeek(machineId: "m1", terminalId: id))
    }

    /// Arrowed onto x7, shown, opened in a new tab: the keyboard leaves its line, and Return on the
    /// selected workspace row is that row's again.
    @Test func placingTheTerminalAtTheCursorLeavesItsLine() async {
        let c = Self.client()
        c.submitResult = { _ in SubmitOutcome(commandId: "c", status: .accepted, resultJSON: #"{"tab_id":"t9","pane_id":"p9"}"#) }
        let m = await startedModel(c)
        m.select(rowId: "n-w1")
        m.sidebar.terminalCursor = Self.cursor("x7")
        #expect(m.showPeekAtCursor())
        let task = Task { await m.openInNewTab(terminalId: "x7", machineId: "m1") }
        await settle { !c.submits.isEmpty }
        await change(c, m) { cat in
            cat.workspaces[1].tabIds.append("t9")
            cat.tabs.append(TabInfo(id: "t9", workspaceId: "w2", runtimeId: "r1", label: "build", order: 1, paneIds: ["p9"], layout: .pane("p9")))
            cat.panes.append(PaneInfo(id: "p9", runtimeId: "r1", workspaceId: "w2", tabId: "t9", content: .terminal("x7")))
            if let i = cat.terminals.firstIndex(where: { $0.id == "x7" }) { cat.terminals[i].paneIds = ["p9"] }
        }
        await task.value
        #expect(m.sidebar.terminalCursor == nil, "placed: the keyboard is on no terminal's line")
        #expect(!m.showPeekAtCursor(), "Return goes to the selected row")
    }

    /// The cursor's terminal ended (or was placed elsewhere): Return is not swallowed, the line is left.
    @Test func aCursorOnATerminalNoLongerUnplacedTakesNoReturn() async {
        let c = Self.client()
        let m = await startedModel(c)
        m.select(rowId: "n-w1")
        m.sidebar.terminalCursor = Self.cursor("x8")
        await change(c, m) { cat in
            if let i = cat.terminals.firstIndex(where: { $0.id == "x8" }) { cat.terminals[i].live = false }
        }
        #expect(!m.showPeekAtCursor())
        #expect(m.sidebar.terminalCursor == nil && m.peek == nil)
        // Removing the terminal the keyboard is on leaves its line too.
        m.sidebar.terminalCursor = Self.cursor("x9")
        await m.removeTerminal("m1", "x9")
        #expect(m.sidebar.terminalCursor == nil)
    }

    /// Arrowed onto x7, then a click on x8's line: the keyboard's place is x8's line.
    @Test func aClickOnAnotherTerminalMovesTheCursor() async {
        let m = await startedModel(Self.client())
        m.select(rowId: "n-w1")
        m.sidebar.terminalCursor = Self.cursor("x7")
        m.showPeek(terminalId: "x8", machineId: "m1")
        #expect(m.sidebar.terminalCursor == Self.cursor("x8"))
        m.showPeek(terminalId: "x9", machineId: "m1")
        #expect(m.sidebar.terminalCursor == Self.cursor("x8"), "a finished terminal is not shown: the cursor stays")
    }

    /// New Workspace on iPhone and iPad: a machine with two runtimes names each choice's runtime, also with
    /// "Show backends" off (the two would read the same); a machine with one names none.
    @Test func newWorkspaceChoicesOfOneMachineNameTheirRuntimes() async {
        let c = managedClient { cat in
            cat.runtimes.append(RuntimeInfo(id: "r2", backend: "herdr-core", sessionName: "default", epoch: "e2", live: true,
                                            capabilities: ["workspace.create"]))
        }
        let m = await startedModel(c)
        m.preferences.showBackends = false
        let targets = m.newWorkspaceTargets
        #expect(targets.count == 2)
        let labels = targets.map { m.newWorkspaceLabel(machineId: $0.machine.id, runtime: $0.runtime) }
        #expect(labels == targets.map { RuntimeLabel(machine: m.machineName("m1"), runtime: $0.runtime.displayName) })
        #expect(labels.count == 2 && labels[0] != labels[1], "two choices read differently")
        let one = await startedModel(managedClient())
        #expect(one.newWorkspaceTargets.map { one.newWorkspaceLabel(machineId: $0.machine.id, runtime: $0.runtime) }
                == [RuntimeLabel(machine: one.machineName("m1"))])
    }

    @Test func menuEntriesFollowTheCapabilities() async {
        let m = await startedModel(Self.client(["terminal.unplace"]))
        m.select(rowId: "n-w1")
        #expect(m.canOpenInNewTab(terminalId: "x7", machineId: "m1") == .hidden, "no tab.create:existing")
        #expect(m.canPlace(terminalId: "x7", machineId: "m1") == .hidden, "no pane.split:existing")
        let full = await startedModel(Self.client())
        full.select(rowId: "n-w1")
        #expect(full.canOpenInNewTab(terminalId: "x7", machineId: "m1") == .enabled)
        #expect(full.canPlace(terminalId: "x7", machineId: "m1") == .enabled)
        #expect(full.canOpenInNewTab(terminalId: "x9", machineId: "m1") == .hidden, "a finished terminal is only removed")
        #expect(full.canPlace(terminalId: "x9", machineId: "m1") == .hidden)
        #expect(full.canOpenInNewTab(terminalId: "x1", machineId: "m1") == .hidden, "a placed terminal")
    }

    @Test func openInNewTabPicksTheLabelledWorkspaceElseTheDisplayedOneElseTheFirst() async {
        let m = await startedModel(Self.client())
        #expect(m.newTabWorkspace(terminalId: "x7", machineId: "m1") == w2, "its label, nothing displayed")
        #expect(m.newTabWorkspace(terminalId: "x8", machineId: "m1") == w1, "nothing displayed: the runtime's first workspace")
        #expect(m.canOpenInNewTab(terminalId: "x8", machineId: "m1") == .enabled)
        m.select(rowId: "n-w2")
        #expect(m.newTabWorkspace(terminalId: "x7", machineId: "m1") == w2, "its label")
        #expect(m.newTabWorkspace(terminalId: "x8", machineId: "m1") == w2, "the displayed workspace before the first")
        m.select(rowId: "n-w1")
        #expect(m.newTabWorkspace(terminalId: "x7", machineId: "m1") == w2, "its label wins over the displayed workspace")
        #expect(m.newTabWorkspace(terminalId: "x8", machineId: "m1") == w1, "the displayed workspace")
        #expect(m.canOpenInNewTab(terminalId: "x8", machineId: "m1") == .enabled)
    }

    /// A workspace of the machine's other runtime shown: the terminal goes to its own runtime's first workspace
    /// as the sidebar draws them, whatever their `order` says.
    @Test func aWorkspaceOfAnotherRuntimeShownGivesTheRuntimesFirstWorkspace() async {
        let c = managedClient(extra: ["tab.create:existing"]) { cat in
            cat.runtimes.append(RuntimeInfo(id: "r2", backend: "herdr-core", sessionName: "default", epoch: "e2", live: true,
                                            capabilities: ["tab.create", "tab.create:existing"]))
            cat.workspaces.append(WorkspaceInfo(id: "w8", runtimeId: "r2", label: "later", order: 1))
            cat.workspaces.append(WorkspaceInfo(id: "w7", runtimeId: "r2", label: "first", order: 0))
            cat.workspaces.append(WorkspaceInfo(id: "w6", runtimeId: "r2", label: "tree", order: -1, isLinkedWorktree: true))
            cat.terminals.append(TerminalInfo(id: "x8", runtimeId: "r2", label: "logs", live: true))
        }
        c.tree.machines[0].children += ["w8", "w7", "w6"].map {
            SidebarRow(id: "n-\($0)", kind: .workspace, title: $0, machineId: "m1", runtimeId: "r2", workspaceId: $0)
        }
        let m = await startedModel(c)
        m.select(rowId: "n-w1")
        #expect(m.newTabWorkspace(terminalId: "x8", machineId: "m1") == WorkspaceRef(machineId: "m1", workspaceId: "w8"),
                "the first drawn, not the lowest order")
        #expect(m.canOpenInNewTab(terminalId: "x8", machineId: "m1") == .enabled)
    }

    @Test func aLabelOfAnotherRuntimeFallsBackToTheDisplayedWorkspace() async {
        let c = managedClient(extra: ["tab.create:existing"]) { cat in
            cat.runtimes.append(RuntimeInfo(id: "r2", backend: "herdr-core", sessionName: "default", epoch: "e2", live: true,
                                            capabilities: ["tab.create", "tab.create:existing"]))
            cat.terminals.append(TerminalInfo(id: "x7", runtimeId: "r2", label: "build", live: true, workspaceId: "w2"))
        }
        let m = await startedModel(c)
        m.select(rowId: "n-w1")
        #expect(m.newTabWorkspace(terminalId: "x7", machineId: "m1") == nil, "w1 and w2 are r1's; r2 has none")
        #expect(m.canOpenInNewTab(terminalId: "x7", machineId: "m1") == .disabled("No workspace on this runtime"))
        #expect(m.canOpenInNewTab(terminalId: "x7", machineId: "m1", in: w1) == .hidden, "a drop on another runtime's workspace")
    }

    @Test func openInNewTabSendsTabCreateWithTheTerminalAndShowsTheTab() async {
        let c = Self.client()
        c.submitResult = { _ in SubmitOutcome(commandId: "c", status: .accepted, resultJSON: #"{"tab_id":"t9","pane_id":"p9"}"#) }
        let m = await startedModel(c)
        m.select(rowId: "n-w1")
        m.showPeek(terminalId: "x7", machineId: "m1")
        let task = Task { await m.openInNewTab(terminalId: "x7", machineId: "m1") }
        await settle { !c.submits.isEmpty }
        #expect(c.submits.map(\.kind) == ["tab.create"])
        #expect(c.submits.first?.input == #"{"terminal_id":"x7","workspace_id":"w2"}"#)
        #expect(m.peek == nil, "placing the peeked terminal closes the peek")
        await change(c, m) { cat in
            cat.workspaces[1].tabIds.append("t9")
            cat.tabs.append(TabInfo(id: "t9", workspaceId: "w2", runtimeId: "r1", label: "build", order: 1, paneIds: ["p9"], layout: .pane("p9")))
            cat.panes.append(PaneInfo(id: "p9", runtimeId: "r1", workspaceId: "w2", tabId: "t9", content: .terminal("x7")))
            if let i = cat.terminals.firstIndex(where: { $0.id == "x7" }) { cat.terminals[i].paneIds = ["p9"] }
        }
        await task.value
        #expect(m.window.selectedWorkspace == w2)
        #expect(m.displayedTab?.id == "t9")
        #expect(m.focusedPaneId == "p9")
    }

    @Test func openBesideAndBelowSplitTheFocusedPaneOfTheDisplayedTab() async {
        let c = Self.client()
        let m = await startedModel(c)
        #expect(m.canPlace(terminalId: "x8", machineId: "m1") == .disabled("Open a tab on this machine first"), "no tab displayed")
        m.select(rowId: "n-w1")
        await m.place(terminalId: "x8", machineId: "m1", direction: .right)
        await m.place(terminalId: "x8", machineId: "m1", direction: .down)
        #expect(c.submits.map(\.kind) == ["pane.split", "pane.split"])
        #expect(c.submits.map(\.input) == [#"{"direction":"right","pane_id":"p3","terminal":{"terminal_id":"x8"}}"#,
                                           #"{"direction":"down","pane_id":"p3","terminal":{"terminal_id":"x8"}}"#])
    }

    /// Open Beside into a tab of another workspace takes the user there as Open in New Tab does: the
    /// workspace opens (`openRequest`, Home on iPhone follows it), on that tab, the new pane focused.
    @Test func placingOpensTheWorkspaceItWentInto() async {
        let c = Self.client()
        c.submitResult = { _ in SubmitOutcome(commandId: "c", status: .accepted, resultJSON: #"{"pane_id":"p9","terminal_id":"x8"}"#) }
        let m = await startedModel(c)
        m.select(rowId: "n-w1")
        let before = m.window.openRequest?.number ?? 0
        await m.place(terminalId: "x8", machineId: "m1", tabId: "t3", direction: .down)
        #expect(m.window.openRequest?.workspace == w2 && (m.window.openRequest?.number ?? 0) > before)
        #expect(m.window.selectedWorkspace == w2)
        #expect(m.focusArea == .panes)
    }

    @Test func dropRules() async {
        let c = Self.client()
        let m = await startedModel(c)
        m.select(rowId: "n-w1")
        let over = m.terminalDropTarget(terminalId: "x8", machineId: "m1", overTab: "t1")
        #expect(over.offer == PaneDropOffer(swap: false, sides: [.right, .down]), "pane.split takes right and down only")
        #expect(over.move == .enabled && over.swap == .hidden)
        #expect(AppModel.splitDirection(.right) == .right && AppModel.splitDirection(.down) == .down)
        #expect(AppModel.splitDirection(.left) == nil && AppModel.splitDirection(.up) == nil)
        #expect(m.terminalDropTarget(terminalId: "x9", machineId: "m1", overTab: "t1") == .none, "a finished terminal is not dragged")
        #expect(m.canOpenInNewTab(terminalId: "x8", machineId: "m1", in: w2) == .enabled, "a workspace row of its machine and runtime")
        #expect(m.canOpenInNewTab(terminalId: "x8", machineId: "m1", in: WorkspaceRef(machineId: "m2", workspaceId: "w2")) == .hidden)
        // A drop on a plate of a tab not displayed, and on a tab capsule: that tab's focused pane.
        await m.place(terminalId: "x8", machineId: "m1", tabId: "t1", paneId: "p1", direction: .down)
        await m.place(terminalId: "x7", machineId: "m1", tabId: "t3")
        #expect(c.submits.map(\.input) == [#"{"direction":"down","pane_id":"p1","terminal":{"terminal_id":"x8"}}"#,
                                           #"{"direction":"right","pane_id":"p4","terminal":{"terminal_id":"x7"}}"#])
        await m.openInNewTab(terminalId: "x8", machineId: "m1", in: w2)
        #expect(c.submits.last?.kind == "tab.create" && c.submits.last?.input == #"{"terminal_id":"x8","workspace_id":"w2"}"#)
    }

    /// The pointer's drag of an unplaced row: a workspace row, a plate's right or bottom side, a tab capsule.
    @Test func aDragLandsOnAWorkspaceRowAPlateSideOrATab() async {
        let c = Self.client()
        let m = await startedModel(c)
        m.select(rowId: "n-w1")
        let row = CGRect(x: 0, y: 100, width: 200, height: 28)
        let plate = CGRect(x: 300, y: 100, width: 400, height: 300)
        let drag = TerminalPointerDrag()
        drag.workspaceAt = { p in row.contains(p) ? (w2, row) : nil }
        drag.tabFrames = { ["t1": CGRect(x: 300, y: 0, width: 100, height: 30)] }
        drag.plateFrames = { ["p3": plate, "p1": CGRect(x: 0, y: 500, width: 100, height: 100)] }
        drag.begin(terminalId: "x9", machineId: "m1", model: m, at: CGPoint(x: 10, y: 110))
        #expect(drag.dragged == nil && drag.preview == nil, "a finished terminal is not dragged")

        drag.begin(terminalId: "x8", machineId: "m1", model: m, at: CGPoint(x: 10, y: 110))
        #expect(drag.preview == .init(target: .workspace(w2), rect: row))
        drag.moved(to: CGPoint(x: 690, y: 250))
        #expect(drag.preview == .init(target: .beside(tabId: "t2", paneId: "p3", .right), rect: CGRect(x: 500, y: 100, width: 200, height: 300)))
        drag.moved(to: CGPoint(x: 500, y: 390))
        #expect(drag.preview == .init(target: .beside(tabId: "t2", paneId: "p3", .down), rect: CGRect(x: 300, y: 250, width: 400, height: 150)))
        drag.moved(to: CGPoint(x: 310, y: 250))
        #expect(drag.preview == nil, "the left side: pane.split takes right and down only")
        drag.moved(to: CGPoint(x: 500, y: 105))
        #expect(drag.preview == nil, "the top side")
        drag.moved(to: CGPoint(x: 90, y: 550))
        #expect(drag.preview == nil, "a plate of a tab not shown")
        drag.moved(to: CGPoint(x: 350, y: 15))
        #expect(drag.preview?.target == .tab("t1"))
        #expect(drag.release(at: CGPoint(x: 350, y: 15)))
        #expect(drag.dragged == nil && drag.preview == nil)
        // The next drop is refused while this command still runs on the terminal.
        await settle { c.submits.count == 1 && m.commands.tracked.isEmpty }
        #expect(c.submits.last?.kind == "pane.split" && c.submits.last?.input.contains(#""terminal":{"terminal_id":"x8"}"#) == true)

        drag.begin(terminalId: "x8", machineId: "m1", model: m, at: CGPoint(x: 690, y: 250))
        #expect(drag.release(at: CGPoint(x: 690, y: 250)))
        await settle { c.submits.count == 2 && m.commands.tracked.isEmpty }
        #expect(c.submits.last?.input == #"{"direction":"right","pane_id":"p3","terminal":{"terminal_id":"x8"}}"#)
        drag.begin(terminalId: "x8", machineId: "m1", model: m, at: CGPoint(x: 10, y: 110))
        #expect(drag.release(at: CGPoint(x: 10, y: 110)))
        await settle { c.submits.count == 3 }
        #expect(c.submits.last?.kind == "tab.create" && c.submits.last?.input == #"{"terminal_id":"x8","workspace_id":"w2"}"#)
        // Let go over nothing, or cancelled: nothing is sent.
        drag.begin(terminalId: "x8", machineId: "m1", model: m, at: CGPoint(x: 10, y: 110))
        #expect(!drag.release(at: CGPoint(x: 1000, y: 1000)))
        drag.begin(terminalId: "x8", machineId: "m1", model: m, at: CGPoint(x: 10, y: 110))
        drag.cancel()
        for _ in 0..<10 { await Task.yield() }
        #expect(c.submits.count == 3 && drag.preview == nil)
    }

    @Test func removeFinishedTerminalsRemovesOnlyTheFinishedOnes() async {
        let c = Self.client()
        let m = await startedModel(c)
        let group = m.unplacedTerminals(machineId: "m1")["w2"] ?? []
        #expect(group.map(\.id) == ["x7", "x9"])
        #expect(m.canRemoveFinishedTerminals(group.filter(\.live), machineId: "m1") == .hidden, "none finished")
        #expect(m.canRemoveFinishedTerminals(group, machineId: "m1") == .enabled)
        await m.removeFinishedTerminals(group, machineId: "m1")
        #expect(c.submits.map(\.kind) == ["terminal.remove"])
        #expect(c.submits.first?.input == #"{"terminal_id":"x9"}"#)
        let none = await startedModel(managedClient(extra: ["terminal.unplace"]) { cat in
            cat.runtimes[0].capabilities.removeAll { $0 == "terminal.remove" }
            cat.terminals.append(TerminalInfo(id: "x9", runtimeId: "r1", label: "old", live: false, workspaceId: "w2"))
        })
        #expect(none.canRemoveFinishedTerminals(none.unplacedTerminals(machineId: "m1")["w2"] ?? [], machineId: "m1") == .hidden,
                "no terminal.remove")
    }

    @Test func thePeekFollowsTheTerminal() async {
        let c = Self.client()
        let m = await startedModel(c)
        m.select(rowId: "n-w1")
        m.focusArea = .sidebar
        m.showPeek(terminalId: "x9", machineId: "m1")
        #expect(m.peek == nil, "a finished terminal is not peeked")
        m.showPeek(terminalId: "x8", machineId: "m1")
        #expect(m.peek == TerminalPeek(machineId: "m1", terminalId: "x8"))
        #expect(m.focusArea == .panes, "the peek takes the keyboard")
        #expect(m.peekedTerminal?.id == "x8")
        let layout = m.displayedTab?.layout
        #expect(m.window.selectedWorkspace == w1 && m.displayedTab?.id == "t2", "no selection or layout changes")
        #expect(m.displayedTab?.layout == layout)
        await change(c, m) { cat in
            if let i = cat.terminals.firstIndex(where: { $0.id == "x8" }) { cat.terminals[i].live = false }
        }
        #expect(m.peekedTerminal == nil, "it ended: nothing is peeked")
        m.closePeek()
        #expect(m.peek == nil)
    }
}
