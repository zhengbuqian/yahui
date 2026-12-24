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

/// A conversation whose live state changes (the tasks its calls started).
private final class TaskConversation: ConversationHandle, @unchecked Sendable {
    private let lock = NSLock()
    private var headerValue: ConversationHeaderValue
    private let itemsById: [String: String]
    private let order: [String]

    init(header: ConversationHeaderValue, items: [(String, String)]) {
        headerValue = header
        order = items.map(\.0)
        itemsById = Dictionary(uniqueKeysWithValues: items)
    }

    func setLive(_ live: String) { lock.withLock { headerValue.liveJSON = live; headerValue.revision = UUID().uuidString } }
    func next() async -> ConversationSignal? { nil }
    func header() -> ConversationHeaderValue? { lock.withLock { headerValue } }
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
    func stop() async throws -> SentValue { SentValue(commandId: "s1", receipt: "delivered") }
    func steer() async throws -> SentValue { SentValue(commandId: "st1", receipt: "delivered") }
    func answer(requestId: String, optionId: String, text: String?, answers: [QuestionAnswerValue]) async throws -> SentValue {
        SentValue(commandId: "a1", receipt: "delivered")
    }
    func check(commandId: String) async throws {}
    func resolve(commandId: String) async throws {}
    func dismiss(commandId: String) {}
    func close() {}
}

/// A folded work group of an ended turn whose calls started tasks that still run: under its header it draws a line for
/// each of the first three running calls in their order, then the count of the calls past three; the group's measured
/// height holds what it draws, so the answer under it starts below it. The count of running calls changes with the
/// tasks alone (no entry of the group changes), and the group's height follows it.
@Suite("ZeroKit running calls under a folded group", .serialized)
@MainActor
struct ZeroKitFoldLiveLineTests {
    typealias S = ZeroKitEntrySpacingTests

    /// The calls i3 to i7 each started a task (`t0` … `t4`).
    static let launches = ["i3", "i4", "i5", "i6", "i7"]

    static func items() -> [(String, String)] {
        var out: [(String, String)] = [
            S.user("u1", 100, "t1", "Review the docs in the background"),
            S.work("w:1", 200, "t1", last: 260, tools: 6),
            S.item("i2", 210, "t1", #""kind":"tool_call","call_id":"c2","name":"Read","tool_kind":"read","state":"succeeded","summary":"docs/index.md""#),
        ]
        for (n, id) in launches.enumerated() {
            out.append(S.item(id, 220 + n * 10, "t1", #""kind":"tool_call","call_id":"c\#(id)","name":"Agent","tool_kind":"other","state":"succeeded","summary":"Review part \#(n + 1)""#))
        }
        out += [
            S.answer("a1", 300, "t1", "The reviews run in the background and report back when they finish."),
            S.user("u2", 400, "t2", "Meanwhile tidy the readme"),
            S.work("w:2", 500, "t2", last: 510, tools: 1),
            S.item("i8", 510, "t2", #""kind":"tool_call","call_id":"c8","name":"Read","tool_kind":"read","state":"succeeded","summary":"README.md""#),
        ]
        return out
    }

    /// The live state with the first `running` tasks running and the rest completed; the second turn works.
    static func live(running: Int) -> String {
        let since = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-12))
        let tasks = launches.enumerated().map { n, id in
            let state = n < running ? #""state":"running""# : #""state":"completed","duration_ms":4000"#
            return #"{"id":"t\#(n)","kind":"subagent",\#(state),"title":"Review part \#(n + 1)","launched_by":"\#(id)","started_at":"\#(since)"}"#
        }
        return #"{"activity":{"state":"working","since":"\#(since)"},"tasks":[\#(tasks.joined(separator: ","))]}"#
    }

    @MainActor final class Fixture {
        let model = AppModel(storage: MemoryStorage())
        let controller: ZeroKitChatController
        let canvas: ZeroKitCanvasView
        fileprivate let conversation: TaskConversation
        let session: ChatSession
        let viewport: CGSize
        let touch: Bool
        private var now = 10.0
        private(set) var hits: [HitRegion] = []

        init(running: Int, touch: Bool = false, light: Bool = false) throws {
            self.touch = touch
            viewport = touch ? CGSize(width: 390, height: 760) : CGSize(width: 720, height: 760)
            let turns = [S.turn("t1", 100), S.turn("t2", 400, running: true)]
            let header = ConversationHeaderValue(conversationId: "c1", agentKind: "example", agentName: "Example", generation: "g1", revision: "2",
                                                 title: "Tasks", turnsJSON: "[" + turns.joined(separator: ",") + "]",
                                                 infoJSON: #"{"title":"Tasks","cwd":"/Users/example/project"}"#,
                                                 liveJSON: ZeroKitFoldLiveLineTests.live(running: running))
            conversation = TaskConversation(header: header, items: ZeroKitFoldLiveLineTests.items())
            session = ChatSession(machineId: "m1", conversationId: "c1", handle: conversation)
            controller = ZeroKitChatController(machineId: "m1", paneId: "p1", model: model)
            controller.theme = Theme.system(for: light ? .light : .dark)
            controller.showMessageTimes = true
            controller.showCopyFinal = true
            if touch {
                controller.inputIdiom = .touch
                controller.contentInsetBottom = S.Fixture.touchBox
            }
            canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: viewport))
            canvas.isLightMode = light
            canvas.controller = controller
            controller.canvasView = canvas
            session.refresh()
            controller.attach(session: session, launchJSON: nil)
            canvas.layoutSubtreeIfNeeded()
            try settle()
        }

        func step() {
            _ = controller.step(dt: 1.0 / 60.0, viewportPt: viewport, now: now)
            now += 1.0 / 60.0
        }

        func frame(shot: String? = nil) throws {
            let snap = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
            hits = snap.scene.hitRegions
            if let shot { save(snap.image, name: shot) }
        }

        /// The picture over the window's background, so the dark one reads as it shows.
        private func save(_ image: CGImage, name: String) {
            guard let dir = ProcessInfo.processInfo.environment["YAHUI_SPACING_SHOTS_DIR"], !dir.isEmpty,
                  let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            let light = controller.theme.appearance == .light
            let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            ctx.setFillColor(light ? CGColor(red: 1, green: 1, blue: 1, alpha: 1) : CGColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1))
            ctx.fill(all)
            ctx.draw(image, in: all)
            guard let flat = ctx.makeImage(), let png = ZeroKitRichBlockRasterizer.encodePNG(flat) else { return }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }

        func settle(shot: String? = nil) throws {
            try frame()
            for _ in 0..<90 { step() }
            try frame(shot: shot)
        }

        func setRunning(_ n: Int) {
            conversation.setLive(ZeroKitFoldLiveLineTests.live(running: n))
            session.refresh()
        }

        func click(_ id: String) { controller.handleAction(id: id, pointPt: .zero, modifiers: [], clickCount: 1) }

        func row(_ id: String) throws -> (top: Float, bottom: Float, alpha: Float) {
            try #require(controller.rowReadingForTesting(id), "row \(id)")
        }

        /// What the group drew under its header in the last frame, top down.
        func liveLines(_ id: String = "w:1") -> [ZeroKitChatController.DrawnFoldLiveLine] {
            controller.drawnFoldLiveLines.filter { $0.rowId == id }.sorted { $0.rect.minY < $1.rect.minY }
        }

        /// The top of the first line of text drawn for `id`.
        func textTop(_ id: String) throws -> Float {
            Float(try #require(controller.textSelection.lines.filter { $0.blockID == id }.map(\.rectPt.minY).min(), "\(id)'s text"))
        }
    }

    /// With `running` calls running: a line for each of the first three in their order, each with a spinner, then
    /// "+N more" for the rest; the header counts the same calls; no line is a finished call's row (no arrow, no tick)
    /// or a button. The group's measured height holds every line, the lines do not overlap, the answer under it starts
    /// below them, and every row on screen has the height it measures to now (none kept from an earlier state).
    static func expectLaidOut(_ f: Fixture, running: Int, _ what: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let lines = f.liveLines()
        let steps = lines.filter { $0.stepKey != nil }
        #expect(steps.map(\.stepKey) == Array(launches.prefix(min(running, 3))), "\(what): the running calls' lines \(lines)",
                sourceLocation: sourceLocation)
        let spinning = steps.filter(\.spinner).count
        #expect(spinning == steps.count, "\(what): each running call's line spins", sourceLocation: sourceLocation)
        let more = lines.filter { $0.stepKey == nil }
        #expect(more.map(\.more) == (running > 3 ? [running - 3] : []), "\(what): the count past three \(more)", sourceLocation: sourceLocation)
        if let m = more.first { #expect(lines.last == m, "\(what): the count comes last", sourceLocation: sourceLocation) }
        for (a, b) in zip(lines, lines.dropFirst()) {
            #expect(a.rect.maxY <= b.rect.minY + 0.01, "\(what): \(a.rect) over \(b.rect)", sourceLocation: sourceLocation)
        }
        let header = try #require(f.hits.first { $0.id == "work:w:1" }, "\(what): the group's header", sourceLocation: sourceLocation)
        #expect(running > 0 ? header.label.contains("\(running) running") : !header.label.contains("running"),
                "\(what): the header says \(header.label)", sourceLocation: sourceLocation)
        let onScreen = f.controller.rowsOnScreenForTesting().map(\.id)
        #expect(!onScreen.contains { launches.contains($0) }, "\(what): no call's own row under the folded group \(onScreen)",
                sourceLocation: sourceLocation)
        let buttons = f.hits.filter { h in h.id != "work:w:1" && lines.contains { $0.rect.intersects(h.rectPt) } }.map(\.id)
        #expect(buttons.isEmpty, "\(what): no button on the lines \(buttons)", sourceLocation: sourceLocation)
        let fold = try f.row("w:1")
        let answer = try f.row("a1")
        let textTop = try f.textTop("a1")
        for r in lines.map(\.rect) {
            #expect(Float(r.minY) >= fold.top - 0.01 && Float(r.maxY) <= fold.bottom + 0.01,
                    "\(what): \(r) inside the group \(fold.top)…\(fold.bottom)", sourceLocation: sourceLocation)
            #expect(Float(r.maxY) <= answer.top + 0.01 && Float(r.maxY) <= textTop,
                    "\(what): \(r) above the answer (row \(answer.top), text \(textTop))", sourceLocation: sourceLocation)
        }
        for p in f.controller.rowsOnScreenForTesting() {
            #expect(abs(p.height - p.freshHeight) < 0.5, "\(what): \(p.id) placed at \(p.height), measures \(p.freshHeight)",
                    sourceLocation: sourceLocation)
        }
    }

    /// One call still runs after its turn ended: its line under the header, inside the group, above the answer; also
    /// when the call became the only one running after another's task ended (the case drawn over the answer before:
    /// the group kept the height it had with two running).
    @Test(arguments: [false, true])
    func oneRunningCallUnderAnEndedGroup(touch: Bool) throws {
        let fresh = try Fixture(running: 1, touch: touch)
        try Self.expectLaidOut(fresh, running: 1, "one running from the start")

        let f = try Fixture(running: 2, touch: touch)
        try Self.expectLaidOut(f, running: 2, "two running")
        f.setRunning(1)
        try f.settle()
        try Self.expectLaidOut(f, running: 1, "two running, then one")
    }

    /// Four running: the first three calls' lines in order, each the one-call line, then "+1 more".
    @Test(arguments: [false, true])
    func fourRunningCalls(touch: Bool) throws {
        let f = try Fixture(running: 4, touch: touch)
        try Self.expectLaidOut(f, running: 4, "four running")
        let lines = f.liveLines()
        #expect(lines.count == 4, "three calls and the count: \(lines)")
        let one = try Fixture(running: 1, touch: touch).liveLines()
        for line in lines.dropLast() {
            #expect(line.rect.minX == one[0].rect.minX && line.rect.size == one[0].rect.size, "\(line.rect) drawn as the one-call line \(one[0].rect)")
        }
    }

    /// The tasks end one after another, 5 → 4 → 3 → 1 → 0: each time the ended call's line leaves, the lines below move
    /// up, the header's count and the lines agree, and the group's height is what it measures to.
    @Test(arguments: [false, true])
    func runningCallsEndInSteps(touch: Bool) throws {
        let f = try Fixture(running: 5, touch: touch)
        try Self.expectLaidOut(f, running: 5, "five running")
        var height = try f.row("w:1").bottom - f.row("w:1").top
        for n in [4, 3, 1, 0] {
            f.setRunning(n)
            try f.settle()
            try Self.expectLaidOut(f, running: n, "\(n) running")
            let h = try f.row("w:1").bottom - f.row("w:1").top
            #expect(h <= height + 0.01, "\(n) running: the group does not grow (\(height) → \(h))")
            height = h
        }
    }

    /// The last running call ends: its line leaves and the rows under the group move up by the line's height in one
    /// motion; in no frame between is the answer over what the group draws.
    @Test(arguments: [false, true])
    func theRunningCallEnds(touch: Bool) throws {
        let f = try Fixture(running: 1, touch: touch)
        let before = try f.row("a1").top
        let fold0 = try f.row("w:1")
        f.setRunning(0)
        var tops: [Float] = []
        for _ in 0..<40 {
            try f.frame()
            let answer = try f.row("a1")
            for r in f.liveLines().map(\.rect) {
                #expect(Float(r.maxY) <= answer.top + 0.01, "a frame draws the line \(r) under the answer at \(answer.top)")
            }
            tops.append(answer.top)
            f.step()
        }
        try f.settle()
        try Self.expectLaidOut(f, running: 0, "none running")
        let fold1 = try f.row("w:1")
        let after = try f.row("a1").top
        S.near(before - after, (fold0.bottom - fold0.top) - (fold1.bottom - fold1.top), "the answer moves by the group's change")
        #expect(before - after > 10, "the line's height leaves: \(before - after)")
        #expect(zip(tops, tops.dropFirst()).allSatisfy { $1 <= $0 + 0.01 }, "the answer only moves up: \(tops)")
    }

    /// Opened, the group lists its steps and draws no line under its header; folded again, the line is back and laid
    /// out.
    @Test(arguments: [false, true])
    func openedThenFolded(touch: Bool) throws {
        let f = try Fixture(running: 1, touch: touch)
        f.click("work:w:1")
        try f.settle()
        #expect(f.liveLines().isEmpty, "open: no line under the header")
        for p in f.controller.rowsOnScreenForTesting() {
            #expect(abs(p.height - p.freshHeight) < 0.5, "open: \(p.id) placed at \(p.height), measures \(p.freshHeight)")
        }
        f.click("work:w:1")
        try f.settle()
        try Self.expectLaidOut(f, running: 1, "folded again")
    }

    /// Pictures: one and four calls running under the ended group, the Mac and touch, light and dark.
    @Test(arguments: [true, false])
    func pictures(light: Bool) throws {
        let mode = light ? "light" : "dark"
        try Fixture(running: 1, light: light).settle(shot: "fold-one-running-mac-\(mode)")
        try Fixture(running: 4, light: light).settle(shot: "fold-four-running-mac-\(mode)")
        try Fixture(running: 1, touch: true, light: light).settle(shot: "fold-one-running-touch-\(mode)")
        try Fixture(running: 4, touch: true, light: light).settle(shot: "fold-four-running-touch-\(mode)")
    }
}
#endif
