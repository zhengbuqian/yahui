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

/// A conversation with constructed turns and items.
private final class StatusConversation: ConversationHandle, @unchecked Sendable {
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

/// How a turn and an answer ended, how a message reached the agent, and what a turn used: the lines the ZeroKit chat
/// draws for them, their words, their controls, and rows laid out at their measured heights in every state.
@Suite("ZeroKit status lines", .serialized)
@MainActor
struct ZeroKitStatusLinesTests {
    // MARK: Fixture data

    static func user(_ id: String, _ pos: Int, _ turn: String, _ text: String, delivery: String? = nil) -> (String, String) {
        let d = delivery.map { #","delivery":"\#($0)""# } ?? ""
        return (id, #"{"id":"\#(id)","position":"\#(pos)","revision":"2","turn_id":"\#(turn)","created_at":"2000-01-01T10:42:00Z","kind":"user_message","blocks":[{"type":"text","body":{"text":"\#(text)"}}]\#(d)}"#)
    }

    static func answer(_ id: String, _ pos: Int, _ turn: String, _ text: String, ending: String? = nil, author: String? = nil) -> (String, String) {
        let e = ending.map { #","ending":"\#($0)""# } ?? ""
        let a = author.map { #","author":\#($0)"# } ?? ""
        return (id, #"{"id":"\#(id)","position":"\#(pos)","revision":"2","turn_id":"\#(turn)","created_at":"2000-01-01T10:43:00Z","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"\#(text)"}}]\#(e)\#(a)}"#)
    }

    static func tool(_ id: String, _ pos: Int, _ turn: String) -> (String, String) {
        (id, #"{"id":"\#(id)","position":"\#(pos)","revision":"2","turn_id":"\#(turn)","kind":"tool_call","call_id":"call-\#(id)","name":"Bash","tool_kind":"shell","state":"succeeded","summary":"make test"}"#)
    }

    static func work(_ id: String, _ pos: Int, _ turn: String) -> (String, String) {
        (id, #"{"id":"\#(id)","position":"\#(pos)","revision":"2","turn_id":"\#(turn)","kind":"work","last_position":"\#(pos + 5)","tool_calls":2}"#)
    }

    /// A turn record; `extra`: more of its fields as JSON (`"origin":{…}`).
    static func turn(_ id: String, _ pos: Int, outcome: String?, state: String = "ended", durationMs: Int? = nil, extra: String = "") -> String {
        var fields = [#""id":"\#(id)""#, #""position":"\#(pos)""#, #""revision":"2""#, #""state":"\#(state)""#,
                      #""started_at":"2000-01-01T10:40:00Z""#]
        if let outcome { fields.append(#""outcome":"\#(outcome)""#) }
        if let durationMs { fields.append(#""duration_ms":\#(durationMs)"#) }
        if !extra.isEmpty { fields.append(extra) }
        return "{" + fields.joined(separator: ",") + "}"
    }

    static let failureMessage = "The provider refused the request because too many requests were sent in a short time; wait for the window to reset and send it again"

    @MainActor
    final class Fixture {
        let model = AppModel(storage: MemoryStorage())
        let controller: ZeroKitChatController
        let canvas: ZeroKitCanvasView
        let session: ChatSession
        let viewport: CGSize
        private var now = 10.0

        init(items: [(String, String)], turns: [String], light: Bool = true, width: CGFloat = 760, height: CGFloat = 900,
             showTimes: Bool = false) throws {
            viewport = CGSize(width: width, height: height)
            let header = ConversationHeaderValue(conversationId: "c1", agentKind: "example", agentName: "Example", generation: "g1", revision: "2",
                                                 title: "Status", turnsJSON: "[" + turns.joined(separator: ",") + "]",
                                                 infoJSON: #"{"title":"Status","cwd":"/Users/example/project"}"#,
                                                 liveJSON: #"{"activity":{"state":"idle"}}"#)
            session = ChatSession(machineId: "m1", conversationId: "c1", handle: StatusConversation(header: header, items: items))
            controller = ZeroKitChatController(machineId: "m1", paneId: "p1", model: model)
            controller.theme = Theme.system(for: light ? .light : .dark)
            controller.showMessageTimes = showTimes
            canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: viewport))
            canvas.isLightMode = light
            canvas.controller = controller
            controller.canvasView = canvas
            session.refresh()
            controller.attach(session: session, launchJSON: nil)
            canvas.layoutSubtreeIfNeeded()
            _ = try settle()
        }

        /// Draws until every motion has ended, at the top; the hit regions of the last frame. `shot`: also writes the
        /// frame when `YAHUI_STATUS_SHOTS_DIR` is set.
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

        func click(_ id: String) { controller.handleAction(id: id, pointPt: .zero, modifiers: [], clickCount: 1) }

        var rowIds: [String] { controller.timeline.visibleRows().map(\.id) }

        /// The lines of row `id` that can be selected.
        func lines(_ id: String) -> [SelectableLine] { controller.textSelection.lines.filter { $0.blockID == id } }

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

        func height(_ id: String) -> Float? { controller.rowsOnScreenForTesting().first { $0.id == id }?.height }

        private func saveShot(_ image: CGImage, name: String) {
            guard let dir = ProcessInfo.processInfo.environment["YAHUI_STATUS_SHOTS_DIR"], !dir.isEmpty,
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

    // MARK: Turn end

    static let turnEndItems: [(String, String)] = [
        answer("a1", 100, "t1", "Checked the nightly build: it passes."),
        user("u2", 200, "t2", "Rewrite the parser"),
        tool("tc2", 210, "t2"),
        user("u3", 300, "t3", "Deploy the release"),
        user("u4", 400, "t4", "Next question"),
        answer("a4", 410, "t4", "Next answer."),
    ]
    static let turnEndTurns: [String] = [
        turn("t1", 100, outcome: "completed", extra: #""origin":{"kind":"schedule","label":"nightly-review"}"#),
        turn("t2", 200, outcome: "interrupted", durationMs: 12_000),
        turn("t3", 300, outcome: "failed", extra: #""error":{"category":"rate_limit","code":"rate_limit_exceeded","message":{"text":"\#(failureMessage)"}}"#),
        turn("t4", 400, outcome: "completed"),
    ]

    /// A turn the agent started opens with its origin line; an interrupted turn and a failed one end with theirs (the
    /// failure's reason in full, selectable, and a button that copies it); a completed turn has none. Before: no such
    /// rows were drawn.
    @Test func turnEndAndOriginLinesAreDrawnWithTheirTurn() throws {
        for mode in Self.modes {
            let f = try Fixture(items: Self.turnEndItems, turns: Self.turnEndTurns, light: mode.light, width: mode.width)
            let hits = try f.settle(shot: "turn-end-\(mode.name)")
            let ids = f.rowIds
            #expect(ids.firstIndex(of: "origin:t1") == ids.firstIndex(of: "a1").map { $0 - 1 }, "the origin opens its turn: \(ids)")
            #expect(ids.firstIndex(of: "outcome:t2") == ids.firstIndex(of: "tc2").map { $0 + 1 }, "the interruption closes its turn: \(ids)")
            #expect(ids.firstIndex(of: "outcome:t3") == ids.firstIndex(of: "u3").map { $0 + 1 }, "the failure closes its turn: \(ids)")
            #expect(!ids.contains("outcome:t1") && !ids.contains("outcome:t4") && !ids.contains("origin:t2"), "completed and prompted turns say nothing")

            #expect(Self.hit(hits, "status:origin:t1")?.label == "Scheduled run · nightly-review")
            #expect(Self.hit(hits, "status:outcome:t2")?.label == "Interrupted by you · 12s")
            let failed = try #require(Self.hit(hits, "status:outcome:t3"))
            #expect(failed.label == "Failed · Rate limited")
            let details = "rate_limit_exceeded · " + Self.failureMessage
            #expect(failed.value == details)
            #expect(Self.hit(hits, "copy:outcome:t3")?.label == "Copy details", "the failure's details are copied by its button")

            // The reason in full: every line of it drawn, selectable, inside the card.
            let lines = f.lines("outcome:t3")
            #expect(lines.count >= (mode.width < 500 ? 3 : 2), "\(mode.name): the details wrap, \(lines.count) lines")
            #expect(lines.first.map { details.hasPrefix($0.text) } == true)
            #expect(lines.last.map { details.trimmingCharacters(in: .whitespaces).hasSuffix($0.text.trimmingCharacters(in: .whitespaces)) } == true)
            #expect(lines.allSatisfy { failed.rectPt.contains($0.rectPt.insetBy(dx: 0.5, dy: 0.5)) || $0.rectPt.maxY <= failed.rectPt.maxY },
                    "the details stay inside the card")
            f.expectLaidOut(mode.name)
        }
    }

    // MARK: Answer endings

    static let endingItems: [(String, String)] = [
        user("u1", 100, "t1", "Summarise the log"),
        answer("a1", 110, "t1", "The log shows three warnings and", ending: "stopped"),
        user("u2", 200, "t2", "List every file"),
        answer("a2", 210, "t2", "Here are the first files of the list", ending: "max_tokens"),
        user("u3", 300, "t3", "Write the secret down"),
        answer("a3", 310, "t3", "I can't help with that.", ending: "refusal"),
        user("u4", 400, "t4", "Plan the release"),
        answer("a4", 410, "t4", "First draft of the plan: tag, build, publish.", ending: "superseded"),
        answer("a4b", 420, "t4", "The plan: tag the release, build it, publish the notes."),
    ]
    static let endingTurns: [String] = [
        turn("t1", 100, outcome: "interrupted", durationMs: 3000),
        turn("t2", 200, outcome: "truncated"),
        turn("t3", 300, outcome: "refused"),
        turn("t4", 400, outcome: "completed"),
    ]

    /// Each answer ending has its line under the answer: a stopped answer copies from it, a cut-off or declined
    /// answer says so there (its turn adds no second line), and a replaced answer is folded away until Show anyway
    /// opens it in place; Hide folds it again. The rows move with it at their measured heights. Before: no ending was
    /// drawn and the replaced answer was shown whole.
    @Test func answerEndingsAreDrawnAndAReplacedAnswerUnfoldsInPlace() throws {
        for mode in Self.modes {
            let f = try Fixture(items: Self.endingItems, turns: Self.endingTurns, light: mode.light, width: mode.width)
            var hits = try f.settle(shot: "endings-\(mode.name)")
            #expect(Self.hit(hits, "msg:a1")?.value == "Stopped by you · partial answer")
            #expect(Self.hit(hits, "copy:ans:a1") != nil, "a stopped answer is copied from its ending line")
            #expect(Self.hit(hits, "msg:a2")?.value == "Cut off at the output limit · max_tokens")
            #expect(Self.hit(hits, "msg:a3")?.value == "The model declined to answer · refusal")
            #expect(Self.hit(hits, "msg:a4")?.value == "Replaced by a later answer")
            #expect(Self.hit(hits, "msg:a4b")?.value == nil)
            let ids = f.rowIds
            #expect(ids.contains("outcome:t1"), "an interrupted turn says so under its stopped answer")
            #expect(!ids.contains("outcome:t2") && !ids.contains("outcome:t3"), "the answer's own ending says it: \(ids)")

            // Folded: the replaced answer's text is not drawn.
            #expect(Self.hit(hits, "sup:a4")?.label == "Show anyway")
            #expect(f.lines("a4").isEmpty)
            let folded = try #require(f.height("a4"))
            f.expectLaidOut("\(mode.name) folded")

            f.click("sup:a4")
            hits = try f.settle(shot: "superseded-shown-\(mode.name)")
            #expect(Self.hit(hits, "sup:a4")?.label == "Hide")
            #expect(f.lines("a4").contains { $0.text.contains("First draft") }, "shown in place")
            let shown = try #require(f.height("a4"))
            #expect(shown > folded + 10, "the row grows by its text: \(folded) → \(shown)")
            f.expectLaidOut("\(mode.name) shown")

            f.click("sup:a4")
            hits = try f.settle()
            #expect(Self.hit(hits, "sup:a4")?.label == "Show anyway")
            #expect(f.lines("a4").isEmpty)
            #expect(abs((f.height("a4") ?? 0) - folded) < 0.5, "folded again at its folded height")
            f.expectLaidOut("\(mode.name) folded again")
        }
    }

    // MARK: User message marks

    static let markItems: [(String, String)] = [
        user("u1", 100, "t1", "Also check the docs", delivery: "steer"),
        answer("a1", 110, "t1", "Checked."),
        user("u2", 200, "t2", "ok", delivery: "queued"),
        answer("a2", 210, "t2", "Done."),
        user("u3", 300, "t3", "Also check the docs"),
        user("u4", 310, "t3", "ok"),
        answer("a3", 320, "t3", "Fine."),
    ]
    static let markTurns: [String] = [
        turn("t1", 100, outcome: "completed"), turn("t2", 200, outcome: "completed"), turn("t3", 300, outcome: "completed"),
    ]

    /// A steered or queued message's tag is the line under its bubble, where a sent bubble has its mark and a plain
    /// message its time, the time before the tag when message times are on (shown with the pointer over the message,
    /// as the message's meta line is); the bubble is a plain one's, as tall and as wide. Before: the bubbles had no tag.
    @Test func steerAndQueuedTagsSitOnTheLineUnderTheBubble() throws {
        for mode in Self.modes {
            for showTimes in [true, false] {
                let f = try Fixture(items: Self.markItems, turns: Self.markTurns, light: mode.light, width: mode.width, showTimes: showTimes)
                let hits = try f.settle(shot: "user-marks-\(showTimes ? "" : "no-times-")\(mode.name)")
                let stage = "\(mode.name)\(showTimes ? "" : ", times off")"
                let steer = try #require(Self.hit(hits, "msg:u1")), queued = try #require(Self.hit(hits, "msg:u2"))
                let plain = try #require(Self.hit(hits, "msg:u3")), plainShort = try #require(Self.hit(hits, "msg:u4"))
                #expect(steer.value == "Steer")
                #expect(queued.value == "Queued")
                #expect(plain.value == nil)
                // The bubbles are the plain ones': the tag is not in them.
                #expect(abs(steer.rectPt.height - plain.rectPt.height) < 0.5, "\(stage): the tag takes no line of the bubble")
                #expect(abs(steer.rectPt.width - plain.rectPt.width) < 0.5, "\(stage): the width is the text's")
                #expect(abs(queued.rectPt.width - plainShort.rectPt.width) < 0.5, "\(stage): a short message's bubble is its text's width")
                #expect(abs(steer.rectPt.maxX - plain.rectPt.maxX) < 0.5, "\(stage): tagged bubbles keep the bubbles' right edge")

                // The line under the bubble: the tag's, the time before it; a plain message's is its time alone, or none.
                func under(_ id: String, _ bubble: HitRegion) throws -> Float { try #require(f.height(id)) - Float(bubble.rectPt.height) }
                let steerUnder = try under("u1", steer), queuedUnder = try under("u2", queued), plainUnder = try under("u3", plain)
                #expect(abs(steerUnder - queuedUnder) < 0.5)
                if showTimes {
                    #expect(abs(steerUnder - plainUnder) < 0.5, "\(stage): the tag shares the time's line")
                } else {
                    #expect(steerUnder > plainUnder + 10, "\(stage): the tag is a line under the bubble")
                }
                let palette = ResolvedColors(theme: f.controller.theme, isLight: mode.light)
                for (id, tag) in [("u1", "Steer"), ("u2", "Queued")] {
                    let row = try #require(f.controller.timeline.visibleRows().first { $0.id == id })
                    guard case .userMessage(_, _, _, _, let delivery) = row.entry.kind else { Issue.record("\(id) is a user message"); continue }
                    let time: String? = showTimes ? f.controller.messageTimeLabelForTesting(id) : nil
                    let line = f.controller.underBubble(row, delivery: delivery, palette: palette)
                    #expect(line?.words == tag && line?.time == time, "\(stage): \(id)")
                }
                if showTimes {
                    for id in ["u1", "u2", "u3"] { #expect(f.controller.messageTimeLabelForTesting(id) != nil, "\(id): its time under it") }
                }
                f.expectLaidOut(stage)
            }
        }
    }

    // MARK: Usage

    static let usageItems: [(String, String)] = [
        user("u1", 100, "t1", "Run the tests"),
        work("w1", 110, "t1"),
        answer("a1", 120, "t1", "All tests pass."),
        user("u2", 200, "t2", "How long is the file?"),
        answer("a2", 210, "t2", "It has 120 lines."),
        user("u3", 300, "t3", "And the other one?"),
        answer("a3", 310, "t3", "It has 80 lines."),
        user("u4", 400, "t4", "Review the change"),
        answer("a4", 410, "t4", "The change looks right.", author: #"{"name":"reviewer","agent_type":"code-review"}"#),
        answer("a5", 420, "t4", "Nothing else to add.", author: #"{"name":"explorer","agent_type":"explorer"}"#),
        answer("a6", 430, "t4", "The plan holds.", author: #"{"agent_type":"planner"}"#),
        user("u5", 500, "t5", "Keep going"),
        answer("a7", 510, "t5", "Still working on it."),
    ]
    static let usageTurns: [String] = [
        turn("t1", 100, outcome: "completed", durationMs: 8000,
             extra: #""usage":{"input_tokens":9000,"output_tokens":1200,"cost":{"amount":0.21,"currency":"USD"}}"#),
        turn("t2", 200, outcome: "completed", extra: #""usage":{"total_tokens":1234567,"cost":{"amount":0.004,"currency":"USD"}}"#),
        turn("t3", 300, outcome: "completed", extra: #""usage":{"input_tokens":950,"cost":{"amount":12.5,"currency":"credits"}}"#),
        turn("t4", 400, outcome: "completed"),
        turn("t5", 500, outcome: nil, state: "running", extra: #""usage":{"total_tokens":4000}"#),
    ]

    /// An ended turn's usage is the last fact of its Worked line, or, without one, the line under its answer, its
    /// numbers shortened; a running turn's is not drawn. A sub-agent's answer names it and its type. Before: no usage
    /// and no type was drawn.
    @Test func turnUsageAndTheSubagentTypeAreDrawn() throws {
        for mode in Self.modes {
            let f = try Fixture(items: Self.usageItems, turns: Self.usageTurns, light: mode.light, width: mode.width)
            let hits = try f.settle(shot: "usage-\(mode.name)")
            #expect(Self.hit(hits, "work:w1")?.label == "Worked for 8s · 2 tools · 10k tokens · $0.21")
            #expect(Self.hit(hits, "msg:a1")?.value == nil, "the Worked line has the turn's usage, not its answer")
            #expect(Self.hit(hits, "msg:a2")?.value == "1.2M tokens · <$0.01")
            #expect(Self.hit(hits, "msg:a3")?.value == "12.5 credits")
            #expect(Self.hit(hits, "msg:a7")?.value == nil, "a running turn's usage is not drawn")
            let withUsage = try #require(f.height("a2")), without = try #require(f.height("a7"))
            #expect(withUsage > without + 15, "the usage is a line under the answer")

            #expect(Self.hit(hits, "msg:a4")?.label == "reviewer · code-review")
            #expect(Self.hit(hits, "msg:a5")?.label == "explorer", "a type the name already says is not repeated")
            #expect(Self.hit(hits, "msg:a6")?.label == "Subagent · planner")
            f.expectLaidOut(mode.name)
        }
    }
}
#endif
