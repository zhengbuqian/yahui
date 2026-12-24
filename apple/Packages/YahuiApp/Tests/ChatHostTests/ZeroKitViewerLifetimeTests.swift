import AppState
import Foundation
import Testing
@testable import ChatHost
#if os(macOS)
import AppKit

/// Files and git reads that answer only when the test lets them.
private final class LateViewerReads: FilesAPI, GitAPI, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<Void, Never>] = []

    var pending: Int { lock.withLock { waiting.count } }

    func answerAll() {
        let ws = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer { waiting = [] }
            return waiting
        }
        for w in ws { w.resume() }
    }

    private func gate() async {
        await withCheckedContinuation { c in lock.withLock { waiting.append(c) } }
    }

    func fileTree(machineId: String, scope: FileScope) -> (any FileTreeHandle)? { nil }

    func filesResolve(machineId: String, link: String, workspaceId: String?, terminalId: String?, conversationId: String?) async throws -> ResolvedFile {
        throw FilesError(code: "not_found", message: link)
    }

    func filesStat(machineId: String, scope: FileScope, path: String) async throws -> FileStat {
        FileStat(kind: "text", size: 4, revision: "rev1")
    }

    func filesRead(machineId: String, scope: FileScope, path: String, offset: UInt64, maxBytes: UInt64?, revision: String?) async throws -> FileChunk {
        await gate()
        let text = "one\n"
        return FileChunk(root: FileRoot(scope: scope, dir: "/repo"), path: path, kind: "text",
                         size: UInt64(text.utf8.count), revision: "rev1",
                         offset: 0, nextOffset: UInt64(text.utf8.count), eof: true, text: text)
    }

    func watchFile(machineId: String, scope: FileScope, path: String) -> (any FileWatchHandle)? { nil }

    func changes(machineId: String, workspaceId: String) -> (any ChangesHandle)? { nil }

    func readSide(machineId: String, workspaceId: String, side: GitSide) async throws -> SideContent {
        await gate()
        let text = side.version == .head ? "let a = 1\n" : "let a = 2\n"
        return SideContent(image: false, text: text, size: UInt64(text.utf8.count), revision: side.version == .head ? "h" : "w")
    }

    func gitDiff(machineId: String, workspaceId: String, file: ChangedFile, mergeBase: String?) async throws -> GitPatch {
        GitPatch(patch: "")
    }
}

@Suite("ZeroKit viewer lifetime", .serialized)
struct ZeroKitViewerLifetimeTests {
    /// A file read and a diff read that answer after the window's model is released: the viewer finds the model gone
    /// and goes on without it.
    @MainActor
    @Test func viewerReadsAnsweredAfterTheModelIsGoneTouchNothing() async throws {
        let reads = LateViewerReads()
        var model: AppModel? = AppModel(storage: MemoryStorage())
        weak var released = model
        let viewer = ZeroKitViewerController(model: try #require(model))
        do {
            let m = try #require(model)
            m.filesOverride = reads
            m.gitOverride = reads
            m.filePanel.open(FileRef(machineId: "m1", scope: .workspace("ws1"), path: "Sources/One.swift"), preview: false)
            if let p = m.filePanel.pendingOpen { viewer.open(p) }
            let path = "Sources/Two.swift"
            let cf = ChangedFile(path: path, section: "unstaged", status: "modified",
                                 old: GitSide(version: .head, path: path), new: GitSide(version: .worktree, path: path))
            m.openChange(machineId: "m1", workspaceId: "ws1", file: cf, pinned: true)
            if let p = m.filePanel.pendingOpen { viewer.open(p) }
        }
        #expect(viewer.activeTab?.isDiff == true)

        // The file read and both sides of the diff are asked.
        for _ in 0..<100 where reads.pending < 3 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(reads.pending == 3)

        model = nil
        reads.answerAll()
        for _ in 0..<100 where released != nil { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(100))

        #expect(released == nil, "the model is released once its reads have answered")
        #expect(viewer.diffLayout == "unified")
    }
}
#endif
