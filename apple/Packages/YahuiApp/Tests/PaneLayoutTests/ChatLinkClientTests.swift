@testable import AppState
import Foundation
import Testing
@testable import ChatHost

/// A local link's menu in the chat offers Show Changes when its workspace's Changes list the file. The
/// link's resolve that the client's replacement cut off failed there, and the item was not offered; it is
/// asked again from the new client. One that failed because the machine's link was down (the same client
/// dialling its hub again) is asked again when the link is back.
private let linkResolved = ResolvedFile(root: FileRoot(scope: .workspace("w"), dir: "/Users/example/proj"), scope: .workspace("w"), path: "a.txt",
                                        absolute: "/Users/example/proj/a.txt", stat: FileStat(kind: "file", size: 6, revision: "r1"))

@MainActor @Suite("Chat link menu follows the client")
struct ChatLinkClientTests {

    /// The files API of a client whose link to the machine is down while `down`.
    final class LinkFiles: FilesAPI, @unchecked Sendable {
        private let lock = NSLock()
        private var isDown = true
        private var calls = 0
        var down: Bool {
            get { lock.withLock { isDown } }
            set { lock.withLock { isDown = newValue } }
        }
        var asked: Int { lock.withLock { calls } }
        func fileTree(machineId: String, scope: FileScope) -> (any FileTreeHandle)? { nil }
        func filesResolve(machineId: String, link: String, workspaceId: String?, terminalId: String?,
                          conversationId: String?) async throws -> ResolvedFile {
            try lock.withLock {
                calls += 1
                if isDown { throw FilesError(code: "no_route") }
            }
            return linkResolved
        }
        func filesStat(machineId: String, scope: FileScope, path: String) async throws -> FileStat { throw FilesError(code: "not_found") }
        func filesRead(machineId: String, scope: FileScope, path: String, offset: UInt64, maxBytes: UInt64?,
                       revision: String?) async throws -> FileChunk { throw FilesError(code: "not_found") }
        func watchFile(machineId: String, scope: FileScope, path: String) -> (any FileWatchHandle)? { nil }
    }

    @Test func aResolveCutOffByANewClientIsAskedAgainFromIt() async {
        let model = AppModel(storage: MemoryStorage())
        let old = ViewerClientTests.Files()
        old.holdResolve = true
        model.filesOverride = old
        model.gitOverride = ViewerClientTests.Git()
        let c = ChatWebController(machineId: "A", paneId: "p", model: model)
        var sent: [String] = []
        c.evaluated = { sent.append($0) }
        c.receive(["type": "ready"])
        c.receive(["type": "linkMenu", "link": "/Users/example/proj/a.txt", "token": "k1"])
        await ViewerClientTests.until { old.heldCount == 1 }
        #expect(old.heldCount == 1, "the resolve on its way from the old client")

        let new = ViewerClientTests.Files()
        new.resolved = linkResolved
        model.filesOverride = new
        old.release()
        let added = { sent.filter { $0.hasPrefix("yahuiChat.linkMenuAdd(") } }
        await ViewerClientTests.until { !added().isEmpty }
        await ViewerClientTests.settle()
        #expect(added().count == 1, "offered once")
        #expect(added().first?.contains("\"changes\"") == true, "Show Changes: \(added())")
    }

    /// The menu opened while the machine's hub restarts: the resolve fails with `no_route` from the same client.
    /// Show Changes is added once the link is back.
    @Test func aResolveTheLinkCutOffIsAskedAgainWhenTheLinkIsBack() async {
        let model = AppModel(storage: MemoryStorage())
        let files = LinkFiles()
        model.filesOverride = files
        model.gitOverride = ViewerClientTests.Git()
        model.connection.machines = [MachineInfo(id: "A", label: "machine-a", reachable: false, link: "offline")]
        model.followLinks()
        let c = ChatWebController(machineId: "A", paneId: "p", model: model)
        var sent: [String] = []
        c.evaluated = { sent.append($0) }
        c.receive(["type": "ready"])
        c.receive(["type": "linkMenu", "link": "/Users/example/proj/a.txt", "token": "k1"])
        await ViewerClientTests.until { files.asked >= 1 }
        try? await Task.sleep(for: .milliseconds(200))
        let added = { sent.filter { $0.hasPrefix("yahuiChat.linkMenuAdd(") } }
        #expect(added().isEmpty, "nothing while the link is down")

        files.down = false
        model.connection.machines = [MachineInfo(id: "A", label: "machine-a", reachable: true, link: "online")]
        model.followLinks()
        await ViewerClientTests.until { !added().isEmpty }
        await ViewerClientTests.settle()
        #expect(added().count == 1, "offered once")
        #expect(added().first?.contains("\"changes\"") == true, "Show Changes: \(added())")
    }
}
