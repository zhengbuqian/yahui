import AppState
import Foundation
import Testing
@testable import ChatHost

/// A local link's menu in the chat offers Show Changes when its workspace's Changes list the file. The
/// link's resolve that the client's replacement cut off failed there, and the item was not offered; it is
/// asked again from the new client.
@MainActor @Suite("Chat link menu follows the client")
struct ChatLinkClientTests {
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
        new.resolved = ResolvedFile(root: FileRoot(scope: .workspace("w"), dir: "/Users/example/proj"), scope: .workspace("w"), path: "a.txt",
                                    absolute: "/Users/example/proj/a.txt", stat: FileStat(kind: "file", size: 6, revision: "r1"))
        model.filesOverride = new
        old.release()
        let added = { sent.filter { $0.hasPrefix("yahuiChat.linkMenuAdd(") } }
        await ViewerClientTests.until { !added().isEmpty }
        await ViewerClientTests.settle()
        #expect(added().count == 1, "offered once")
        #expect(added().first?.contains("\"changes\"") == true, "Show Changes: \(added())")
    }
}
