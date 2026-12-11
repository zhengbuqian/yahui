import CoreGraphics
import Foundation

// The rules the touch dialogs (iPhone, iPad, the Duo laid flat) follow: what a swipe down on a
// sheet does, where a confirmation points, and what Remove… on an Open Worktree row removes (the
// Mac's row menu asks the same).

/// What a swipe down on a sheet does.
public enum SheetSwipe: Equatable, Sendable {
    /// Nothing typed would be lost: the sheet goes (its Cancel).
    case closes
    /// Typed input would be lost: the sheet stays and asks whether to discard it.
    case asks
    /// A submit is under way: the sheet stays.
    case holds

    public static func rule(submitting: Bool, edited: Bool) -> SheetSwipe {
        if submitting { return .holds }
        return edited ? .asks : .closes
    }
}

/// The point a confirmation dialog comes from: where the finger last touched the window (the menu
/// item, the swipe action or the control that asked), when that touch is recent and inside the
/// view; else none (a shortcut asked), and the dialog stands in the middle.
public enum DialogAnchor {
    /// A touch older than this did not ask (seconds): an answer to a tap comes within a menu's or a
    /// swipe's closing animation.
    public static let maxAge: TimeInterval = 2

    /// `touchedAt` and `askedAt` are on the same clock (the system's uptime).
    public static func point(touch: CGPoint?, touchedAt: TimeInterval?, askedAt: TimeInterval, in size: CGSize) -> CGPoint? {
        guard let p = touch, let t = touchedAt, size.width > 0, size.height > 0 else { return nil }
        let age = askedAt - t
        guard age >= 0, age <= maxAge else { return nil }
        guard p.x >= 0, p.y >= 0, p.x <= size.width, p.y <= size.height else { return nil }
        return p
    }
}

extension NewWorkspaceForm {
    /// The user gave something a swipe down would lose: a folder, a name or a branch.
    public var edited: Bool {
        folderTouched || !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (newWorktree && branchTouched)
    }
}

extension NewWorktreeForm {
    /// The user typed a branch, a base, a folder or a name.
    public var edited: Bool {
        [branch, base, folder, name].contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

/// What Remove… on an Open Worktree row removes.
public enum WorktreeRemoval: Equatable, Sendable {
    /// A linked worktree open as a workspace: Remove Worktree… on that workspace.
    case workspace(WorkspaceRef)
    /// A checkout no workspace shows: `worktree.remove {path}`.
    case path(String)
}

extension AppModel {
    /// Remove… on a row of the Open Worktree list, with its availability; nil when the row offers
    /// none (the main checkout, or a checkout open as a workspace that is not a linked worktree).
    public func worktreeRemoval(_ entry: WorktreeEntry, in list: OpenWorktreeList) -> (WorktreeRemoval, Availability)? {
        if let id = entry.workspaceId, let w = catalog.catalog(list.machineId)?.workspace(id) {
            guard w.isLinkedWorktree else { return nil }
            let ref = WorkspaceRef(machineId: list.machineId, workspaceId: w.id)
            return (.workspace(ref), canRemoveWorktree(ref))
        }
        guard entry.isMain != true else { return nil }
        return (.path(entry.path), availability("worktree.remove:path", machineId: list.machineId, runtimeId: list.runtimeId))
    }

    /// Asks to remove the row's checkout (the removal confirmation).
    public func removeWorktree(_ entry: WorktreeEntry, in list: OpenWorktreeList) {
        guard let r = worktreeRemoval(entry, in: list), r.1.isEnabled else { return }
        switch r.0 {
        case .workspace(let ref): openRemoveWorktree(ref)
        case .path: openRemoveWorktree(path: entry.path, branch: entry.branch, dirty: entry.dirty, changes: entry.changes)
        }
    }
}
