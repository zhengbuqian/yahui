#if os(macOS)
import AppKit
import AppState
import CoreGraphics
import DesignSystem
import Foundation
import Testing
@testable import ChatHost
import ZeroKitCore
import ZeroKitMac

/// A conversation with constructed items.
private final class ToolViewConversation: ConversationHandle, @unchecked Sendable {
    private let headerValue: ConversationHeaderValue
    private let itemsById: [String: String]
    private let order: [String]

    init(header: ConversationHeaderValue, items: [(String, String)]) {
        headerValue = header
        order = items.map(\.0)
        itemsById = Dictionary(uniqueKeysWithValues: items)
    }

    func next() async -> ConversationSignal? { nil }
    func header() -> ConversationHeaderValue? { headerValue }
    func itemStamps() -> [String: ItemStampValue] {
        Dictionary(uniqueKeysWithValues: order.map { ($0, ItemStampValue(revision: "2", head: false)) })
    }
    func items(ids: [String]) -> [String] { ids.compactMap { itemsById[$0] } }
    func loadEarlier(limit: UInt32?) async throws -> Int { 0 }
    func loadItems(ids: [String], runs: [String], head: Bool, since: String?) async throws -> Int { 0 }
    func readContent(id: String, version: String, size: UInt64, offset: UInt64, maxBytes: UInt64) async throws -> ContentChunkValue {
        ContentChunkValue(data: Data(), nextOffset: 0, eof: true, size: 0)
    }
    func outbox() -> [OutboxEntryValue] { [] }
    func sendPrompt(_ text: String) async throws -> SentValue { SentValue(commandId: "c1", receipt: "delivered") }
    func stop() async throws -> SentValue { SentValue(commandId: "c2", receipt: "delivered") }
    func steer() async throws -> SentValue { SentValue(commandId: "c3", receipt: "delivered") }
    func answer(requestId: String, optionId: String, text: String?, answers: [QuestionAnswerValue]) async throws -> SentValue {
        SentValue(commandId: "c4", receipt: "delivered")
    }
    func check(commandId: String) async throws {}
    func resolve(commandId: String) async throws {}
    func dismiss(commandId: String) {}
    func close() {}
}

/// The opened views of read, search and web search tool calls and of an edit's diff: their rows (numbers, groups,
/// marks, counts, hunks), the rows the ZeroKit chat draws for them, what selecting them copies, and their heights.
@Suite("ZeroKit tool views", .serialized)
@MainActor
struct ZeroKitToolViewsTests {
    typealias Row = ZeroKitChatTimeline.ToolViewRow

    // MARK: Fixture data

    static func json(_ s: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [s], options: [])
        let arr = String(decoding: data, as: UTF8.self)
        return String(arr.dropFirst().dropLast())
    }

    /// A tool call item; `display`: its display object as JSON; `output`: its output text.
    static func tool(_ id: String, _ pos: Int, name: String, kind: String, summary: String, display: String, output: String? = nil) -> (String, String) {
        let out = output.map { #","output":{"text":\#(json($0))}"# } ?? ""
        return (id, #"{"id":"\#(id)","position":"\#(pos)","revision":"2","turn_id":"t1","kind":"tool_call","call_id":"call-\#(id)","name":"\#(name)","tool_kind":"\#(kind)","state":"succeeded","summary":"\#(summary)","display":\#(display)\#(out)}"#)
    }

    static let longLine = "let message = \"" + String(repeating: "a long line of text that runs past the card ", count: 4) + "\""

    static let readOutput = (0..<6).map { i in i == 2 ? longLine : "let value\(i) = compute(\(i))" }.joined(separator: "\n")
    static let read = tool("r1", 110, name: "Read", kind: "read", summary: "/Users/example/project/Sources/App/Model.swift",
                           display: #"{"type":"read","path":"/Users/example/project/Sources/App/Model.swift","start_line":120,"end_line":125,"total_lines":400}"#,
                           output: readOutput)

    static let grepOutput = [
        "Sources/App/Model.swift:12:func load() { cache.load() }",
        "Sources/App/View.swift:40:    model.load()",
        "Sources/App/Model.swift:30:    // load again",
        "Tests/AppTests/ModelTests.swift:8:    try model.load()",
    ].joined(separator: "\n")
    static let grep = tool("s1", 120, name: "Grep", kind: "search", summary: "load",
                           display: #"{"type":"search","mode":"content","pattern":"load"}"#, output: grepOutput)

    static let files = tool("s2", 130, name: "Glob", kind: "search", summary: "**/*.swift",
                            display: #"{"type":"search","mode":"files","pattern":"**/*.swift","files":3}"#,
                            output: "Found 3 files\nSources/App/Model.swift\nSources/App/View.swift\nSources/App/Deeply/Nested/Folder/With/A/Long/Name/Settings.swift")

    static let web = tool("w1", 140, name: "WebSearch", kind: "fetch", summary: "swift regex",
                          display: #"{"type":"web","op":"search","query":"swift regex","results":[{"url":"https://docs.example.com/swift/regex","title":"Regular expressions in Swift"},{"url":"https://blog.example.com/posts/2024/a-long-path/regex-builder-guide","title":"A guide to RegexBuilder"},{"url":"https://example.org/q/12345"}]}"#)

    static let twoHunks = """
        --- a/Sources/App/Model.swift
        +++ b/Sources/App/Model.swift
        @@ -10,4 +10,5 @@ struct Model {
             var name: String
        -    var count = 0
        +    var count = 1
        +    var total = 0
             var flag = false
        @@ -40,3 +41,3 @@ func load() {
             let a = 1
        -    let b = 2
        +    let b = 3
        """
    static let edit = tool("e1", 150, name: "Edit", kind: "edit", summary: "Model.swift",
                           display: #"{"type":"diff","files":[{"path":"/Users/example/project/Sources/App/Model.swift","op":"modify","added":3,"removed":2,"diff":{"text":\#(json(twoHunks))}}]}"#)

    static let newFileDiff = "--- /dev/null\n+++ b/Notes.md\n@@ -0,0 +1,3 @@\n+# Notes\n+\n+First line of the notes."
    static let created = tool("e2", 160, name: "Write", kind: "edit", summary: "Notes.md",
                              display: #"{"type":"diff","files":[{"path":"/Users/example/project/Notes.md","op":"add","added":3,"removed":0,"diff":{"text":\#(json(newFileDiff))}}]}"#)

    static let longDiffRows = 1200
    static let longDiff = "@@ -1,0 +1,\(longDiffRows) @@\n" + (1...longDiffRows).map { "+line \($0) of the generated table" }.joined(separator: "\n")
    static let long = tool("e3", 170, name: "Write", kind: "edit", summary: "table.txt",
                           display: #"{"type":"diff","files":[{"path":"/Users/example/project/table.txt","op":"modify","added":\#(longDiffRows),"removed":0,"diff":{"text":\#(json(longDiff))}}]}"#)

    static func toolCall(_ item: (String, String)) throws -> ZeroKitChatTimeline.ToolCallData {
        let entry = try #require(ZeroKitChatTimeline.parseItem(item.1))
        guard case .toolCall(let tc) = entry.kind else { Issue.record("not a tool call"); throw CancellationError() }
        return tc
    }

    // MARK: Rows

    /// A read numbers its lines from the read's first line, or by the numbers its output gives; its path and language
    /// come with it. Before: the read's output was plain lines without numbers.
    @Test func readRowsAreNumberedFromTheReadsFirstLine() throws {
        let view = try #require(try Self.toolCall(Self.read).view)
        #expect(view.kind == .read)
        #expect(view.rows.map(\.new) == Array(120...125).map(Optional.some))
        #expect(view.rows[2].text == Self.longLine)
        #expect(view.path == "/Users/example/project/Sources/App/Model.swift" && view.line == 120)
        #expect(view.language == "swift")
        #expect(try Self.toolCall(Self.read).sections.isEmpty, "the view replaces the generic output box")

        let numbered = ZeroKitChatTimeline.readView(path: "a.py", startLine: nil, text: "    7\timport os\n    8→print(os.name)\n")
        #expect(numbered.rows.map(\.new) == [7, 8])
        #expect(numbered.rows.map(\.text) == ["import os", "print(os.name)"], "the numbers are not part of the line")
        let bare = ZeroKitChatTimeline.readView(path: nil, startLine: nil, text: "one\ntwo")
        #expect(bare.rows.allSatisfy { $0.new == nil }, "a read that does not say where it starts is not numbered")
        let capped = ZeroKitChatTimeline.readView(path: nil, startLine: 1, text: (1...30).map(String.init).joined(separator: "\n"), cap: 25)
        #expect(capped.rows.count == 26 && capped.rows.last == Row(kind: .note, text: "5 more lines"))
    }

    /// A content search groups its hits by file in the order the files first come, each hit with its line and its
    /// matched text; the count line says how many of each. Before: the output was plain lines.
    @Test func searchHitsAreGroupedByFileWithMarksAndCounts() throws {
        let view = try #require(try Self.toolCall(Self.grep).view)
        #expect(view.kind == .search)
        #expect(view.rows.map(\.kind) == [.file, .code, .code, .file, .code, .file, .code])
        #expect(view.rows.filter { $0.kind == .file }.map(\.text) == ["Sources/App/Model.swift", "Sources/App/View.swift", "Tests/AppTests/ModelTests.swift"])
        #expect(view.rows.filter { $0.kind == .code }.map(\.new) == [12, 30, 40, 8])
        #expect(view.rows[1].text == "func load() { cache.load() }")
        #expect(view.rows[1].marks == [5..<9, 20..<24], "every match in the line")
        #expect(view.rows[0].link == "Sources/App/Model.swift" && view.rows[0].linkLine == 12)
        #expect(view.count == "4 matches in 3 files")
        #expect(view.copyText == "load")

        let given = try #require(ZeroKitChatTimeline.searchView(pattern: "lo+ad", mode: "content", matches: 9, files: 5, truncated: true,
                                                                 text: "a.swift:1:looad here"))
        #expect(given.count == "9 matches in 5 files · truncated", "the tool's counts win over the lines shown")
        #expect(given.rows[1].marks == [0..<5], "the pattern is matched as an expression")
        #expect(ZeroKitChatTimeline.searchView(pattern: "x", mode: "content", matches: nil, files: nil, truncated: false,
                                               text: "no hits here\nnor here") == nil, "output without hits stays plain text")
    }

    /// A files-only result is a list of path links, a line of words in it left out; a web search is a list of its
    /// numbered results. Before: both were plain lines, and web results were not drawn.
    @Test func filesOnlyAndWebResultsAreLists() throws {
        let files = try #require(try Self.toolCall(Self.files).view)
        #expect(files.rows.map(\.kind) == [.file, .file, .file])
        #expect(files.rows.map(\.link) == ["Sources/App/Model.swift", "Sources/App/View.swift",
                                           "Sources/App/Deeply/Nested/Folder/With/A/Long/Name/Settings.swift"])
        #expect(files.count == "3 files")

        let web = try #require(try Self.toolCall(Self.web).view)
        #expect(web.kind == .web)
        #expect(web.rows.map(\.new) == [1, 2, 3])
        #expect(web.rows.map(\.text) == ["Regular expressions in Swift", "A guide to RegexBuilder", "https://example.org/q/12345"])
        #expect(web.rows.map(\.link) == ["https://docs.example.com/swift/regex", "https://blog.example.com/posts/2024/a-long-path/regex-builder-guide",
                                         "https://example.org/q/12345"])
        #expect(web.rows.map(\.detail) == ["https://docs.example.com/swift/regex", "https://blog.example.com/posts/2024/a-long-path/regex-builder-guide", nil],
                "a result without a title is its URL once")
        #expect(web.count == "3 results")
    }

    /// An edit's diff: hunk headers between hunks, old and new numbers counted from each header, "New file" over a
    /// created file, every row kept (no cap). Before: raw diff lines capped at 1000, without numbers.
    @Test func diffRowsCarryBothNumbersHunksAndNewFile() throws {
        let rows = try #require(try Self.toolCall(Self.edit).diffFiles.first).rows
        #expect(rows.map(\.kind) == [.hunk, .code, .remove, .add, .add, .code, .hunk, .code, .remove, .add])
        #expect(rows.map(\.old) == [nil, 10, 11, nil, nil, 12, nil, 40, 41, nil])
        #expect(rows.map(\.new) == [nil, 10, nil, 11, 12, 13, nil, 41, nil, 42])
        #expect(rows[2].text == "    var count = 0", "the sign is not part of the line")
        #expect(rows[0].text == "@@ -10,4 +10,5 @@ struct Model {")

        let created = try #require(try Self.toolCall(Self.created).diffFiles.first).rows
        #expect(created.first == Row(kind: .note, text: "New file"))
        #expect(created.dropFirst().map(\.new) == [nil, 1, 2, 3])

        let unnumbered = ZeroKitChatTimeline.diffRows("@@ fn main\n-a\n+b", op: "modify")
        #expect(unnumbered.map(\.text) == ["fn main", "a", "b"] && unnumbered.allSatisfy { $0.old == nil && $0.new == nil },
                "a header without numbers numbers nothing")

        let long = try #require(try Self.toolCall(Self.long).diffFiles.first).rows
        #expect(long.count == Self.longDiffRows + 1)
        #expect(ZeroKitChatTimeline.diffShownRows(long.count, extra: 0) == 40)
        #expect(ZeroKitChatTimeline.diffMoreLabel(long.count, shown: 40) == "Show 500 more lines")
        #expect(ZeroKitChatTimeline.diffMoreLabel(long.count, shown: 1040) == "Show 161 more lines")
        #expect(ZeroKitChatTimeline.diffMoreLabel(long.count, shown: long.count) == nil)
    }

    // MARK: Drawn

    @MainActor
    final class Fixture {
        let model = AppModel(storage: MemoryStorage())
        let controller: ZeroKitChatController
        let canvas: ZeroKitCanvasView
        let session: ChatSession
        let viewport: CGSize
        private var now = 10.0

        /// `prompts`: each item in a turn of its own after a prompt; else the items as given. `capabilities`: the header's.
        init(items: [(String, String)], light: Bool = true, width: CGFloat = 760, height: CGFloat = 900, prompts: Bool = true,
             capabilities: String = "{}") throws {
            viewport = CGSize(width: width, height: height)
            let header = ConversationHeaderValue(conversationId: "c1", agentKind: "example", agentName: "Example", generation: "g1", revision: "2",
                                                 title: "Tools", turnsJSON: "[" + items.indices.map { #"{"id":"t\#($0 + 1)","position":"\#(100 * ($0 + 1))","revision":"2","state":"ended","outcome":"completed"}"# }.joined(separator: ",") + "]",
                                                 infoJSON: #"{"title":"Tools","cwd":"/Users/example/project"}"#,
                                                 liveJSON: #"{"activity":{"state":"idle"}}"#, capabilitiesJSON: capabilities)
            // Each tool call in a turn of its own, after the prompt: several calls of one turn would fold into one work row.
            var all: [(String, String)] = []
            for (i, item) in items.enumerated() where prompts {
                let t = "t\(i + 1)", pos = 100 * (i + 1)
                all.append(("u\(i + 1)", #"{"id":"u\#(i + 1)","position":"\#(pos)","revision":"2","turn_id":"\#(t)","kind":"user_message","blocks":[{"type":"text","body":{"text":"Look at the model"}}]}"#))
                all.append((item.0, item.1.replacingOccurrences(of: #""turn_id":"t1""#, with: #""turn_id":"\#(t)""#)
                    .replacingOccurrences(of: #""position":"\#(Self.position(item.1))""#, with: #""position":"\#(pos + 10)""#)))
            }
            session = ChatSession(machineId: "m1", conversationId: "c1", handle: ToolViewConversation(header: header, items: prompts ? all : items))
            controller = ZeroKitChatController(machineId: "m1", paneId: "p1", model: model)
            controller.theme = Theme.system(for: light ? .light : .dark)
            canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: viewport))
            canvas.isLightMode = light
            canvas.controller = controller
            controller.canvasView = canvas
            session.refresh()
            controller.attach(session: session, launchJSON: nil)
            canvas.layoutSubtreeIfNeeded()
            _ = try settle()
        }

        @discardableResult
        func settle(shot: String? = nil) throws -> [HitRegion] {
            _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
            for _ in 0..<90 {
                _ = controller.step(dt: 1.0 / 60.0, viewportPt: viewport, now: now)
                now += 1.0 / 60.0
            }
            controller.isAutoFollow = false
            controller.scroll.snapTo(0)
            let snap = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
            if let shot { saveShot(snap.image, name: shot) }
            return snap.scene.hitRegions
        }

        static func position(_ json: String) -> String {
            guard let r = json.range(of: #""position":""#) else { return "" }
            return String(json[r.upperBound...].prefix { $0 != "\"" })
        }

        func click(_ id: String) { controller.handleAction(id: id, pointPt: .zero, modifiers: [], clickCount: 1) }
        func lines(_ id: String) -> [SelectableLine] { controller.textSelection.lines.filter { $0.blockID == id } }
        func height(_ id: String) -> Float? { controller.rowsOnScreenForTesting().first { $0.id == id }?.height }

        /// Every row on screen is placed at the height it measures from scratch, and none overlaps the next.
        func expectLaidOut(_ stage: String, sourceLocation: SourceLocation = #_sourceLocation) {
            let probes = controller.rowsOnScreenForTesting()
            #expect(!probes.isEmpty, "\(stage): rows on screen", sourceLocation: sourceLocation)
            for p in probes {
                #expect(abs(p.height - p.freshHeight) < 0.5, "\(stage): \(p.id) is laid out at \(p.height), measures \(p.freshHeight)",
                        sourceLocation: sourceLocation)
            }
            for (a, b) in zip(probes, probes.dropFirst()) {
                #expect(a.screenTop + a.height <= b.screenTop + 0.5, "\(stage): \(a.id) ends below \(b.id)'s top", sourceLocation: sourceLocation)
            }
        }

        /// Drags from the start of `first` to the end of `last` and copies: what copy gives.
        func copy(from first: SelectableLine, to last: SelectableLine) throws -> String? {
            let atlas = canvas.compositor.atlas
            let endW = atlas.measureWidth(text: last.text, role: last.role, sizePt: last.sizePt)
            let start = CGPoint(x: first.rectPt.minX + 0.3, y: first.rectPt.midY)
            let end = CGPoint(x: last.rectPt.minX + endW + 0.3, y: last.rectPt.midY)
            _ = controller.handlePointerDown(pointPt: start, clickCount: 1, modifiers: [])
            controller.handlePointerDrag(pointPt: CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2))
            controller.handlePointerDrag(pointPt: end)
            controller.handlePointerUp(pointPt: end)
            _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
            return controller.copySelectionAsPlainText() ? NSPasteboard.yahui.string(forType: .string) : nil
        }

        private func saveShot(_ image: CGImage, name: String) {
            guard let dir = ProcessInfo.processInfo.environment["YAHUI_TOOLVIEW_SHOTS_DIR"], !dir.isEmpty,
                  let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            let light = controller.theme.appearance == .light
            ctx.setFillColor(light ? CGColor(red: 1, green: 1, blue: 1, alpha: 1) : CGColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard let flat = ctx.makeImage(), let png = ZeroKitRichBlockRasterizer.encodePNG(flat) else { return }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    static func hit(_ hits: [HitRegion], _ id: String) -> HitRegion? { hits.first { $0.id == id } }

    static let modes: [(light: Bool, width: CGFloat, name: String)] = [
        (true, 760, "light"), (false, 760, "dark"), (true, 390, "light-narrow"), (false, 390, "dark-narrow"),
    ]

    /// An opened read draws its lines without their numbers as text (the numbers sit in the gutter), the long line
    /// scrolls sideways, its path is a link to the file at the read's first line; copying its lines gives them without
    /// numbers. Before: plain lines, no link, no sideways scroll.
    @Test func anOpenedReadDrawsNumberedCodeWithAPathLink() throws {
        for mode in Self.modes {
            let f = try Fixture(items: [Self.read], light: mode.light, width: mode.width)
            f.click("tool:r1")
            let hits = try f.settle(shot: "read-\(mode.name)")
            let link = try #require(Self.hit(hits, "link:toolview:r1"))
            #expect(link.label == "/Users/example/project/Sources/App/Model.swift")
            #expect(f.controller.actionLinks["link:toolview:r1"] == "/Users/example/project/Sources/App/Model.swift")
            #expect(Self.hit(hits, "copy:tool:r1:view")?.label == "Copy path")
            let lines = f.lines("r1")
            #expect(lines.map(\.text) == Self.readOutput.components(separatedBy: "\n"), "\(mode.name): the lines, no numbers")
            #expect(f.controller.horizontalZones.contains { $0.id == "tool-h:r1:view" && $0.maxOffset > 50 }, "the long line scrolls sideways")
            let copied = try f.copy(from: try #require(lines.first), to: try #require(lines.last))
            #expect(copied == Self.readOutput, "\(mode.name): copy gives the lines without the gutter")
            f.expectLaidOut(mode.name)
        }
    }

    /// An opened edit's path is the same link as an opened read's: a link region labelled with the whole path, the file
    /// it opens (at the edit's first numbered line, as a read's opens at its first line), the pointing hand over it.
    /// Before: the edit's path was plain text with no region.
    @Test func anOpenedEditsPathIsALinkAsAReadsIs() throws {
        for mode in Self.modes {
            let f = try Fixture(items: [Self.read, Self.edit], light: mode.light, width: mode.width)
            f.click("tool:r1")
            f.click("tool:e1")
            let hits = try f.settle(shot: "edit-path-\(mode.name)")
            let read = try #require(Self.hit(hits, "link:toolview:r1"), "\(mode.name)")
            let edit = try #require(Self.hit(hits, "link:diff:e1:0"), "\(mode.name): the edit's path is a link")
            #expect(edit.role == .link && edit.role == read.role)
            #expect(edit.label == "/Users/example/project/Sources/App/Model.swift")
            #expect(f.controller.actionLinks["link:diff:e1:0"] == "/Users/example/project/Sources/App/Model.swift")
            #expect(f.controller.actionLinkLines["link:diff:e1:0"] == 10, "the first hunk's first line")
            #expect(f.controller.actionLinkLines["link:toolview:r1"] == 120)
            #expect(abs(edit.rectPt.height - read.rectPt.height) < 0.5, "the same height of region in the same header")
            let card = try #require(Self.hit(hits, "tool:e1"))
            #expect(edit.rectPt.maxX <= card.rectPt.maxX, "\(mode.name): a long path is cut to the card")
            for id in ["link:toolview:r1", "link:diff:e1:0"] {
                let r = try #require(Self.hit(hits, id))
                f.controller.handleHover(id: id, pointerPt: CGPoint(x: r.rectPt.midX, y: r.rectPt.midY))
                #expect(f.controller.pointer.kind == .link, "\(mode.name): \(id)")
                f.controller.handleHover(id: nil, pointerPt: nil)
            }
        }
    }

    /// An opened search draws each file as a link with its hits under it; a files-only result a link per path; a web
    /// search its results with their links. Before: plain lines without links.
    @Test func openedSearchesAndWebResultsDrawLinks() throws {
        for mode in Self.modes {
            let f = try Fixture(items: [Self.grep, Self.files, Self.web], light: mode.light, width: mode.width)
            f.click("tool:s1")
            f.click("tool:s2")
            f.click("tool:w1")
            let hits = try f.settle(shot: "search-\(mode.name)")
            #expect(Self.hit(hits, "link:toolview:s1:view:0")?.label == "Sources/App/Model.swift")
            #expect(Self.hit(hits, "link:toolview:s1:view:5")?.label == "Tests/AppTests/ModelTests.swift")
            #expect(f.lines("s1").map(\.text) == ["Sources/App/Model.swift", "func load() { cache.load() }", "    // load again",
                                                  "Sources/App/View.swift", "    model.load()", "Tests/AppTests/ModelTests.swift", "    try model.load()"])
            #expect(Self.hit(hits, "link:toolview:s2:view:2")?.label == "Sources/App/Deeply/Nested/Folder/With/A/Long/Name/Settings.swift")
            if mode.width < 500 {
                let long = try #require(Self.hit(hits, "link:toolview:s2:view:2"))
                let card = try #require(Self.hit(hits, "tool:s2"))
                #expect(long.rectPt.maxX <= card.rectPt.maxX, "a long path is cut to the card")
            }
            #expect(Self.hit(hits, "link:toolview:w1:view:1")?.label == "https://blog.example.com/posts/2024/a-long-path/regex-builder-guide")
            #expect(f.controller.actionLinks["link:toolview:w1:view:0"] == "https://docs.example.com/swift/regex")
            #expect(Self.hit(hits, "link:toolview:w1:view:2")?.label == "https://example.org/q/12345")
            f.expectLaidOut(mode.name)
        }
    }

    /// An opened edit draws hunks with both numbers and the rows' text alone selectable; a created file says so; a
    /// long diff shows its first rows, and each "Show more" reveals more and the row grows; closed and opened again it
    /// keeps what was revealed, laid out at its measured height every time. Before: raw lines, capped at 1000 rows.
    @Test func openedEditsDrawHunksAndALongDiffShowsMore() throws {
        for mode in Self.modes {
            let f = try Fixture(items: [Self.edit, Self.created], light: mode.light, width: mode.width)
            f.click("tool:e1")
            f.click("tool:e2")
            _ = try f.settle(shot: "edit-\(mode.name)")
            #expect(f.lines("e1").map(\.text) == ["@@ -10,4 +10,5 @@ struct Model {", "    var name: String", "    var count = 0", "    var count = 1",
                                                  "    var total = 0", "    var flag = false", "@@ -40,3 +41,3 @@ func load() {", "    let a = 1",
                                                  "    let b = 2", "    let b = 3"])
            #expect(f.lines("e2").map(\.text) == ["@@ -0,0 +1,3 @@", "# Notes", "", "First line of the notes."], "\"New file\" is not content")
            f.expectLaidOut("\(mode.name) edits")

            let g = try Fixture(items: [Self.long], light: mode.light, width: mode.width)
            g.click("tool:e3")
            var hits = try g.settle(shot: "long-diff-\(mode.name)")
            #expect(Self.hit(hits, "tool-more:e3:0")?.label == "Show 500 more lines")
            #expect(g.lines("e3").count <= 40, "only the first rows are laid out")
            let first = try #require(g.height("e3"))
            g.expectLaidOut("\(mode.name) first rows")

            g.click("tool-more:e3:0")
            hits = try g.settle(shot: "long-diff-more-\(mode.name)")
            let more = try #require(g.height("e3"))
            #expect(more > first + 400, "the row grows by the rows shown: \(first) → \(more)")
            g.expectLaidOut("\(mode.name) more")

            g.click("tool:e3")
            _ = try g.settle()
            let closed = try #require(g.height("e3"))
            #expect(closed < 40)
            g.expectLaidOut("\(mode.name) closed")
            g.click("tool:e3")
            _ = try g.settle()
            #expect(abs((g.height("e3") ?? 0) - more) < 0.5, "opened again, it keeps the rows revealed")
            g.expectLaidOut("\(mode.name) opened again")

            g.click("tool-more:e3:0")
            g.click("tool-more:e3:0")
            hits = try g.settle()
            #expect(Self.hit(hits, "tool-more:e3:0") == nil, "every row shown: no bar")
            g.expectLaidOut("\(mode.name) all rows")
        }
    }
}
#endif
