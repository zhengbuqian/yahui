import Foundation
import Testing
@testable import AppState

/// A workspace tree that is all known at once and never changes.
final class FakeTree: FileTreeHandle, @unchecked Sendable {
    let dirs: [String: FileDir]
    init(_ dirs: [String: FileDir]) { self.dirs = dirs }
    func root() -> FileRoot? { FileRoot(scope: .workspace("w"), dir: "/Users/example/proj") }
    func dir(_ path: String) -> FileDir? { dirs[path] }
    func loading(_ path: String) -> Bool { false }
    func expand(_ path: String) -> FileDir? { dirs[path] }
    func collapse(_ path: String) {}
    func refresh() {}
    func loadMore(_ path: String) async throws -> FileDir? { nil }
    func next() async -> FileTreeEvent? { nil }
    func close() {}
}

/// A tree that knows nothing until the test answers for the far side.
final class AnsweredTree: FileTreeHandle, @unchecked Sendable {
    var dirs: [String: FileDir] = [:]
    let cont: AsyncStream<FileTreeEvent>.Continuation
    private var it: AsyncStream<FileTreeEvent>.Iterator
    init() { let (s, c) = AsyncStream<FileTreeEvent>.makeStream(); it = s.makeAsyncIterator(); cont = c }
    func root() -> FileRoot? { FileRoot(scope: .workspace("w"), dir: "/Users/example/proj") }
    func dir(_ path: String) -> FileDir? { dirs[path] }
    func loading(_ path: String) -> Bool { false }
    func expand(_ path: String) -> FileDir? { dirs[path] }
    func collapse(_ path: String) {}
    func refresh() {}
    func loadMore(_ path: String) async throws -> FileDir? { nil }
    func next() async -> FileTreeEvent? { await it.next() }
    func close() { cont.finish() }
}

final class FakeTreeFiles: FilesAPI, @unchecked Sendable {
    let tree: (any FileTreeHandle)?
    init(_ tree: (any FileTreeHandle)?) { self.tree = tree }
    func fileTree(machineId: String, scope: FileScope) -> (any FileTreeHandle)? { tree }
    func filesResolve(machineId: String, link: String, workspaceId: String?, terminalId: String?,
                      conversationId: String?) async throws -> ResolvedFile { throw FilesError(code: "not_found") }
    func filesStat(machineId: String, scope: FileScope, path: String) async throws -> FileStat { throw FilesError(code: "not_found") }
    func filesRead(machineId: String, scope: FileScope, path: String, offset: UInt64, maxBytes: UInt64?,
                   revision: String?) async throws -> FileChunk { throw FilesError(code: "not_found") }
    func watchFile(machineId: String, scope: FileScope, path: String) -> (any FileWatchHandle)? { nil }
}

/// The Files panel's rows (`FileTreeModel`), as the source lists a checkout.
@MainActor @Suite struct FileTreeModelTests {
    /// A checkout: the source lists `.git` (a heavy directory, not descended) and other dot names.
    func model() -> FileTreeModel {
        let tree = FakeTree([
            "": FileDir(path: "", entries: [
                FileEntry(name: ".git", kind: "dir", hidden: true, children: "skipped"),
                FileEntry(name: "src", kind: "dir", children: "loaded"),
                FileEntry(name: ".env", kind: "file", size: 12, hidden: true),
                FileEntry(name: ".gitignore", kind: "file", size: 8, hidden: true),
                FileEntry(name: "README.md", kind: "file", size: 40),
            ]),
            // A submodule: its `.git` is a file.
            "src": FileDir(path: "src", entries: [
                FileEntry(name: ".git", kind: "file", size: 30, hidden: true),
                FileEntry(name: "main.rs", kind: "file", size: 90),
            ]),
        ])
        return FileTreeModel(api: FakeTreeFiles(tree), machineId: "m", scope: .workspace("w"))
    }

    /// `.git` was the first row (and the first one a tap opened); git's own folder is not listed at
    /// any depth, other hidden files stay (the view dims them).
    @Test func gitIsNotListedOtherDotFilesAre() {
        let m = model()
        #expect(m.rows.map(\.id) == ["src", ".env", ".gitignore", "README.md"])
        #expect(m.rows.first { $0.id == ".env" }?.entry.hidden == true)
        m.expand("src")
        #expect(m.rows.map(\.id) == ["src", "src/main.rs", ".env", ".gitignore", "README.md"])
    }

    /// Nothing below the root is open until the user opens it.
    @Test func noFolderStartsOpen() {
        let m = model()
        #expect(m.expanded == [""])
        #expect(m.rows.allSatisfy { !$0.expanded })
    }

    /// The picked row lives with the tree, as the Changes list's with its model: it is there while the
    /// tree is (the inspector closed and shown again, folders opened and closed), and a workspace switch,
    /// which makes a new tree, starts with none.
    @Test func thePickLivesWithTheTree() {
        let m = model()
        #expect(m.selection == nil)
        m.selection = "README.md"
        m.expand("src")
        m.toggle("src")
        #expect(m.selection == "README.md")
        #expect(model().selection == nil, "another workspace's tree")
    }

    func settle() async { for _ in 0..<20 { await Task.yield() } }

    /// A tree made before anything answered said the machine's Yahui was too old to show files, for
    /// good (the Mac restored the Files tab before its own hub was up). Nothing answered is a wait.
    @Test func nothingAnsweredIsAWaitNotAFailure() {
        let m = FileTreeModel(api: FakeTreeFiles(nil), machineId: "m", scope: .workspace("w"))
        #expect(m.rootLoading)
        #expect(m.rootFailure == nil)
    }

    /// The upgrade line is the far side's answer: a hub or source that negotiated no `files` version
    /// says `protocol_unavailable`.
    @Test func protocolUnavailableOnlyAsAnswered() async {
        let tree = AnsweredTree()
        let m = FileTreeModel(api: FakeTreeFiles(tree), machineId: "m", scope: .workspace("w"))
        #expect(m.rootLoading && m.rootFailure == nil, "waiting for the answer")
        tree.cont.yield(.failed(path: "", code: "protocol_unavailable", message: "the files protocol was not negotiated on this connection"))
        await settle()
        #expect(!m.rootLoading)
        #expect(m.rootFailure?.code == "protocol_unavailable")
        m.close()
    }

    /// A machine reached after the panel showed: its offline answer goes once its listing arrives
    /// (the client library loads a failed root again when the machine is back).
    @Test func aMachineReachedLaterListsItsRoot() async {
        let tree = AnsweredTree()
        let m = FileTreeModel(api: FakeTreeFiles(tree), machineId: "m", scope: .workspace("w"))
        tree.cont.yield(.failed(path: "", code: "no_route", message: "no hub reaches machine m"))
        await settle()
        #expect(m.rootFailure?.code == "no_route")
        tree.dirs[""] = FileDir(path: "", entries: [FileEntry(name: "src", kind: "dir"), FileEntry(name: "README.md", kind: "file", size: 40)])
        tree.cont.yield(.loaded([""]))
        await settle()
        #expect(m.rootFailure == nil)
        #expect(m.rows.map(\.id) == ["src", "README.md"])
        m.close()
    }
}
