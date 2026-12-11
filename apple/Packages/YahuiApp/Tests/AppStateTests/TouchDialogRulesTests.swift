import CoreGraphics
import Foundation
import Testing
@testable import AppState

// The touch dialogs' rules: the swipe down on a sheet, the confirmation's anchor, and Remove… on
// an Open Worktree row.

@Suite("Touch dialog rules")
struct TouchDialogRulesTests {
    @Test func swipeDownClosesAsksOrHolds() {
        #expect(SheetSwipe.rule(submitting: false, edited: false) == .closes)
        #expect(SheetSwipe.rule(submitting: false, edited: true) == .asks, "typed input is not lost silently")
        #expect(SheetSwipe.rule(submitting: true, edited: true) == .holds)
        #expect(SheetSwipe.rule(submitting: true, edited: false) == .holds)
    }

    @Test func newWorkspaceIsEditedOnceTheUserGaveSomething() {
        var f = NewWorkspaceForm(machineId: "m1", runtimeId: "r1", folder: "~/")
        #expect(!f.edited, "the prefill alone")
        f.editName("  ")
        #expect(!f.edited, "blank name")
        f.editName("notes")
        #expect(f.edited)
        var g = NewWorkspaceForm(machineId: "m1", runtimeId: "r1", folder: "~/")
        g.chooseFolder("/Users/example/src/repo")
        #expect(g.edited, "a chosen folder")
        var h = NewWorkspaceForm(machineId: "m1", runtimeId: "r1", folder: "~/")
        h.editBranch("feat")
        #expect(!h.edited, "a branch without the worktree switch on is not sent")
        h.setNewWorktree(true)
        #expect(h.edited)
        var k = NewWorkspaceForm(machineId: "m1", runtimeId: "r1", folder: "~/")
        k.switchMachine("m2", runtimeId: "r2")
        #expect(!k.edited, "another machine is a choice, not typed input")
    }

    @Test func newWorktreeIsEditedByAnyField() {
        var f = NewWorktreeForm(machineId: "m1", runtimeId: "r1", sourceWorkspaceId: "w1")
        #expect(!f.edited)
        f.optionsExpanded = true
        #expect(!f.edited)
        f.editBranch("feat-b")
        #expect(f.edited)
        var g = NewWorktreeForm(machineId: "m1", runtimeId: "r1", sourceWorkspaceId: "w1")
        g.folder = "/Users/example/wt"
        #expect(g.edited)
        var h = NewWorktreeForm(machineId: "m1", runtimeId: "r1", sourceWorkspaceId: "w1")
        h.name = "review"
        #expect(h.edited, "a name")
    }

    /// The optional name is the new workspace's label; blank: none sent (the backend names it).
    @Test func newWorktreeSendsItsNameAsTheLabel() {
        var f = NewWorktreeForm(machineId: "m1", runtimeId: "r1", sourceWorkspaceId: "w1")
        f.editBranch("feat-b")
        f.name = "  "
        #expect(f.input == .object(["workspace_id": .string("w1"), "branch": .string("feat-b")]))
        f.name = " review "
        #expect(f.input == .object(["workspace_id": .string("w1"), "branch": .string("feat-b"), "label": .string("review")]))
    }

    @Test func anchorIsARecentTouchInsideTheView() {
        let size = CGSize(width: 1000, height: 800)
        let p = CGPoint(x: 120, y: 340)
        #expect(DialogAnchor.point(touch: p, touchedAt: 10, askedAt: 10.2, in: size) == p)
        #expect(DialogAnchor.point(touch: p, touchedAt: 10, askedAt: 10 + DialogAnchor.maxAge, in: size) == p)
        #expect(DialogAnchor.point(touch: p, touchedAt: 10, askedAt: 10 + DialogAnchor.maxAge + 0.1, in: size) == nil, "a shortcut asked")
        #expect(DialogAnchor.point(touch: p, touchedAt: 10, askedAt: 14, in: size) == nil, "a tap seconds before, then a shortcut")
        #expect(DialogAnchor.point(touch: nil, touchedAt: nil, askedAt: 10, in: size) == nil, "never touched")
        #expect(DialogAnchor.point(touch: p, touchedAt: 11, askedAt: 10, in: size) == nil, "a touch after the question")
        #expect(DialogAnchor.point(touch: CGPoint(x: 1200, y: 20), touchedAt: 10, askedAt: 10, in: size) == nil, "outside the view")
        #expect(DialogAnchor.point(touch: CGPoint(x: -1, y: 20), touchedAt: 10, askedAt: 10, in: size) == nil)
        #expect(DialogAnchor.point(touch: p, touchedAt: 10, askedAt: 10, in: .zero) == nil, "not laid out")
    }
}

@Suite("Open Worktree row removal") @MainActor
struct WorktreeRemovalTests {
    func list(_ m: AppModel) async -> OpenWorktreeList {
        m.openOpenWorktree(w1)
        await settle { m.dialogs.openWorktree?.loading == false }
        return m.dialogs.openWorktree!
    }

    func fixture(_ extra: [String] = []) -> FakeClient {
        let c = managedClient(extra: extra)
        c.worktreeList = [WorktreeEntry(path: "/Users/example/src/repo", branch: "main", workspaceId: "w1"),
                          WorktreeEntry(path: "/home/u/src/repo-feat-a", branch: "feat-a", workspaceId: "w5"),
                          WorktreeEntry(path: "/home/u/src/repo-old", branch: "old", dirty: true, changes: 2),
                          WorktreeEntry(path: "/home/u/src/repo-main", branch: "main", isMain: true)]
        return c
    }

    @Test func eachRowOffersWhatItCanRemove() async {
        let m = await startedModel(fixture(["worktree.remove:path"]))
        let l = await list(m)
        let rows = Dictionary(uniqueKeysWithValues: l.entries.map { ($0.path, $0) })
        #expect(m.worktreeRemoval(rows["/Users/example/src/repo"]!, in: l) == nil, "the main checkout's workspace is no linked worktree")
        #expect(m.worktreeRemoval(rows["/home/u/src/repo-main"]!, in: l) == nil, "the main checkout")
        let linked = m.worktreeRemoval(rows["/home/u/src/repo-feat-a"]!, in: l)
        #expect(linked?.0 == .workspace(w5) && linked?.1 == .enabled)
        let unopened = m.worktreeRemoval(rows["/home/u/src/repo-old"]!, in: l)
        #expect(unopened?.0 == .path("/home/u/src/repo-old") && unopened?.1 == .enabled)
    }

    @Test func aPathRemovalNeedsItsCapability() async {
        let m = await startedModel(fixture())
        let l = await list(m)
        let old = l.entries.first { $0.path == "/home/u/src/repo-old" }!
        #expect(m.worktreeRemoval(old, in: l)?.1.isEnabled == false)
        m.removeWorktree(old, in: l)
        #expect(m.dialogs.removeWorktree == nil, "nothing asked")
    }

    @Test func removeAsksForTheRowsCheckout() async {
        let m = await startedModel(fixture(["worktree.remove:path"]))
        var l = await list(m)
        m.removeWorktree(l.entries.first { $0.path == "/home/u/src/repo-old" }!, in: l)
        let a = m.dialogs.removeWorktree
        #expect(a?.path == "/home/u/src/repo-old" && a?.branch == "old")
        #expect(a?.variant == .dirty(changes: 2), "the list's dirty state")
        #expect(m.dialogs.openWorktree == nil, "the list gives way to the question")
        m.cancelRemoveWorktree()
        l = await list(m)
        m.removeWorktree(l.entries.first { $0.path == "/home/u/src/repo-feat-a" }!, in: l)
        #expect(m.dialogs.removeWorktree?.workspaceId == "w5" && m.dialogs.removeWorktree?.path == nil)
    }
}
