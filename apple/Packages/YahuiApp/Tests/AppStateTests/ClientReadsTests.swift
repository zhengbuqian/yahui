import Foundation
import Testing
@testable import AppState

/// A files API whose every resolve and read waits for `release()` and then fails as one cut off by its
/// client's end does.
final class CutOffFiles: FilesAPI, @unchecked Sendable {
    private let lock = NSLock()
    private var held: [CheckedContinuation<Void, Never>] = []
    var heldCount: Int { lock.withLock { held.count } }

    func release() {
        let h = lock.withLock { let h = held; held = []; return h }
        for c in h { c.resume() }
    }

    private func cutOff() async throws -> Never {
        await withCheckedContinuation { c in lock.withLock { held.append(c) } }
        throw FilesError(code: "no_route")
    }

    func fileTree(machineId: String, scope: FileScope) -> (any FileTreeHandle)? { nil }
    func filesResolve(machineId: String, link: String, workspaceId: String?, terminalId: String?,
                      conversationId: String?) async throws -> ResolvedFile { try await cutOff() }
    func filesStat(machineId: String, scope: FileScope, path: String) async throws -> FileStat { try await cutOff() }
    func filesRead(machineId: String, scope: FileScope, path: String, offset: UInt64, maxBytes: UInt64?,
                   revision: String?) async throws -> FileChunk { try await cutOff() }
    func watchFile(machineId: String, scope: FileScope, path: String) -> (any FileWatchHandle)? { nil }
}

/// A read belongs to the client it was asked from: when the client is replaced, a read on its way is
/// asked again from the new client, and the old client's failure is not the answer.
@MainActor @Suite struct ClientReadsTests {
    func settle() async { for _ in 0..<20 { await Task.yield() } }

    static func until(_ done: () -> Bool) async {
        for _ in 0..<400 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// An image a message names, its resolve cut off by a reconnect (the client ended, a new one attached
    /// later): it said "unavailable"; it is read from the new client.
    @Test func aMessageImageCutOffByANewClientIsReadFromIt() async {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        let m = AppModel(storage: MemoryStorage())
        let old = CutOffFiles()
        m.filesOverride = old
        let read = Task {
            await m.readMessageImage(machineId: "m", path: "/Users/example/proj/shot.png", attachment: false, workspaceId: "w1",
                                     terminalId: "t1", conversationId: "c1", cap: nil)
        }
        await Self.until { old.heldCount == 1 }
        #expect(old.heldCount == 1, "the resolve on its way from the old client")

        // The client ends; its read fails as it goes; a new one comes.
        m.filesOverride = nil
        old.release()
        await settle()
        let new = FakeImageFiles()
        new.files["/Users/example/proj/shot.png"] = png
        m.filesOverride = new
        #expect(await read.value == .image(png, mime: "image/png"))
        #expect(new.resolves == ["/Users/example/proj/shot.png"])
    }

    /// Show Changes (Open in Diff) waiting for the workspace's Changes when the client is replaced: the old
    /// Changes' end woke it, and the file opened instead of its diff. The new client's Changes are asked.
    @Test func showChangesCutOffByANewClientOpensTheDiffFromIt() async {
        let files = FakeImageFiles()
        files.files = ["/Users/example/proj/a.rs": Data("x".utf8)]
        let old = ChangesTests.FakeGit()
        let m = AppModel(storage: MemoryStorage())
        m.gitOverride = old
        m.filesOverride = files
        let open = Task { await m.showChanges(machineId: "m", link: "/Users/example/proj/a.rs", workspaceId: "w1", terminalId: nil,
                                              conversationId: "c", line: nil) }
        await settle()
        #expect(m.filePanel.pendingOpen == nil, "waits for the list's first answer")

        let new = ChangesTests.FakeGit()
        new.handle.current = ChangesTests.status("uncommitted", [ChangedFile(path: "a.rs", section: "unstaged", status: "modified")])
        m.gitOverride = new
        old.handle.cont.yield(.failed(code: "no_route", message: ""))
        await open.value
        #expect(m.filePanel.pendingOpen?.file.path == "a.rs")
        #expect(m.filePanel.pendingOpen?.file.diff?.section == "unstaged", "the diff")
    }

    /// A Changes list on its way when the client is replaced: the model handed out next is the new client's,
    /// and the old client's late failure is not in it.
    @Test func aListOnItsWayIsAskedAgainFromTheNewClient() async {
        let m = AppModel(storage: MemoryStorage())
        let old = ChangesTests.FakeGit()
        m.gitOverride = old
        let a = m.changesModel(machineId: "m", workspaceId: "w1")
        #expect(a?.loading == true)

        let new = ChangesTests.FakeGit()
        new.handle.current = ChangesTests.status("uncommitted", [ChangedFile(path: "a.rs", section: "unstaged", status: "modified")])
        m.gitOverride = new
        old.handle.cont.yield(.failed(code: "no_route", message: ""))
        await settle()
        let b = m.changesModel(machineId: "m", workspaceId: "w1")
        #expect(b != nil && b !== a)
        #expect(b?.failure == nil)
        #expect(b?.files.map(\.path) == ["a.rs"])
    }

    /// The old client's Changes are closed as it is replaced, before anything asks for the new ones (the
    /// window still draws them until it follows): its late failure is not shown there either.
    @Test func theOldClientsListIsClosedAsItIsReplaced() async {
        let m = AppModel(storage: MemoryStorage())
        let old = ChangesTests.FakeGit()
        m.gitOverride = old
        let a = m.changesModel(machineId: "m", workspaceId: "w1")
        m.gitOverride = ChangesTests.FakeGit()
        old.handle.cont.yield(.failed(code: "no_route", message: ""))
        await settle()
        #expect(old.handle.closed)
        #expect(a?.failure == nil)
    }
}
