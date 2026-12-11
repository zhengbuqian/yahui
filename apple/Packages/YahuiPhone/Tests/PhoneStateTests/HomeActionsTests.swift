import AppState
import Foundation
import Testing
@testable import PhoneState

/// Home rows' long-press menus and left swipes: which a row offers, from the sources' capabilities.
@MainActor @Suite struct HomeActionsTests {
    let ref = WorkspaceRef(machineId: "m1", workspaceId: "w1")

    private func row(_ id: String, _ kind: HomeRow.Kind) -> HomeRow {
        HomeRow(id: id, kind: kind, title: id, icon: "folder", attention: false, disabled: false, children: [])
    }

    @Test func aWorkspaceRowHasTheWorkspaceMenu() {
        #expect(HomeActions.menu(for: row("m1/w1", .workspace(ref)), sidebar: nil, agentPane: nil) == .workspace(ref))
        // Its own line under its worktrees stands for the same sidebar row.
        let own = row("m1/w1#self", .workspace(ref))
        #expect(HomeActions.sidebarRowId(own) == "m1/w1")
        #expect(HomeActions.menu(for: own, sidebar: nil, agentPane: nil) == .workspace(ref))
    }

    /// A workspace with linked worktrees opens in place, but its menu is still the workspace's.
    @Test func aGroupRowFollowsItsSidebarRow() {
        let group = row("m1/w1", .group)
        let ws = SidebarRow(id: "m1/w1", kind: .workspace, title: "w1", machineId: "m1", workspaceId: "w1")
        #expect(HomeActions.menu(for: group, sidebar: ws, agentPane: nil) == .workspace(ref))
        let project = SidebarRow(id: "p", kind: .project, title: "p")
        #expect(HomeActions.menu(for: row("p", .group), sidebar: project, agentPane: nil) == .newWorkspace(machineId: nil))
        let machine = SidebarRow(id: "p/m1", kind: .machine, title: "machine-a", machineId: "m1")
        #expect(HomeActions.menu(for: row("p/m1", .group), sidebar: machine, agentPane: nil) == .newWorkspace(machineId: "m1"))
        #expect(HomeActions.menu(for: row("gone", .group), sidebar: nil, agentPane: nil) == .empty)
    }

    @Test func aNeedsYouRowHasItsAgentsPane() {
        let needs = row("needs/agent-1", .workspace(ref))
        #expect(HomeActions.sidebarRowId(needs) == "agent-1")
        #expect(HomeActions.menu(for: needs, sidebar: nil, agentPane: "p1") == .agent(rowId: "agent-1", machineId: "m1", paneId: "p1"))
        // Its pane gone: nothing to act on.
        #expect(HomeActions.menu(for: needs, sidebar: nil, agentPane: nil) == .empty)
    }

    /// More lists what runs now, in the menu's order; a hidden or disabled command is left out.
    @Test func moreListsTheCommandsThatRunNow() {
        let more = HomeActions.more { c in
            switch c {
            case .removeWorktree: .hidden
            case .moveWorkspaceUp: .disabled("Already first")
            default: .enabled
            }
        }
        #expect(more == [.newTab, .newWorkspace, .renameWorkspace, .moveWorkspaceDown, .newWorktree, .openWorktree, .copyPath])
        #expect(!HomeActions.moreCommands.contains(.closeWorkspace))
    }

    @Test func onlyWorkspaceRowsSwipe() {
        let ws = HomeRowMenu.workspace(ref)
        #expect(HomeActions.swipes(ws, close: .enabled) == [.close, .more])
        // The source cannot close it now (or at all): no Close button; the menu says why.
        #expect(HomeActions.swipes(ws, close: .disabled("Busy")) == [.more])
        #expect(HomeActions.swipes(ws, close: .hidden) == [.more])
        #expect(HomeActions.swipes(.newWorkspace(machineId: "m1"), close: .enabled) == [])
        #expect(HomeActions.swipes(.agent(rowId: "a", machineId: "m1", paneId: "p"), close: .enabled) == [])
        #expect(HomeActions.swipes(.empty, close: .enabled) == [])
    }
}
