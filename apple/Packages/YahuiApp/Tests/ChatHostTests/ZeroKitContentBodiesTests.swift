#if os(macOS)
import AppKit
import AppState
import Foundation
import Testing
@testable import ChatHost

/// A reader of bodies held by reference that answers when the test says: each read waits until it is answered or
/// failed, so every state of a card (loading, failed, read in part, read whole) can be looked at.
@MainActor
private final class HeldReader {
    typealias Part = (data: Data, nextOffset: UInt64, eof: Bool)
    private(set) var calls: [(id: String, offset: UInt64, max: UInt64)] = []
    private var waiting: [(id: String, cont: CheckedContinuation<Part, Error>)] = []

    var reader: ZeroKitChatController.ContentReader {
        { [unowned self] ref, offset, max in
            self.calls.append((ref.id, offset, max))
            return try await withCheckedThrowingContinuation { self.waiting.append((ref.id, $0)) }
        }
    }

    func calls(_ id: String) -> [(id: String, offset: UInt64, max: UInt64)] { calls.filter { $0.id == id } }

    func answer(_ id: String, _ text: String, from offset: UInt64, eof: Bool) {
        guard let i = waiting.firstIndex(where: { $0.id == id }) else { Issue.record("no read of \(id) waits"); return }
        let data = Data(text.utf8)
        waiting.remove(at: i).cont.resume(returning: (data, offset + UInt64(data.count), eof))
    }

    func fail(_ id: String) {
        guard let i = waiting.firstIndex(where: { $0.id == id }) else { Issue.record("no read of \(id) waits"); return }
        waiting.remove(at: i).cont.resume(throwing: CancellationError())
    }
}

/// Bodies held by reference (a tool call's output, a plan's document, a message's text) read when drawn, in parts as
/// the reader reaches the end of what is read, with Loading, Retry and copy; a long pasted block folded and opened.
@Suite("ZeroKit content bodies", .serialized)
@MainActor
struct ZeroKitContentBodiesTests {
    typealias F = ZeroKitToolViewsTests
    typealias D = ZeroKitToolDetailViewsTests

    static let logLines = (1...600).map { "log line \($0)" }
    static let logText = logLines.joined(separator: "\n")
    /// The first part a read gives: 300 whole lines and the start of the next one.
    static let firstPart = logLines.prefix(300).joined(separator: "\n") + "\nlog li"
    static let restPart = String(logText.dropFirst(firstPart.count))

    static func ref(_ id: String, size: Int, mime: String) -> String {
        #"{"id":"\#(id)","version":"1","size":\#(size),"mime":"\#(mime)"}"#
    }

    static let output = D.with(F.tool("b1", 110, name: "fetch_logs", kind: "other", summary: "service logs", display: "{}"),
                               #""output":{"content":\#(ref("blob-1", size: logText.utf8.count, mime: "text/plain")),"preview":"log line 1\nlog line 2"}"#)

    static let planText = "# Ship the cache\n\n1. Move the **reads** behind `CacheStore`\n2. Run the tests"
    static let plan = F.tool("p2", 120, name: "ExitPlanMode", kind: "plan", summary: "Plan",
                             display: #"{"type":"plan","body":{"content":\#(ref("plan-1", size: planText.utf8.count, mime: "text/markdown"))}}"#)

    static let promptText = (1...12).map { "Step \($0) of the long prompt" }.joined(separator: "\n")
    static func message(_ id: String, _ pos: Int, blocks: String) -> (String, String) {
        (id, #"{"id":"\#(id)","position":"\#(pos)","revision":"2","turn_id":"t1","kind":"user_message","blocks":\#(blocks)}"#)
    }
    static let prompt = message("m2", 130, blocks: #"[{"type":"text","body":{"content":\#(ref("msg-1", size: promptText.utf8.count, mime: "text/plain")),"preview":"Step 1 of the long prompt"}}]"#)

    static let pasteLines = (1...80).map { "pasted row \($0)" }
    static let paste = message("m1", 140, blocks: #"[{"type":"text","body":{"text":"Here is the table"}},{"type":"paste","body":{"text":\#(F.json(pasteLines.joined(separator: "\n")))}}]"#)

    /// Lets the reads the drawn cards asked for begin, and their answers arrive.
    static func spin() async { for _ in 0..<40 { await Task.yield() } }

    // MARK: Rows

    /// A body held by reference is a view of its own (a call's output, a plan's document) or a block of its own (a
    /// message's text), never a "[N bytes]" placeholder; a pasted block keeps every line; a read cut inside a
    /// character or a line shows only what is whole. Before: "[N bytes]" lines, the plan fell back to the generic
    /// view, the paste held its first 60 lines.
    @Test func bodiesByReferenceAreViewsAndBlocks() throws {
        let tc = try F.toolCall(Self.output)
        #expect(tc.contentViews.count == 1 && tc.sections.isEmpty)
        let view = try #require(tc.contentViews.first)
        #expect(view.kind == .content && view.title == "OUTPUT" && view.content?.content.id == "blob-1")
        #expect(view.content?.preview == "log line 1\nlog line 2")

        let plan = try F.toolCall(Self.plan)
        #expect(plan.view?.kind == .plan && plan.view?.content?.content.id == "plan-1" && plan.planBlocks.isEmpty)
        #expect(plan.sections.isEmpty)

        let prompt = try #require(ZeroKitChatTimeline.parseItem(Self.prompt.1))
        guard case .userMessage(let blocks, _, _, _, _) = prompt.kind else { Issue.record("not a message"); return }
        #expect(ZeroKitChatTimeline.referencedBodies(blocks).map(\.content.id) == ["msg-1"])
        #expect(prompt.prompt == nil, "a prompt not held whole is not one to send again")

        let paste = try #require(ZeroKitChatTimeline.parseItem(Self.paste.1))
        guard case .userMessage(let pb, _, _, _, _) = paste.kind, case .codeBlock(_, let lines, _) = pb.last else {
            Issue.record("no pasted block"); return
        }
        #expect(lines == Self.pasteLines)

        var loaded = ZeroKitChatTimeline.LoadedContent()
        loaded.append(Data("a\ncaf".utf8) + Data([0xC3]), nextOffset: 6, eof: false)
        #expect(loaded.text == "a\ncaf" && loaded.bytes == 6)
        #expect(ZeroKitChatTimeline.contentRows(loaded, preview: nil, startLine: nil).map(\.text) == ["a"], "the line still being read waits")
        loaded.append(Data([0xA9]), nextOffset: 7, eof: true)
        #expect(loaded.text == "a\ncafé")
        #expect(ZeroKitChatTimeline.contentRows(loaded, preview: nil, startLine: nil).map(\.new) == [1, 2])
        #expect(ZeroKitChatTimeline.contentFacts(loaded, size: 7).hasPrefix("2 lines · "))
    }

    // MARK: Drawn

    /// An opened call's output by reference: Loading with its preview while the first read is in flight; Couldn't
    /// load · Retry when it fails; Retry reads it again; its whole lines numbered once a part comes; the next part
    /// read when the reader scrolls to the end of the box; copy gives the whole text once it is read whole. Every row
    /// at its measured height in each state. Before: one "[N bytes]" line, nothing read.
    @Test func anOutputByReferenceIsReadInPartsWithRetry() async throws {
        for mode in F.modes {
            let reads = HeldReader()
            let f = try F.Fixture(items: [Self.output], light: mode.light, width: mode.width, height: 900)
            f.controller.contentReader = reads.reader
            let closed = f.height("b1") ?? 0
            await Self.spin()
            #expect(reads.calls.isEmpty, "\(mode.name): a closed row reads nothing")

            f.click("tool:b1")
            _ = try f.settle()
            await Self.spin()
            #expect(reads.calls("blob-1").map(\.offset) == [0], "\(mode.name): opening reads the first part")
            #expect(reads.calls.first.map { $0.max <= 32 * 1024 } == true)
            var hits = try f.settle(shot: "content-loading-\(mode.name)")
            #expect((f.height("b1") ?? 0) > closed + 30)
            #expect(f.lines("b1").map(\.text) == ["log line 1", "log line 2"], "\(mode.name): the preview while loading")
            #expect(F.hit(hits, "content-retry:b1:body0") == nil)
            f.expectLaidOut("\(mode.name) loading")

            reads.fail("blob-1")
            await Self.spin()
            hits = try f.settle(shot: "content-failed-\(mode.name)")
            #expect(F.hit(hits, "content-retry:b1:body0")?.label == "Retry", "\(mode.name): a failed read offers Retry")
            f.expectLaidOut("\(mode.name) failed")

            f.click("content-retry:b1:body0")
            await Self.spin()
            #expect(reads.calls("blob-1").map(\.offset) == [0, 0], "\(mode.name): Retry reads it again")
            reads.answer("blob-1", Self.firstPart, from: 0, eof: false)
            await Self.spin()
            hits = try f.settle(shot: "content-part-\(mode.name)")
            let shown = f.lines("b1").map(\.text)
            #expect(shown.first == "log line 1" && !shown.contains("log li"), "\(mode.name): whole lines only")
            #expect(F.hit(hits, "copy:tool:b1:body0") == nil, "\(mode.name): no copy before it is read whole")
            #expect(reads.calls("blob-1").count == 2, "\(mode.name): the next part waits for the reader")
            f.expectLaidOut("\(mode.name) read in part")

            // The reader reaches the end of the box: the next part is read from where the first ended.
            f.controller.nestedVerticalOffsets["tool-scroll:b1:body0"] = 1_000_000
            _ = try f.settle()
            await Self.spin()
            #expect(reads.calls("blob-1").map(\.offset) == [0, 0, UInt64(Self.firstPart.utf8.count)], "\(mode.name): the second part")
            reads.answer("blob-1", Self.restPart, from: UInt64(Self.firstPart.utf8.count), eof: true)
            await Self.spin()
            f.controller.nestedVerticalOffsets["tool-scroll:b1:body0"] = 1_000_000
            hits = try f.settle(shot: "content-loaded-\(mode.name)")
            #expect(f.lines("b1").map(\.text).last == "log line 600", "\(mode.name): \(f.lines("b1").map(\.text).suffix(2))")
            #expect(F.hit(hits, "content-retry:b1:body0") == nil)
            f.expectLaidOut("\(mode.name) loaded")

            NSPasteboard.yahui.clearContents()
            f.click("copy:tool:b1:body0")
            #expect(NSPasteboard.yahui.string(forType: .string) == Self.logText, "\(mode.name): copy gives the text as it is")
        }
    }

    /// A plan held by reference is read whole when opened and drawn as the same Markdown, with Copy plan; a message's
    /// text held by reference is read when drawn and shown as its lines. Before: the plan fell back to the generic
    /// view and the message said "[N bytes]".
    @Test func aPlanAndAMessageByReferenceAreReadAndDrawn() async throws {
        for mode in F.modes {
            let reads = HeldReader()
            let f = try F.Fixture(items: [Self.plan, Self.prompt], light: mode.light, width: mode.width, height: 1100)
            f.controller.contentReader = reads.reader
            _ = try f.settle()
            await Self.spin()
            #expect(reads.calls("msg-1").map(\.offset) == [0], "\(mode.name): a message's body is read when drawn")
            #expect(reads.calls("plan-1").isEmpty, "\(mode.name): a closed plan is not read")
            reads.answer("msg-1", Self.promptText, from: 0, eof: true)

            f.click("tool:p2")
            _ = try f.settle()
            await Self.spin()
            #expect(reads.calls("plan-1").map(\.offset) == [0])
            reads.answer("plan-1", Self.planText, from: 0, eof: true)
            await Self.spin()
            let hits = try f.settle(shot: "content-plan-message-\(mode.name)")
            let planLines = f.lines("p2").map(\.text)
            #expect(planLines.contains("Ship the cache") && planLines.contains { $0.contains("reads") && !$0.contains("**") },
                    "\(mode.name): the plan as Markdown: \(planLines)")
            #expect(F.hit(hits, "copy:tool:p2:view")?.label == "Copy plan")
            #expect(f.lines("m2").map(\.text) == Self.promptText.components(separatedBy: "\n"), "\(mode.name): the message's lines")
            f.expectLaidOut("\(mode.name) plan and message")
        }
    }

    /// A long pasted block shows its first lines with "Show all N lines" and opens in place to every line, "Show
    /// less" folding it again; its height follows each state. Before: its first 60 lines, the rest out of reach.
    @Test func aLongPasteOpensInPlace() throws {
        for mode in F.modes {
            let f = try F.Fixture(items: [Self.paste], light: mode.light, width: mode.width, height: 2000)
            var hits = try f.settle(shot: "paste-folded-\(mode.name)")
            let folded = f.height("m1") ?? 0
            #expect(F.hit(hits, "code-more:code:m1:1")?.label == "Show all 80 lines", "\(mode.name)")
            #expect(f.lines("m1").map(\.text).suffix(1) == ["pasted row \(ZeroKitChatTimeline.collapsedCodePreviewLines)"])
            f.expectLaidOut("\(mode.name) folded")

            f.click("code-more:code:m1:1")
            hits = try f.settle(shot: "paste-open-\(mode.name)")
            #expect((f.height("m1") ?? 0) > folded + 500, "\(mode.name): open shows every line")
            #expect(F.hit(hits, "code-more:code:m1:1")?.label == "Show less")
            #expect(f.lines("m1").map(\.text).last == "pasted row 80")
            f.expectLaidOut("\(mode.name) open")

            f.click("code-more:code:m1:1")
            _ = try f.settle()
            #expect(abs((f.height("m1") ?? 0) - folded) < 0.5, "\(mode.name): Show less folds it again")
            f.expectLaidOut("\(mode.name) folded again")
        }
    }
}
#endif
