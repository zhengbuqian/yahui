import AppState
import Foundation
import Testing
@testable import PhoneState

// The iPhone's way back after a jump to a Herdr address in a chat message: the Pane menu offers it while the screens
// stay in the workspace jumped to (another tab or pane in it keeps it); Home, another workspace (directly, or from
// the recent workspaces under the tab list or the pane switcher) drop it, and coming back does not bring it back.
// Never kept across launches.

@MainActor @Suite struct PaneJumpTests {
    /// machine-a (m1): alpha (w1: tab t1 with p1 and p2, tab t2 with p3), beta (w2: tab t3 with p4), gamma (w3: tab
    /// t4 with p5).
    func model() -> AppModel {
        let client = MuteClient()
        let pane = { (id: String, w: String, t: String) in PaneInfo(id: id, runtimeId: "r1", workspaceId: w, tabId: t, content: .terminal("x" + id)) }
        client.catalog = CatalogSnapshot(
            machineId: "m1", runtimes: [RuntimeInfo(id: "r1", backend: "herdr", capabilities: [])],
            workspaces: [WorkspaceInfo(id: "w1", runtimeId: "r1", label: "alpha", tabIds: ["t1", "t2"]),
                         WorkspaceInfo(id: "w2", runtimeId: "r1", label: "beta", tabIds: ["t3"]),
                         WorkspaceInfo(id: "w3", runtimeId: "r1", label: "gamma", tabIds: ["t4"])],
            tabs: [TabInfo(id: "t1", workspaceId: "w1", runtimeId: "r1", label: "one", paneIds: ["p1", "p2"]),
                   TabInfo(id: "t2", workspaceId: "w1", runtimeId: "r1", label: "two", paneIds: ["p3"]),
                   TabInfo(id: "t3", workspaceId: "w2", runtimeId: "r1", label: "three", paneIds: ["p4"]),
                   TabInfo(id: "t4", workspaceId: "w3", runtimeId: "r1", label: "four", paneIds: ["p5"])],
            panes: [pane("p1", "w1", "t1"), pane("p2", "w1", "t1"), pane("p3", "w1", "t2"), pane("p4", "w2", "t3"), pane("p5", "w3", "t4")],
            terminals: [])
        let m = AppModel(storage: MemoryStorage())
        m.attach(client)
        m.flushNow()
        return m
    }

    static let alpha = WorkspaceRef(machineId: "m1", workspaceId: "w1")
    static let beta = WorkspaceRef(machineId: "m1", workspaceId: "w2")
    static let gamma = WorkspaceRef(machineId: "m1", workspaceId: "w3")
    static let fromP2 = PaneLocation(machineId: "m1", workspaceId: "w1", tabId: "t1", paneId: "p2")
    static let toP4 = PaneLocation(machineId: "m1", workspaceId: "w2", tabId: "t3", paneId: "p4")

    /// On alpha's p2, jumped to beta's p4.
    func jumped(_ storage: MemoryStorage = MemoryStorage()) -> (AppModel, PhoneNavigation) {
        let m = model()
        let nav = PhoneNavigation(storage: storage)
        nav.openWorkspace(Self.alpha)
        m.window.selectTab("t1", in: "w1")
        m.window.focusPane("p2", in: "t1")
        nav.jump(to: Self.toP4, from: Self.fromP2, model: m)
        return (m, nav)
    }

    @Test func theJumpShowsThePaneAndOffersTheWayBack() {
        let (m, nav) = jumped()
        #expect(nav.path == [.workspace(Self.beta)], "in place of the shown workspace")
        #expect(m.window.focusedPanes["t3"] == "p4")
        #expect(nav.jumpBack == JumpBack(from: Self.fromP2, target: Self.beta))
        #expect(nav.offersJumpBack(model: m))
    }

    @Test func anotherTabOrPaneInTheWorkspaceKeepsIt() {
        let (m, nav) = jumped()
        m.window.selectTab("t3", in: "w2")
        m.window.focusPane("p4", in: "t3")
        nav.closePopups()
        #expect(nav.offersJumpBack(model: m))
    }

    @Test func theWayBackLeadsToThePaneBeforeTheJumpOnce() {
        let (m, nav) = jumped()
        m.window.selectTab("t2", in: "w1")
        nav.returnFromJump(model: m)
        #expect(nav.path == [.workspace(Self.alpha)])
        #expect(m.window.focusedPanes["t1"] == "p2")
        #expect(m.window.displayedTab(in: m.shownTabs(Self.alpha), workspace: m.catalog.workspace(Self.alpha))?.id == "t1")
        #expect(nav.jumpBack == nil && !nav.offersJumpBack(model: m), "used up")
    }

    @Test func homeDropsIt() {
        let (m, nav) = jumped()
        nav.path = []
        #expect(nav.jumpBack == nil && !nav.offersJumpBack(model: m), "Back to the list")
        let (m2, nav2) = jumped()
        nav2.popToHome()
        #expect(nav2.jumpBack == nil && !nav2.offersJumpBack(model: m2), "every tab back to its list")
    }

    @Test func anotherWorkspaceDropsItAndComingBackDoesNotRestoreIt() {
        let (m, nav) = jumped()
        nav.switchWorkspace(to: Self.gamma)
        #expect(nav.jumpBack == nil)
        nav.switchWorkspace(to: Self.beta)
        #expect(nav.jumpBack == nil && !nav.offersJumpBack(model: m), "not back on re-entry")
        let (m2, nav2) = jumped()
        nav2.open(.workspace(Self.gamma))
        #expect(nav2.jumpBack == nil && !nav2.offersJumpBack(model: m2), "a workspace pushed over it")
    }

    @Test func aRecentWorkspaceDropsIt() {
        let (m, nav) = jumped()
        let recents = RecentWorkspaces(storage: MemoryStorage())
        recents.visit(Self.gamma, paneId: "p5")
        recents.open(Self.gamma, model: m, nav: nav)
        #expect(nav.workspace == Self.gamma)
        #expect(nav.jumpBack == nil && !nav.offersJumpBack(model: m))
    }

    @Test func aJumpInsideTheWorkspaceKeepsItThere() {
        let m = model()
        let nav = PhoneNavigation(storage: MemoryStorage())
        nav.openWorkspace(Self.alpha)
        nav.jump(to: PaneLocation(machineId: "m1", workspaceId: "w1", tabId: "t2", paneId: "p3"), from: Self.fromP2, model: m)
        #expect(nav.path == [.workspace(Self.alpha)] && m.window.focusedPanes["t2"] == "p3")
        #expect(nav.offersJumpBack(model: m))
    }

    @Test func notKeptAcrossLaunches() {
        let storage = MemoryStorage()
        let (m, _) = jumped(storage)
        let again = PhoneNavigation(storage: storage)
        #expect(again.workspace == Self.beta && again.jumpBack == nil && !again.offersJumpBack(model: m))
    }

    @Test func aGonePaneOffersNoWayBack() {
        let (m, nav) = jumped()
        nav.jumpBack = JumpBack(from: PaneLocation(machineId: "m1", workspaceId: "w1", tabId: "t1", paneId: "p9"), target: Self.beta)
        #expect(!nav.offersJumpBack(model: m))
    }
}
