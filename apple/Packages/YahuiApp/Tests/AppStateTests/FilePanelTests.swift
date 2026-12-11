import Foundation
import Testing
@testable import AppState

/// The file panel's rows of tabs and widths: per Herdr
/// tab by default, per workspace by the setting, kept across launches.
@MainActor @Suite struct FilePanelTests {
    func page(_ ids: [String], active: String? = nil) -> String {
        let tabs = ids.map { ["tabId": $0, "path": $0 + ".txt", "preview": false] as [String: Any] }
        var o: [String: Any] = ["tabs": tabs]
        if let active { o["active"] = active }
        return String(decoding: try! JSONSerialization.data(withJSONObject: o), as: UTF8.self)
    }

    func open(_ p: FilePanelStore, _ path: String) -> String {
        p.open(FileRef(machineId: "m", scope: .workspace("w"), path: path), preview: false)
        return p.pendingOpen!.tabId
    }

    @Test func eachHerdrTabHasItsOwnRowAndWidthState() {
        let storage = MemoryStorage()
        let p = FilePanelStore(storage: storage)
        #expect(p.ownership == .tab)
        p.show(key: p.ownerKey(machineId: "m", workspaceId: "w", tabId: "t1"), fallback: .narrow)
        let a = open(p, "a")
        p.pageTabsChanged(page([a]))
        #expect(p.mode == .expanded)
        // Another tab: no files, the panel no wider than narrow.
        #expect(p.show(key: p.ownerKey(machineId: "m", workspaceId: "w", tabId: "t2"), fallback: .expanded) == .narrow)
        #expect(p.current.isEmpty)
        // Back: the first row and its width state.
        #expect(p.show(key: p.ownerKey(machineId: "m", workspaceId: "w", tabId: "t1"), fallback: .narrow) == .expanded)
        #expect(p.file(a)?.path == "a")
        // Kept across a relaunch.
        let again = FilePanelStore(storage: storage)
        again.show(key: again.ownerKey(machineId: "m", workspaceId: "w", tabId: "t1"), fallback: .narrow)
        #expect(again.file(a)?.path == "a")
        #expect(again.mode == .expanded)
    }

    @Test func toWorkspaceMergesTheTabsRowsAndBackLeavesTheRowWithTheShownTab() {
        let p = FilePanelStore(storage: MemoryStorage())
        p.show(key: p.ownerKey(machineId: "m", workspaceId: "w", tabId: "t2"), fallback: .narrow)
        let b = open(p, "b")
        p.pageTabsChanged(page([b]))
        p.show(key: p.ownerKey(machineId: "m", workspaceId: "w", tabId: "t1"), fallback: .narrow)
        let a = open(p, "a")
        p.pageTabsChanged(page([a]))
        p.setOwnership(.workspace, machineId: "m", workspaceId: "w", tabId: "t1", tabsOfWorkspace: ["t1", "t2"])
        #expect(Set(p.current.files.values.map(\.path)) == ["a", "b"])
        #expect(p.current.pageTabs().tabs.count == 2)
        p.setOwnership(.tab, machineId: "m", workspaceId: "w", tabId: "t1", tabsOfWorkspace: ["t1", "t2"])
        #expect(Set(p.current.files.values.map(\.path)) == ["a", "b"])
        #expect(p.show(key: p.ownerKey(machineId: "m", workspaceId: "w", tabId: "t2"), fallback: .narrow) == .narrow)
        #expect(p.current.isEmpty)
    }

    @Test func aFileJustOpenedSurvivesAnOlderSnapshotAndMaximiseRestores() {
        let p = FilePanelStore(storage: MemoryStorage())
        p.show(key: "k", fallback: .narrow)
        let a = open(p, "a")
        p.pageTabsChanged(page([]))   // sent before the page saw the open
        #expect(p.file(a) != nil)
        p.pageTabsChanged(page([a]))
        p.pageTabsChanged(page([]))   // closed in the page
        #expect(p.file(a) == nil)
        #expect(p.mode == .narrow)    // the last tab closed: the viewer closes
        let c = open(p, "c")
        p.pageTabsChanged(page([c]))
        p.toggleMaximize()
        #expect(p.mode == .maximized)
        p.escape()
        #expect(p.mode == .expanded)
        p.closeViewer()
        #expect(p.mode == .narrow)
    }

    /// Closing the last file tab once left an empty viewer with no way to close it.
    @Test func noFileOpenMeansNoViewer() {
        let p = FilePanelStore(storage: MemoryStorage())
        p.show(key: "k", fallback: .narrow)
        let a = open(p, "a")
        p.pageTabsChanged(page([a]))
        p.toggleMaximize()
        #expect(p.mode == .maximized)
        p.pageTabsChanged(page([]))   // the last tab closed while maximised
        #expect(p.mode == .narrow)
        // An empty viewer however it came about: maximise does nothing, Esc closes it.
        p.setMode(.expanded)
        p.toggleMaximize()
        #expect(p.mode == .expanded)
        p.escape()
        #expect(p.mode == .narrow)
        // A Herdr tab whose row is empty shows no viewer.
        p.setMode(.expanded)
        p.show(key: "other", fallback: .narrow)
        #expect(p.show(key: "k", fallback: .narrow) == .narrow)
    }

    /// Without room beside the panes (the window at its minimum): an expanded viewer goes over them
    /// and shows Restore; its button does not toggle (the caller toasts); widening puts it back beside
    /// the panes by itself.
    @Test func withoutRoomTheExpandedViewerGoesOverAndMaximiseIsRefused() {
        let p = FilePanelStore(storage: MemoryStorage())
        p.show(key: "k", fallback: .narrow)
        _ = open(p, "a")   // a file open: with none there is nothing to maximise
        p.setMode(.expanded)
        #expect(FilePanelStore.isCramped(width: 660))
        #expect(!FilePanelStore.isCramped(width: 668))
        // Each side-by-side column keeps 340 pt beside the viewer.
        #expect(FilePanelStore.isCramped(width: 1000, columns: 2))
        #expect(!FilePanelStore.isCramped(width: 1008, columns: 2))
        #expect(FilePanelStore.minPanesWidth(columns: 3) == 1020)
        let two = LayoutTree.split(.horizontal, ratio: 0.5, first: .pane("a"),
                                   second: .split(.vertical, ratio: 0.5, first: .pane("b"), second: .pane("c")))
        #expect(two.columns == 2)
        #expect(LayoutTree.split(.horizontal, ratio: 0.5, first: two, second: .pane("d")).columns == 3)
        p.cramped = true
        #expect(p.showsOver)
        #expect(p.toggleMaximize() == false)
        #expect(p.mode == .expanded)
        p.cramped = false
        #expect(!p.showsOver)
        // Maximised while wide, then narrowed: Restore is refused, but it becomes expanded so that
        // widening puts it beside the panes.
        #expect(p.toggleMaximize())
        #expect(p.mode == .maximized)
        p.cramped = true
        #expect(p.toggleMaximize() == false)
        #expect(p.mode == .expanded && p.showsOver)
        p.cramped = false
        #expect(!p.showsOver)
        // Narrow (no viewer): Maximize still works when cramped.
        p.setMode(.narrow)
        p.cramped = true
        #expect(p.toggleMaximize())
        #expect(p.mode == .maximized)
    }

    /// On touch the grid stacks the panes of a left/right split beside the viewer, so they need one column
    /// there: an 871 pt pane area (an 11-inch iPad in landscape with the sidebar shown) keeps the expanded
    /// viewer beside a tab of two columns. On the Mac the two columns keep 340 pt each and the viewer goes
    /// over them. (Before: on the iPad too, the viewer covered every plate as soon as the sidebar showed.)
    @Test func onTouchTheViewerStaysBesideStackedPanes() {
        #expect(FilePanelStore.columnsBeside(2, stacks: true) == 1)
        #expect(FilePanelStore.columnsBeside(2, stacks: false) == 2)
        #expect(!FilePanelStore.isCramped(width: 871, columns: FilePanelStore.columnsBeside(2, stacks: true)))
        #expect(FilePanelStore.isCramped(width: 871, columns: FilePanelStore.columnsBeside(2, stacks: false)))
        #expect(FilePanelStore.isCramped(width: 660, columns: FilePanelStore.columnsBeside(2, stacks: true)),
                "below one column beside the viewer it still goes over them")
    }

    /// The right sidebar's tab group: Info, Files, Changes in that order; Changes carries the
    /// uncommitted count, none at 0.
    @Test func sidebarTabGroupLabels() {
        #expect(SidebarTab.allCases == [.info, .files, .changes])
        #expect(SidebarTab.allCases.map { $0.title(changes: 0) } == ["Info", "Files", "Changes"])
        #expect(SidebarTab.changes.title(changes: 3) == "Changes 3")
        #expect(SidebarTab.info.title(changes: 3) == "Info")
        #expect(SidebarTab.files.title(changes: 3) == "Files")
    }

    /// A file opened counts (`opened`: what lies over the viewer closes on it); Keep Open on its row keeps
    /// the same tab and does not count, so a slide-over inspector stays.
    @Test func keepOpenIsNotAFileOpened() {
        let p = FilePanelStore(storage: MemoryStorage())
        p.show(key: "k", fallback: .narrow)
        let ref = FileRef(machineId: "m", scope: .workspace("w"), path: "a")
        p.open(ref, preview: true)
        #expect(p.opened == 1)
        let tab = p.pendingOpen?.tabId
        #expect(p.pendingOpen?.preview == true)
        p.pendingOpen = nil
        p.keepOpen(ref)
        #expect(p.opened == 1, "Keep Open is a row action")
        #expect(p.pendingOpen?.tabId == tab, "the same tab")
        #expect(p.pendingOpen?.preview == false, "kept")
        p.keepOpen(FileRef(machineId: "m", scope: .workspace("w"), path: "b"))
        #expect(p.opened == 1, "not even for a file that was not open")
        #expect(p.mode == .expanded)
    }

    /// "Show right sidebar on launch" decides the right sidebar at launch for every owner, whatever each
    /// one remembers from before; an open viewer comes back. The first owner shown at launch is often
    /// `m/t/-` (the workspace's tabs not known yet), which remembered hidden from a launch with the
    /// setting off and hid the sidebar at every launch after.
    @Test func theLaunchSettingDecidesTheRightSidebarWhateverAnOwnerRemembers() {
        let storage = MemoryStorage()
        let m = AppModel(storage: storage)
        let early = m.filePanel.ownerKey(machineId: "m", workspaceId: "w", tabId: nil)
        let t1 = m.filePanel.ownerKey(machineId: "m", workspaceId: "w", tabId: "t1")
        let t2 = m.filePanel.ownerKey(machineId: "m", workspaceId: "w", tabId: "t2")
        // A launch with the setting off: every owner shown remembers hidden.
        m.filePanel.show(key: early, fallback: .collapsed)
        m.filePanel.show(key: t1, fallback: .collapsed)
        m.preferences.showInspectorOnLaunch = true

        let on = AppModel(storage: storage)
        #expect(on.window.inspectorVisible)
        #expect(on.filePanel.show(key: early, fallback: .narrow) == .narrow, "not hidden by what it remembered")
        #expect(on.filePanel.show(key: t1, fallback: .narrow) == .narrow)
        // Hidden on t1 before quitting: the setting still shows it at the next launch.
        on.window.inspectorVisible = false
        on.filePanel.setMode(.collapsed)
        // t2 with a file open in the viewer.
        on.filePanel.show(key: t2, fallback: .narrow)
        let tab = open(on.filePanel, "a")
        on.filePanel.pageTabsChanged(page([tab]))
        #expect(on.filePanel.mode == .expanded)

        let again = AppModel(storage: storage)
        #expect(again.filePanel.show(key: t1, fallback: .narrow) == .narrow)
        #expect(again.filePanel.show(key: t2, fallback: .narrow) == .expanded, "the viewer comes back")
        #expect(again.filePanel.file(tab)?.path == "a")
        again.preferences.showInspectorOnLaunch = false

        let off = AppModel(storage: storage)
        #expect(!off.window.inspectorVisible)
        #expect(off.filePanel.show(key: t1, fallback: .collapsed) == .collapsed, "remembered shown, hidden at launch")
        #expect(off.filePanel.show(key: t2, fallback: .collapsed) == .expanded)
        off.filePanel.closeViewer()
        #expect(off.filePanel.mode == .collapsed, "closing the viewer keeps the sidebar hidden")
    }
}
