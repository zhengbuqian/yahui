import Foundation
import Testing
@testable import AppState

/// The sidebar's flat list: one line per row shown, in display order, every id
/// unique, a collapsed row's lines below it absent.
@Suite("Sidebar lines")
struct SidebarItemsTests {
    static func ws(_ id: String, _ m: String, rt: String = "rt-a", linked: Bool = false, children: [SidebarRow] = []) -> SidebarRow {
        SidebarRow(id: "workspace:\(id)", kind: .workspace, title: id, machineId: m, runtimeId: rt, workspaceId: id,
                   linkedWorktree: linked, children: children)
    }

    /// A shared project on A and B; A with Home (one runtime's, as the client library gives it), a
    /// repository with two worktrees and a plain workspace; B reachable and empty; C unreachable
    /// and empty; two agents.
    static let tree: SidebarTree = {
        let project = SidebarRow(id: "project:alpha", kind: .project, title: "alpha", children: [
            SidebarRow(id: "project:alpha/machine:A", kind: .machine, title: "A", machineId: "A",
                       children: [ws("a1", "A"), ws("a1-wt", "A", linked: true)]),
            SidebarRow(id: "project:alpha/machine:B", kind: .machine, title: "B", machineId: "B", children: [ws("b1", "B")]),
        ])
        let a = SidebarRow(id: "machine:A", kind: .machine, title: "A", machineId: "A", children: [
            SidebarRow(id: "machine:A/home/rt-a", kind: .home, title: "Home", machineId: "A", runtimeId: "rt-a", children: [ws("h1", "A")]),
            ws("r1", "A", children: [ws("r1-wt1", "A", linked: true), ws("r1-wt2", "A", linked: true)]),
            ws("l1", "A"),
        ])
        let b = SidebarRow(id: "machine:B", kind: .machine, title: "B", machineId: "B")
        let c = SidebarRow(id: "machine:C", kind: .machine, title: "C", machineId: "C", reachable: false)
        let agents = [SidebarRow(id: "agent:t1", kind: .agent, title: "claude", subtitle: "r1 / 1", machineId: "A", terminalId: "t1"),
                      SidebarRow(id: "agent:t2", kind: .agent, title: "codex", subtitle: "l1 / 1", machineId: "A", terminalId: "t2")]
        return SidebarTree(sharedProjects: [project], machines: [a, b, c], agents: agents)
    }()

    static func flat(_ tree: SidebarTree = tree, collapsed: Set<String> = [], open: Set<String> = [],
                     runtimes: [String: [RuntimeInfo]] = [:], unplaced: [String: [String?: [TerminalInfo]]] = [:]) -> [SidebarItem] {
        SidebarItems.flatten(tree, collapsed: collapsed, expandedUnplaced: open,
                             runtimes: { runtimes[$0] ?? [] }, unplaced: { unplaced[$0] ?? [:] })
    }

    static func lines(_ items: [SidebarItem]) -> [String] { items.map { "\($0.depth) \($0.id)" } }

    @Test func everythingOpenInDisplayOrder() {
        let items = Self.flat()
        #expect(Self.lines(items) == [
            "0 section:projects",
            "0 project:alpha",
            "1 project:alpha/machine:A",
            "2 workspace:a1", "2 workspace:a1-wt",
            "1 project:alpha/machine:B",
            "2 workspace:b1",
            "0 section:machines",
            "0 machine:A",
            "1 machine:A/home/rt-a",
            "2 workspace:h1",
            "1 workspace:r1",
            "2 workspace:r1-wt1", "2 workspace:r1-wt2",
            "1 workspace:l1",
            "0 machine:B",
            "1 empty:machine:B",
            "0 machine:C",
            "0 section:agents",
            "0 agent:t1", "0 agent:t2",
        ])
        #expect(Set(items.map(\.id)).count == items.count, "ids are unique")
        // Chevrons: machines always; rows with children; leaves none.
        let expanded = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.expanded) })
        #expect(expanded["machine:C"] == .some(true) && expanded["machine:B"] == .some(true))
        #expect(expanded["workspace:r1"] == .some(true) && expanded["workspace:l1"] == .some(nil))
        #expect(expanded["agent:t1"] == .some(nil))
        // A line carries its row without children (cheap to compare), ids the tree's own.
        #expect(items.compactMap(\.row).allSatisfy { $0.children.isEmpty })
        #expect(items.filter { $0.kind == .row }.allSatisfy { $0.row?.id == $0.id })
    }

    @Test func aCollapsedRowsLinesAreAbsent() {
        let items = Self.flat(collapsed: ["machine:A", "project:alpha/machine:B"])
        let ids = items.map(\.id)
        for gone in ["machine:A/home/rt-a", "workspace:h1", "workspace:r1", "workspace:r1-wt1", "workspace:l1", "workspace:b1"] {
            #expect(!ids.contains(gone), "\(gone) is under a collapsed row")
        }
        #expect(items.first { $0.id == "machine:A" }?.expanded == false)
        #expect(items.first { $0.id == "project:alpha/machine:B" }?.expanded == false)
        // Its neighbours keep their places.
        #expect(ids.firstIndex(of: "machine:A")! + 1 == ids.firstIndex(of: "machine:B")!)
        #expect(ids.contains("workspace:a1") && ids.contains("agent:t2"))

        let nested = Self.flat(collapsed: ["workspace:r1"]).map(\.id)
        #expect(!nested.contains("workspace:r1-wt1") && !nested.contains("workspace:r1-wt2"))
        #expect(nested.firstIndex(of: "workspace:r1")! + 1 == nested.firstIndex(of: "workspace:l1")!)
    }

    static let twoRuntimes = [RuntimeInfo(id: "rt-a", backend: "herdr", sessionName: "default", epoch: "e", live: true, capabilities: []),
                              RuntimeInfo(id: "rt-b", backend: "herdr-core", sessionName: "default", epoch: "e", live: true, capabilities: [])]

    /// Machine A runs two runtimes, as the client library gives them: a Home row in each (rt-b's
    /// with a workspace done and unseen), then rt-a's workspaces, then rt-b's own workspace; rt-b
    /// also has two terminals in no workspace.
    static let twoRuntimeTree: SidebarTree = {
        var t = tree
        var home = SidebarRow(id: "machine:A/home/rt-b", kind: .home, title: "Home", machineId: "A", runtimeId: "rt-b",
                              children: [ws("hc", "A", rt: "rt-b")])
        home.status = SidebarRowStatus(state: "done", attention: true, terminalId: "t-hc")
        home.attentionCount = 1
        t.machines[0].children.insert(home, at: 1)
        t.machines[0].children.append(ws("core1", "A", rt: "rt-b"))
        return t
    }()

    static func looseTerminal(_ id: String, rt: String = "rt-a", label: String? = nil, parent: String? = nil, ws: String? = nil) -> TerminalInfo {
        TerminalInfo(id: id, runtimeId: rt, label: label ?? id, live: true, paneIds: [], workspaceId: ws, parentTerminalId: parent)
    }

    /// Every row under the subheader of the runtime it carries, Home rows included, each as the
    /// library gave it; the machine's Unplaced group is the last line of its runtime's.
    @Test func aMachineWithTwoRuntimesHasEverythingUnderItsRuntime() {
        let loose: [String: [String?: [TerminalInfo]]] = ["A": [nil: [Self.looseTerminal("x1", rt: "rt-b"), Self.looseTerminal("x2", rt: "rt-b")]]]
        let items = Self.flat(Self.twoRuntimeTree, open: ["machine:A#rt-b#unplaced"], runtimes: ["A": Self.twoRuntimes], unplaced: loose)
        let a = items.drop { $0.id != "machine:A" }.prefix { $0.id != "machine:B" }
        #expect(Self.lines(Array(a)) == [
            "0 machine:A",
            "1 header:machine:A#rt-a",
            "1 machine:A/home/rt-a", "2 workspace:h1",
            "1 workspace:r1", "2 workspace:r1-wt1", "2 workspace:r1-wt2",
            "1 workspace:l1",
            "1 header:machine:A#rt-b",
            "1 machine:A/home/rt-b", "2 workspace:hc",
            "1 workspace:core1",
            "1 machine:A#rt-b#unplaced", "2 terminal:A:x1", "2 terminal:A:x2",
        ])
        #expect(a.first { $0.id == "header:machine:A#rt-b" }?.text == "herdr-core · default")
        #expect(Set(items.map(\.id)).count == items.count)
        // The Home row's status and attention are the library's, not summed again here.
        let home = a.first { $0.id == "machine:A/home/rt-b" }?.row
        #expect(home?.status == SidebarRowStatus(state: "done", attention: true, terminalId: "t-hc") && home?.attentionCount == 1)

        // A search keeps a match's runtime subheader and Unplaced group above it.
        let found = SidebarItems.flatten(Self.twoRuntimeTree, filter: .all, search: "x2", collapsed: [], expandedUnplaced: [],
                                         runtimes: { $0 == "A" ? Self.twoRuntimes : [] }, unplaced: { loose[$0] ?? [:] })
        #expect(found.map(\.id) == ["section:machines", "machine:A", "header:machine:A#rt-b", "machine:A#rt-b#unplaced", "terminal:A:x2"])
    }

    /// A runtime with terminals in no workspace and no workspace of its own still has its subheader.
    @Test func aRuntimeWithOnlyUnplacedTerminalsHasItsSubheader() {
        let loose: [String: [String?: [TerminalInfo]]] = ["A": [nil: [Self.looseTerminal("x1", rt: "rt-b")]]]
        let ids = Self.flat(runtimes: ["A": Self.twoRuntimes], unplaced: loose).map(\.id)
        let a = ids.drop { $0 != "machine:A" }.prefix { $0 != "machine:B" }
        #expect(Array(a.suffix(2)) == ["header:machine:A#rt-b", "machine:A#rt-b#unplaced"])
        #expect(!ids.contains("machine:A#unplaced"))
    }

    /// The grouping takes the rows as they come: one group per runtime with that runtime's rows,
    /// in the library's order, none changed.
    @Test func groupsHoldTheLibrarysRowsByTheirRuntime() {
        let machine = Self.twoRuntimeTree.machines[0]
        let groups = SidebarGrouping.groups(of: machine, runtimes: Self.twoRuntimes)
        #expect(groups.map(\.runtimeId) == ["rt-a", "rt-b"])
        #expect(groups.flatMap(\.rows).count == machine.children.count)
        for g in groups { #expect(g.rows == machine.children.filter { $0.runtimeId == g.runtimeId }) }
    }

    @Test func unplacedGroupsStartClosed() {
        func term(_ id: String, parent: String? = nil, ws: String? = nil) -> TerminalInfo {
            TerminalInfo(id: id, runtimeId: "rt-a", label: id, live: true, paneIds: [], workspaceId: ws, parentTerminalId: parent)
        }
        let loose: [String: [String?: [TerminalInfo]]] = ["A": [nil: [term("x1"), term("x2", parent: "x1")], "l1": [term("y1", ws: "l1")]]]
        let closed = Self.flat(unplaced: loose)
        let ids = closed.map(\.id)
        #expect(ids.contains("machine:A#unplaced") && ids.contains("workspace:l1#unplaced"))
        #expect(!ids.contains { $0.hasPrefix("terminal:") }, "closed groups show no terminals")
        // A leaf workspace with unplaced terminals opens and closes.
        #expect(closed.first { $0.id == "workspace:l1" }?.expanded == true)

        let open = Self.flat(open: ["machine:A#unplaced", "workspace:l1#unplaced"], unplaced: loose)
        let lines = Self.lines(open)
        let i = lines.firstIndex(of: "1 machine:A#unplaced")!
        #expect(Array(lines[i...].prefix(3)) == ["1 machine:A#unplaced", "2 terminal:A:x1", "3 terminal:A:x2"])
        #expect(lines.contains("2 workspace:l1#unplaced") && lines.contains("3 terminal:A:y1"))
        #expect(Set(open.map(\.id)).count == open.count)
    }

    @Test func emptyStates() {
        let none = Self.flat(SidebarTree())
        #expect(none.map(\.id) == ["section:machines", "empty:machines", "section:agents", "empty:agents"])
        #expect(!none.contains { $0.section == .projects }, "no Projects section without shared projects")
    }

    @Test func aRepeatedIdStillGetsLinesOfItsOwn() {
        var t = Self.tree
        t.agents.append(t.agents[0])
        let items = Self.flat(t)
        #expect(Set(items.map(\.id)).count == items.count)
        #expect(items.filter { $0.row?.id == "agent:t1" }.count == 2)
    }

    @Test func arrowKeysStepThroughRowsOnly() {
        let items = Self.flat(collapsed: ["machine:A"])
        #expect(SidebarItems.step(items, from: nil, by: 1)?.id == "project:alpha")
        #expect(SidebarItems.step(items, from: nil, by: -1)?.id == "agent:t2")
        #expect(SidebarItems.step(items, from: "workspace:b1", by: 1)?.id == "machine:A", "past the section header")
        #expect(SidebarItems.step(items, from: "machine:A", by: 1)?.id == "machine:B", "past the collapsed rows")
        #expect(SidebarItems.step(items, from: "agent:t2", by: 1)?.id == "agent:t2", "stays at the end")
        #expect(SidebarItems.step(items, from: "workspace:h1", by: 1)?.id == "project:alpha", "a hidden selection starts over")
    }
}
