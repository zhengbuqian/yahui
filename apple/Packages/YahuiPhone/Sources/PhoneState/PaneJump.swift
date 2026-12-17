import AppState
import Foundation

/// The way back after a jump to a Herdr address in a chat message (`AppModel.openHerdrAddress`) on the iPhone's
/// screens: the pane the user was on when they clicked, and the workspace the jump went to. The Pane menu offers
/// "Back to Previous Pane" while the screens stay in that workspace (another tab or pane in it keeps it); leaving
/// it (Home, another workspace by any way: the recent workspaces under the tab list or the pane switcher
/// included) drops it for good, and coming back to that workspace later does not bring it back. One per
/// navigation (the scene), never kept across launches.
public struct JumpBack: Equatable, Sendable {
    /// Where the user was.
    public var from: PaneLocation
    /// The workspace jumped to.
    public var target: WorkspaceRef

    public init(from: PaneLocation, target: WorkspaceRef) {
        self.from = from; self.target = target
    }
}

extension PhoneNavigation {
    /// The pane screen shows `to`: its tab and pane in the window state, its workspace in place of the shown one
    /// (Back leads where it led before). `from` (the pane of the message) becomes the way back.
    public func jump(to: PaneLocation, from: PaneLocation?, model: AppModel) {
        let ref = WorkspaceRef(machineId: to.machineId, workspaceId: to.workspaceId)
        model.window.selectTab(to.tabId, in: to.workspaceId)
        model.window.focusPane(to.paneId, in: to.tabId)
        switchWorkspace(to: ref)
        jumpBack = from.map { JumpBack(from: $0, target: ref) }
    }

    /// The Pane menu offers the way back: there is one, and the pane it leads to is still in its workspace.
    public func offersJumpBack(model: AppModel) -> Bool {
        guard let j = jumpBack, workspace == j.target,
              let p = model.catalog.catalog(j.from.machineId)?.pane(j.from.paneId) else { return false }
        return p.workspaceId == j.from.workspaceId
    }

    /// Back to the pane before the jump (in the tab it is in now); the way back is used up.
    public func returnFromJump(model: AppModel) {
        guard let j = jumpBack else { return }
        jumpBack = nil
        let from = j.from
        let tab = model.catalog.catalog(from.machineId)?.pane(from.paneId)?.tabId ?? from.tabId
        model.window.selectTab(tab, in: from.workspaceId)
        model.window.focusPane(from.paneId, in: tab)
        switchWorkspace(to: WorkspaceRef(machineId: from.machineId, workspaceId: from.workspaceId))
    }

    /// The screens show another workspace than the one jumped to, or none: the way back goes.
    func followJumpBack() {
        if let j = jumpBack, workspace != j.target { jumpBack = nil }
    }
}
