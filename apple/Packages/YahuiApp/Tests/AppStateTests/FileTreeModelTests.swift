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

final class FakeTreeFiles: FilesAPI, @unchecked Sendable {
    let tree: FakeTree
    init(_ tree: FakeTree) { self.tree = tree }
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
}
