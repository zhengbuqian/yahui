import Foundation

/// A pane moved to a new tab or a new workspace. `pane.move` answers with the pane's id only (no tab, no
/// workspace), so the window follows the pane through the catalog: once the catalog lists it outside the
/// tab it left, that tab is shown and the pane focused. Once, and not when the user selected another
/// workspace or tab in the meantime. Changes the model makes while it applies a catalog (a closed tab's
/// neighbour) are not the user's: the selection as it stands after each catalog is the one compared.
struct PaneMoveFollow {
    let id: UUID
    let machineId: String
    /// The moved pane (the id the answer names, once it answered).
    var paneId: String
    let fromTab: String
    var workspace: WorkspaceRef?
    var tabs: [String: String]
}

extension AppModel {
    /// A move to a new tab or workspace is about to be sent: the window follows the pane once the catalog shows it moved.
    func startMoveFollow(_ machineId: String, _ paneId: String, from tabId: String) -> UUID {
        let id = UUID()
        moveFollow = PaneMoveFollow(id: id, machineId: machineId, paneId: paneId, fromTab: tabId,
                                    workspace: window.selectedWorkspace, tabs: window.selectedTabs)
        return id
    }

    /// The move answered. Failed: nothing to follow. An answer naming the tab is followed by the caller.
    /// Otherwise the follow takes the pane's id from the answer and follows now if the catalog already shows it.
    func moveAnswered(_ id: UUID, _ r: CommandResolution) {
        guard moveFollow?.id == id else { return }
        if case .failed = r { moveFollow = nil; return }
        guard r.resultField("tab_id") == nil else { moveFollow = nil; return }
        if let pane = r.resultField("pane_id") { moveFollow?.paneId = pane }
        endMoveFollowIfSelectionChanged()
        applyMoveFollow()
    }

    /// The user selected another workspace or tab since the follow began or the last catalog: the follow ends.
    func endMoveFollowIfSelectionChanged() {
        guard let f = moveFollow, f.workspace != window.selectedWorkspace || f.tabs != window.selectedTabs else { return }
        moveFollow = nil
    }

    /// The catalog lists the pane outside the tab it left: the window shows it there and the follow ends.
    /// Else the follow waits, from the selection as it stands now.
    func applyMoveFollow() {
        guard let f = moveFollow else { return }
        guard let p = catalog.catalog(f.machineId)?.pane(f.paneId), p.tabId != f.fromTab else {
            moveFollow?.workspace = window.selectedWorkspace
            moveFollow?.tabs = window.selectedTabs
            return
        }
        moveFollow = nil
        let ref = WorkspaceRef(machineId: f.machineId, workspaceId: p.workspaceId)
        if window.selectedWorkspace != ref { select(workspace: ref) }
        window.selectTab(p.tabId, in: p.workspaceId)
        window.focusPane(p.id, in: p.tabId)
    }
}
