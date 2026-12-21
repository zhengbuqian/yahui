import Foundation
import Observation
import Testing
@testable import AppState

/// How narrowly the stores' observation reaches: a view reading one
/// machine is not invalidated by another machine's change.
@Suite("Invalidation") @MainActor
struct InvalidationTests {
    @Test func selectionOnlyInvalidatesTheTwoRowsThatChange() {
        let window = WindowState(storage: MemoryStorage())
        let a = SidebarRow(id: "a", kind: .workspace, title: "a")
        let b = SidebarRow(id: "b", kind: .workspace, title: "b")
        window.select(row: a, workspace: nil)
        #expect(!invalidates({ _ = window[selected: "c"] }, by: {
            window.select(row: b, workspace: nil)
        }))
        #expect(window[selected: b.id])
        #expect(invalidates({ _ = window[selected: b.id] }, by: {
            window.select(row: nil, workspace: nil)
        }))
        #expect(!window[selected: nil])
        #expect(invalidates({ _ = window[selected: a.id] }, by: {
            window.select(row: a, workspace: nil)
        }))
    }

    @Test func workspaceSelectionOnlyInvalidatesTheAffectedWorkspaces() {
        let window = WindowState(storage: MemoryStorage())
        let a = WorkspaceRef(machineId: "m1", workspaceId: "w1")
        let b = WorkspaceRef(machineId: "m2", workspaceId: "w1")
        let other = WorkspaceRef(machineId: "m1", workspaceId: "w2")
        window.select(row: nil, workspace: a)
        #expect(!invalidates({ _ = window[picked: other] }, by: { window.select(row: nil, workspace: b) }))
        #expect(window[picked: b])
        #expect(!window[picked: a])
        #expect(invalidates({ _ = window[picked: b] }, by: { window.select(row: nil, workspace: nil) }))
        #expect(invalidates({ _ = window[picked: a] }, by: { window.select(row: nil, workspace: a) }))
    }

    @Test func navigationIgnoresActivityButTracksFreshnessAndMembership() async {
        let (c, m) = await twoMachines()
        let read = { _ = m.catalog.navigationRevision }
        #expect(!invalidates(read, by: {
            c.catalogs["m1"]?.terminals[0].status = "working"
            m.catalog.refresh(["m1"], from: c)
        }))
        #expect(invalidates(read, by: {
            c.catalogs["m1"]?.stale.toggle()
            m.catalog.refresh(["m1"], from: c)
        }))
        #expect(invalidates(read, by: {
            c.catalogs["m1"]?.tabs.removeLast()
            m.catalog.refresh(["m1"], from: c)
        }))
        #expect(invalidates(read, by: {
            c.catalogs["m1"]?.workspaces.removeLast()
            m.catalog.refresh(["m1"], from: c)
        }))
    }

    @Test func badgeIgnoresLabelsButTracksAttentionAndPaneAvailability() {
        let c = NeedsYouTests.muteClient()
        let m = NeedsYouTests.attached(c)
        let read = { _ = NeedsYou.badge(model: m) }
        #expect(!invalidates(read, by: {
            c.catalogs["m1"]?.terminals[0].label = "renamed"
            m.catalog.refresh(["m1"], from: c)
        }))
        #expect(invalidates(read, by: {
            c.catalogs["m1"]?.terminals[0].alertsMuted = true
            m.catalog.refresh(["m1"], from: c)
        }))
        #expect(NeedsYou.count(model: m) == 2)
        #expect(invalidates(read, by: {
            c.catalogs["m1"]?.panes.removeLast()
            m.catalog.refresh(["m1"], from: c)
        }))
        #expect(NeedsYou.count(model: m) == 1)
        #expect(NeedsYou.count(model: m) == NeedsYou.sections(model: m).flatMap(\.entries).count)
    }

    /// Two machines, each with the fixture's catalog.
    private func twoMachines() async -> (FakeClient, AppModel) {
        let c = Fixture.client()
        var other = Fixture.catalog()
        other.machineId = "m2"
        c.machineList = [Fixture.machine, MachineInfo(id: "m2", label: "other", reachable: true, link: "online")]
        c.catalogs["m2"] = other
        let m = AppModel(storage: MemoryStorage())
        m.attach(c)
        for _ in 0..<200 where m.catalog.catalog("m2") == nil {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        return (c, m)
    }

    /// Whether reading `read` would be invalidated by `change`.
    private func invalidates(_ read: () -> Void, by change: () -> Void) -> Bool {
        final class Flag: @unchecked Sendable { var fired = false }
        let flag = Flag()
        withObservationTracking(read) { flag.fired = true }
        change()
        return flag.fired
    }

    @Test func oneMachinesReadersIgnoreAnotherMachine() async {
        let (c, m) = await twoMachines()
        #expect(m.catalog.catalog("m2") != nil)
        let other = {
            c.catalogs["m2"]?.revision = "\(Int.random(in: 10...99_999))"
            m.catalog.refresh(["m2"], from: c)
        }
        #expect(!invalidates({ _ = m.catalog.catalog("m1") }, by: other))
        #expect(!invalidates({ _ = m.catalog.workspace(WorkspaceRef(machineId: "m1", workspaceId: "w1")) }, by: other))
        #expect(!invalidates({ _ = m.catalog.tabs(WorkspaceRef(machineId: "m1", workspaceId: "w1")) }, by: other))
        // Its own machine, and every machine, still do.
        #expect(invalidates({ _ = m.catalog.catalog("m2") }, by: other))
        #expect(invalidates({ _ = m.catalog.catalogs }, by: other))
    }

    @Test func aMachineWithoutCatalogYetIsNotifiedWhenItArrives() async {
        let (c, m) = await twoMachines()
        c.machineList.append(MachineInfo(id: "m3", label: "third", reachable: true, link: "online"))
        var third = Fixture.catalog()
        third.machineId = "m3"
        #expect(m.catalog.catalog("m3") == nil)
        #expect(invalidates({ _ = m.catalog.catalog("m3") }, by: {
            c.catalogs["m3"] = third
            m.refreshAll()
        }))
        #expect(m.catalog.catalog("m3") != nil)
        #expect(m.catalog.catalogs.keys.sorted() == ["m1", "m2", "m3"])
    }

    /// The unplaced terminals are worked out once per catalog and follow it when it changes.
    @Test func unplacedTerminalsFollowTheCatalog() async {
        let (c, m) = await twoMachines()
        #expect(m.unplacedTerminals(machineId: "m1").isEmpty)
        var cat = c.catalogs["m1"]!
        cat.runtimes[0].capabilities.append("terminal.unplace")
        cat.terminals.append(TerminalInfo(id: "x9", runtimeId: "r1", label: "loose", workspaceId: "w1"))
        cat.revision = "2"
        c.catalogs["m1"] = cat
        #expect(invalidates({ _ = m.unplacedTerminals(machineId: "m1") }, by: { m.catalog.refresh(["m1"], from: c) }))
        #expect(m.unplacedTerminals(machineId: "m1")["w1"]?.map(\.id) == ["x9"])
        #expect(!invalidates({ _ = m.unplacedTerminals(machineId: "m1") }, by: {
            c.catalogs["m2"]?.revision = "7"
            m.catalog.refresh(["m2"], from: c)
        }))
        cat.terminals.removeLast()
        cat.revision = "3"
        c.catalogs["m1"] = cat
        m.catalog.refresh(["m1"], from: c)
        #expect(m.unplacedTerminals(machineId: "m1").isEmpty)
    }

    /// The unplaced terminals are in the order of their labels as Finder compares names (`t2` before `t10`),
    /// terminals of the same label by id, whatever order the catalog lists them in.
    @Test func unplacedTerminalsAreInLabelOrder() async {
        let (c, m) = await twoMachines()
        var cat = c.catalogs["m1"]!
        cat.runtimes[0].capabilities.append("terminal.unplace")
        for (id, label) in [("x1", "t10"), ("x5", "beta"), ("x3", "t2"), ("x4", "alpha"), ("x0", "t2")] {
            cat.terminals.append(TerminalInfo(id: id, runtimeId: "r1", label: label, workspaceId: "w1"))
        }
        cat.revision = "2"
        c.catalogs["m1"] = cat
        m.catalog.refresh(["m1"], from: c)
        #expect(m.unplacedTerminals(machineId: "m1")["w1"]?.map(\.id) == ["x4", "x5", "x0", "x3", "x1"])
    }

    /// A finished terminal in no pane is in no list: only the live ones are listed, in label order.
    @Test func finishedTerminalsAreNotListedAsUnplaced() async {
        let (c, m) = await twoMachines()
        var cat = c.catalogs["m1"]!
        cat.runtimes[0].capabilities.append("terminal.unplace")
        for (id, label, live) in [("x1", "alpha", false), ("x2", "zeta", true), ("x3", "t10", false), ("x4", "beta", true),
                                  ("x5", "t2", false)] {
            cat.terminals.append(TerminalInfo(id: id, runtimeId: "r1", label: label, live: live, workspaceId: "w1"))
        }
        cat.revision = "2"
        c.catalogs["m1"] = cat
        m.catalog.refresh(["m1"], from: c)
        #expect(m.unplacedTerminals(machineId: "m1")["w1"]?.map(\.id) == ["x4", "x2"])
    }

    /// An agent's status change reaches its row's status only: the sidebar's shape (its list)
    /// and the other rows are not invalidated; a renamed row changes the shape.
    @Test func aStatusChangeInvalidatesThatRowOnly() async {
        let (c, m) = await twoMachines()
        #expect(m.sidebar.live(m.sidebar.shape.machines[0].children[0]) == m.sidebar.tree.machines[0].children[0])
        #expect(m.sidebar.shape.machines[0].children[0].status == nil)
        var t = c.tree
        t.machines[0].children[0].status = SidebarRowStatus(state: "working", attention: false, terminalId: "x2")
        t.machines[0].children[0].attentionCount = 0
        let change = {
            c.tree = t
            m.sidebar.refresh(from: c)
        }
        let (other, this) = (m.sidebar.status("n-w2"), m.sidebar.status("n-w1"))
        #expect(!invalidates({ _ = m.sidebar.shape }, by: change))
        // (Applied already: set the old tree back, then the new one, for each reader.)
        let back = { c.tree = Fixture.tree; m.sidebar.refresh(from: c) }
        back()
        #expect(!invalidates({ _ = other.status; _ = other.attentionCount }, by: change))
        back()
        #expect(invalidates({ _ = this.status }, by: change))
        #expect(m.sidebar.status("n-w1").status?.state == "working")
        #expect(m.sidebar.live(m.sidebar.shape.machines[0].children[0]) == m.sidebar.tree.machines[0].children[0])
        t.machines[0].children[0].title = "renamed"
        #expect(invalidates({ _ = m.sidebar.shape }, by: change))
    }

    /// Readers of a machine's runtimes, agents, conversations and remotes are not invalidated by
    /// a status change in its catalog.
    @Test func derivedCatalogValuesIgnoreStatusChanges() async {
        let (c, m) = await twoMachines()
        #expect(m.catalog.agentKind("m1", "x2") == "claude")
        #expect(m.catalog.runtimes("m1").map(\.id) == ["r1"])
        let status = {
            c.catalogs["m1"]?.terminals[1].status = "working"
            c.catalogs["m1"]?.revision = "9"
            m.catalog.refresh(["m1"], from: c)
        }
        #expect(!invalidates({
            _ = m.catalog.agentKind("m1", "x2"); _ = m.catalog.runtimes("m1"); _ = m.catalog.conversationId("m1", "x2")
            _ = m.catalog.remoteURL(WorkspaceRef(machineId: "m1", workspaceId: "w1")); _ = m.unplacedTerminals(machineId: "m1")
            _ = m.catalog.isMovable(WorkspaceRef(machineId: "m1", workspaceId: "w1"))
        }, by: status))
        #expect(m.catalog.catalog("m1")?.terminal("x2")?.status == "working")
        #expect(invalidates({ _ = m.catalog.agentKind("m1", "x2") }, by: {
            c.catalogs["m1"]?.terminals[1].agentKind = "codex"
            c.catalogs["m1"]?.revision = "10"
            m.catalog.refresh(["m1"], from: c)
        }))
        #expect(m.catalog.agentKind("m1", "x2") == "codex")
    }

    /// The sidebar footer and the menus read the selected row and New Workspace's availability:
    /// neither follows an agent's status (both were evaluated again on every one).
    @Test func selectionAndNewWorkspaceIgnoreStatusChanges() async {
        let (c, m) = await twoMachines()
        m.select(rowId: "n-w1")
        #expect(m.selectedRow?.id == "n-w1")
        var t = c.tree
        t.machines[0].children[0].status = SidebarRowStatus(state: "working", attention: false, terminalId: "x2")
        let status = {
            c.tree = t
            m.sidebar.refresh(from: c)
            c.catalogs["m1"]?.terminals[1].status = "working"
            c.catalogs["m1"]?.revision = "9"
            m.catalog.refresh(["m1"], from: c)
        }
        #expect(!invalidates({ _ = m.selectedRow; _ = m.canNewWorkspace; _ = m.menuWorkspace }, by: status))
        #expect(m.sidebar.status("n-w1").status?.state == "working")
        #expect(m.selectedRow?.id == "n-w1" && m.selectedRow?.status == nil)
    }

    @Test func anUnchangedRefreshInvalidatesNothing() async {
        let (c, m) = await twoMachines()
        #expect(!invalidates({ _ = m.catalog.catalogs }, by: { m.catalog.refresh(["m1", "m2"], from: c) }))
    }
}
