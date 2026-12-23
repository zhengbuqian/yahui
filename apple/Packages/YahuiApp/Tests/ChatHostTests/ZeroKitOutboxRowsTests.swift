import AppState
import CoreGraphics
import Foundation
import Testing
@testable import ChatHost
#if os(macOS)
import AppKit
import DesignSystem
import ZeroKitCore
import ZeroKitMac
#endif

@Suite("Sent messages at the conversation's end", .serialized)
struct ZeroKitOutboxRowsTests {
    private func entry(_ id: String, _ kind: String = "prompt.submit", receipt: String, text: String? = "Rebuild the index",
                       queue: String? = nil, unseen: Bool = false, unconfirmed: String? = nil, typed: Bool = false,
                       overridable: Bool = false) -> OutboxEntryValue {
        OutboxEntryValue(commandId: id, kind: kind, text: text, receipt: receipt, reason: receipt == "refused" ? "agent_busy" : nil,
                         typed: typed, queue: queue, unseen: unseen, unconfirmed: unconfirmed, overridable: overridable)
    }

    private func bubbles(_ outbox: [OutboxEntryValue], queue: [ZeroKitQueuedMessage] = [], local: [ZeroKitOutboxRows.Local] = [],
                         recorded: Set<String> = [], seen: [String: ZeroKitOutboxRows.Seen] = [:]) -> [ZeroKitSentBubble] {
        ZeroKitOutboxRows.bubbles(outbox, queue: queue, local: local, recorded: recorded, seen: seen)
    }

    private static func userItem(_ id: String, _ pos: Int, _ text: String, delivery: String? = nil) -> String {
        let d = delivery.map { #","delivery":"\#($0)""# } ?? ""
        return #"{"id":"\#(id)","position":"\#(pos)","revision":"1","kind":"user_message"\#(d),"blocks":[{"type":"text","body":{"text":"\#(text)"}}]}"#
    }

    /// A time a few seconds ago, as the protocol writes it: the pictures' timers are short.
    static func secondsAgo(_ n: Double) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: Date().addingTimeInterval(-n))
    }

    private static func assistantItem(_ id: String, _ pos: Int, _ text: String) -> String {
        #"{"id":"\#(id)","position":"\#(pos)","revision":"1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"\#(text)"}}]}"#
    }

    @Test func eachStateIsAMarkOnOneBubble() {
        let outbox = [
            entry("pending", receipt: "pending"),
            entry("delivered", receipt: "delivered"),
            entry("shown", receipt: "delivered"),
            entry("queued", receipt: "delivered", queue: "queued"),
            entry("steer", receipt: "delivered", queue: "steer"),
            entry("unseen", receipt: "delivered", unseen: true),
            entry("unconfirmed", receipt: "delivered", unconfirmed: "source_lost"),
            entry("unknown", receipt: "unknown"),
            entry("typed", receipt: "unknown", typed: true),
            entry("refused", receipt: "refused", overridable: true),
            entry("stop", "agent.interrupt", receipt: "unknown", text: nil),
        ]
        let b = bubbles(outbox, recorded: ["shown", "unconfirmed"])
        // Only the delivered prompt the record shows goes; an unconfirmed one stays though its text is there.
        #expect(b.map(\.id) == ["pending", "delivered", "queued", "steer", "unseen", "unconfirmed", "unknown", "typed", "refused"].map { "sent:\($0)" })
        #expect(b.map(\.mark) == [.pending, .delivered, .queued, .steer, .unseen, .unconfirmed, .unknown, .typed, .refused])
        #expect(b.map(\.held) == [false, false, true, true, false, false, false, false, false])
        let words = b.map { $0.word(agentName: "Example") }
        #expect(words[0] == nil && words[1] == nil)
        #expect(Array(words[2...7]) == ["Queued", "Steering", "Not in the conversation", "Couldn't confirm delivery", "Result unknown",
                                        "Typed, not submitted · still in Example's input box"])
        #expect(words[8]?.hasPrefix("Not sent · ") == true)
        var caps = ZeroKitChatTimeline.CapabilitiesState()
        caps.available = ["agent.steer", "agent.edit_queued"]
        let acts = b.map { $0.actions(caps, boxEmpty: true).map(\.label) }
        #expect(acts == [[], [], ["Send now", "Edit"], [], ["Dismiss"], ["Retry", "Dismiss"], ["Check status", "Unblock"],
                         ["Open terminal", "Unblock"], ["Send anyway", "Edit", "Dismiss"]])
        // Edit of a refused one only while the box is empty.
        #expect(b[8].actions(caps, boxEmpty: false).map(\.label) == ["Send anyway", "Dismiss"])
        // A command that is not a prompt stays a row of its own.
        #expect(ZeroKitOutboxRows.rows(outbox).map(\.commandId) == ["stop"])
    }

    @Test func aLocalSendIsOneBubbleFromTheClickUntilTheRecordShowsIt() {
        let local = ZeroKitOutboxRows.Local(id: "sent:local-1", text: "Rebuild the index", attachments: ["notes.txt"],
                                            sentAt: "2026-01-02T03:04:05.000Z", whileWorking: false, earlier: ["old"])
        let old = entry("old", receipt: "unknown", text: "Earlier")
        // Before its entry is seen: pending, at the end.
        #expect(bubbles([old], local: [local]).map(\.id) == ["sent:old", "sent:local-1"])
        // Its entry seen (not in the outbox at the click): the same bubble, marked by the entry.
        let b = bubbles([old, entry("c1", receipt: "delivered")], local: [local])
        #expect(b.map(\.id) == ["sent:old", "sent:local-1"])
        #expect(b[1].mark == .delivered && b[1].attachments == ["notes.txt"] && b[1].sentAt == local.sentAt)
        // The record shows it: gone.
        #expect(bubbles([old, entry("c1", receipt: "delivered")], local: [local], recorded: ["c1"]).map(\.id) == ["sent:old"])
    }

    @Test func aMessageTheAgentTookFromItsQueueKeepsItsLineUntilTheRecordShowsIt() {
        let seen = ["c1": ZeroKitOutboxRows.Seen(at: nil, working: true, heldAs: "queued")]
        let b = bubbles([entry("c1", receipt: "delivered")], seen: seen)
        #expect(b.map(\.mark) == [.taken] && b[0].held)
        #expect(b[0].word(agentName: "Example") == "Queued" && b[0].actions(.init(), boxEmpty: true).isEmpty)
        #expect(bubbles([entry("c1", receipt: "delivered")], recorded: ["c1"], seen: seen).isEmpty)
    }

    @Test func aMessageTheAgentHoldsOfOtherOriginIsAHeldBubble() {
        let q = [ZeroKitQueuedMessage(id: "q1", text: "From elsewhere", delivery: "queued", commandId: nil),
                 ZeroKitQueuedMessage(id: "q2", text: "Rebuild the index", delivery: "queued", commandId: "c1")]
        let b = bubbles([entry("c1", receipt: "delivered", queue: "queued")], queue: q)
        #expect(b.map(\.id) == ["sent:c1", "sent:q:q1"])
        #expect(b.allSatisfy(\.held) && b.map(\.mark) == [.queued, .queued])
    }

    @Test func theRecordShowsASendByAUserMessageWithItsTextAfterItWasSeen() {
        let timeline = ZeroKitChatTimeline()
        timeline.apply(.apply(headerJSON: "{}", upserts: [
            Self.userItem("u1", 100, "Rebuild the index"),
            Self.assistantItem("a1", 200, "Done"),
            Self.userItem("u2", 300, "  Rebuild   the\\nindex "),
        ], removed: []))
        let entries = timeline.orderedEntries
        let key = ZeroKitChatTimeline.PositionKey.init
        let start: ZeroKitChatTimeline.PositionKey? = nil
        let delivered = [entry("d", receipt: "delivered")]
        #expect(ZeroKitOutboxRows.recorded(delivered, entries: entries, after: ["d": start]) == ["d": "u2"])
        #expect(ZeroKitOutboxRows.recorded(delivered, entries: entries, after: ["d": key("300")]).isEmpty)
        #expect(ZeroKitOutboxRows.recorded(delivered, entries: entries, after: [:]).isEmpty)
        #expect(ZeroKitOutboxRows.recorded([entry("q", receipt: "delivered", queue: "queued")], entries: entries, after: ["q": start]).isEmpty)
    }

    /// A message the agent holds is shown only by a message the record tags as taken while it worked, and each
    /// message shows one send: a second send of the same text stays.
    @Test func aHeldSendIsShownOnlyByATaggedMessageAndEachMessageShowsOneSend() {
        let timeline = ZeroKitChatTimeline()
        timeline.apply(.apply(headerJSON: "{}", upserts: [
            Self.assistantItem("a1", 100, "Working"),
            Self.userItem("u1", 200, "Rebuild the index", delivery: "queued"),
        ], removed: []))
        let start: ZeroKitChatTimeline.PositionKey? = nil
        let held = [entry("q1", receipt: "delivered", queue: "queued"), entry("q2", receipt: "delivered", queue: "queued")]
        #expect(ZeroKitOutboxRows.recorded(held, entries: timeline.orderedEntries, after: ["q1": start, "q2": start]) == ["q1": "u1"])
        let untagged = ZeroKitChatTimeline()
        untagged.apply(.apply(headerJSON: "{}", upserts: [Self.userItem("u1", 200, "Rebuild the index")], removed: []))
        #expect(ZeroKitOutboxRows.recorded(held, entries: untagged.orderedEntries, after: ["q1": start, "q2": start]).isEmpty)
        // Two delivered sends of one text and one message: one of them is shown.
        let two = [entry("d1", receipt: "delivered"), entry("d2", receipt: "delivered")]
        #expect(ZeroKitOutboxRows.recorded(two, entries: untagged.orderedEntries, after: ["d1": start, "d2": start]).count == 1)
    }

    #if os(macOS)
    // MARK: - The controller

    static let agentHeader = #""conversation":{"agent":{"name":"Example"}},"capabilities":{"available":["prompt.submit","agent.steer","agent.edit_queued"],"unavailable":{}},"info":{"title":"Outbox"}"#

    static func header(working: Bool, since: String = secondsAgo(4), queue: String = "[]") -> String {
        "{\(agentHeader),\"live\":{\"activity\":{\"state\":\"\(working ? "working" : "idle")\",\"since\":\"\(since)\"},\"queue\":\(queue)}}"
    }

    @MainActor
    final class Harness {
        let c = ZeroKitChatController(machineId: "m1", paneId: "p1", model: nil)
        let canvas: ZeroKitCanvasView
        let viewport: CGSize
        var now: CFTimeInterval = 1000

        init(width: CGFloat = 720, light: Bool = true, working: Bool = false) throws {
            viewport = CGSize(width: width, height: 480)
            c.theme = Theme.system(for: light ? .light : .dark)
            let upserts = (0..<8).map { assistantItem("a\($0)", ($0 + 1) * 100, "Answer \($0): the index was rebuilt and every shard checked.") }
            c.applyPush(.apply(headerJSON: ZeroKitOutboxRowsTests.header(working: working), upserts: upserts, removed: []))
            canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: viewport))
            canvas.isLightMode = light
            canvas.controller = c
            c.canvasView = canvas
            canvas.layoutSubtreeIfNeeded()
            c.snapToLatest()
        }

        /// One frame, then (settle) the motion to its end; the hit ids.
        @discardableResult
        func draw(settle: Bool = true, shot: String? = nil) throws -> Set<String> {
            var snap = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
            if settle {
                for _ in 0..<90 { _ = c.step(dt: 1.0 / 60.0, viewportPt: viewport, now: now); now += 1.0 / 60.0 }
                snap = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
            }
            if let shot { save(snap.image, shot) }
            return Set(snap.scene.hitRegions.map(\.id))
        }

        func push(_ headerJSON: String, _ upserts: [String] = []) { c.applyPush(.apply(headerJSON: headerJSON, upserts: upserts, removed: [])) }

        /// The rows from the first bubble or working line on: (id, top from the content's end, height, alpha).
        var tail: [(id: String, fromEnd: Float, height: Float, alpha: Float)] {
            let probes = c.rowsOnScreenForTesting()
            let end = (probes.last.map { $0.screenTop + $0.height }) ?? 0
            return probes.suffix(3).map { ($0.id, end - $0.screenTop, $0.height, $0.alpha) }
        }

        /// Row `id`'s frame: (top from the content's end, height, alpha).
        func frame(_ id: String) -> (fromEnd: Float, height: Float, alpha: Float)? {
            let probes = c.rowsOnScreenForTesting()
            let end = (probes.last.map { $0.screenTop + $0.height }) ?? 0
            return probes.first { $0.id == id }.map { (end - $0.screenTop, $0.height, $0.alpha) }
        }

        var workingLine: (label: String, since: String?)? {
            for r in c.cachedRows { if case .workingStatus(let l, _, let s) = r.entry.kind { return (l, s) } }
            return nil
        }

        private func save(_ image: CGImage, _ name: String) {
            guard let dir = ProcessInfo.processInfo.environment["YAHUI_SEND_SHOTS_DIR"], !dir.isEmpty,
                  let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            let light = c.theme.appearance == .light
            ctx.setFillColor(light ? CGColor(red: 1, green: 1, blue: 1, alpha: 1) : CGColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard let flat = ctx.makeImage(), let png = ZeroKitRichBlockRasterizer.encodePNG(flat) else { return }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    /// The ordinary send: click → pending → delivered → working → the record shows it. The bubble and the working
    /// line under it come in the same frame, at the click; through all five the bubble and the line keep their frames
    /// and their rows, the line timed from the send; only the bubble's strength and the line's words change.
    @MainActor
    @Test func theOrdinarySendChangesOnlyTheMarkAndTheWorkingLinesWords() throws {
        for (light, width) in [(true, CGFloat(720)), (false, CGFloat(380))] {
            let h = try Harness(width: width, light: light)
            let tag = "\(light ? "light" : "dark")-\(Int(width))"
            try h.draw()
            let before = h.c.cachedRows.map(\.id)
            let sid = h.c.beginSend("Rebuild the index", attachments: [])
            // The click: the bubble and its working line, in one frame.
            try h.draw(settle: false)
            #expect(h.c.cachedRows.map(\.id) == before + [sid, "working"])
            #expect(h.tail.suffix(2).map(\.id) == [sid, "working"] && h.tail[h.tail.count - 2].alpha < 0.7)
            #expect(h.workingLine?.label == "Waiting for Example…")
            let sentAt = try #require(h.c.timeline.sent.first?.sentAt)
            #expect(h.workingLine?.since == sentAt)
            try h.draw(shot: "ordinary-1-click-\(tag)")
            let bubble = try #require(h.frame(sid)), line = try #require(h.frame("working"))
            func same(_ step: String, recorded: String? = nil) throws {
                let b = try #require(h.frame(recorded ?? sid), "\(step)"), w = try #require(h.frame("working"), "\(step)")
                #expect(b.fromEnd == bubble.fromEnd && b.height == bubble.height, "\(step): the bubble's frame")
                #expect(w.fromEnd == line.fromEnd && w.height == line.height, "\(step): the working line's frame")
                #expect(h.c.cachedRows.map(\.id) == before + [recorded ?? sid, "working"], "\(step): the rows")
            }
            h.c.applyPush(.outbox([entry("c1", receipt: "pending")]))
            try h.draw(shot: "ordinary-2-pending-\(tag)")
            try same("pending")
            h.c.endSend(sid, receipt: SendReceipt(receipt: "delivered", commandId: "c1"), withdraw: true)
            h.c.applyPush(.outbox([entry("c1", receipt: "delivered")]))
            try h.draw(shot: "ordinary-3-delivered-\(tag)")
            try same("delivered")
            #expect((h.frame(sid)?.alpha ?? 0) > 0.99)
            h.push(Self.header(working: true, since: Self.secondsAgo(0)))
            try h.draw(shot: "ordinary-4-working-\(tag)")
            try same("working")
            #expect(h.workingLine?.label == "Waiting for Example…")
            // Timed from the send or later, never from an earlier turn.
            #expect((h.workingLine?.since).map { $0 >= sentAt } == true)
            // The record shows it: the recorded message takes the bubble's frame in the same frame, at full strength.
            h.push(Self.header(working: true, since: Self.secondsAgo(0)), [Self.userItem("u-new", 5000, "Rebuild the index")])
            try h.draw(settle: false)
            #expect((h.frame("u-new")?.alpha ?? 0) > 0.99)
            try same("recorded, first frame", recorded: "u-new")
            try h.draw(shot: "ordinary-5-recorded-\(tag)")
            try same("recorded", recorded: "u-new")
        }
    }

    /// The events after a send to an idle agent is delivered, in the orders the hub may send them: the record shows
    /// the message (`record`), the live state says working (`working`), the outbox lets the entry go (`leaves`). The
    /// record's message may begin a new turn (`newTurn`) or carry no turn.
    struct Arrival: CustomStringConvertible, Sendable {
        var events: [String]
        var newTurn: Bool
        var description: String { events.joined(separator: "→") + (newTurn ? " (new turn)" : "") }
        static let all: [Arrival] = [
            ["record", "working", "leaves"], ["record", "leaves", "working"], ["working", "record", "leaves"],
            ["working", "leaves", "record"], ["leaves", "record", "working"], ["leaves", "working", "record"],
        ].flatMap { e in [Arrival(events: e, newTurn: false), Arrival(events: e, newTurn: true)] }
    }

    /// The header of the conversation as the steps left it: working or not, and the record's new turn once it is there.
    static func header(working: Bool, turn: Bool) -> String {
        let h = header(working: working, since: secondsAgo(0))
        guard turn else { return h }
        let t = #""turns":[{"id":"t9","revision":"1","state":"active","started_at":"\#(secondsAgo(0))"}],"#
        return h.replacingOccurrences(of: #""info":"#, with: t + #""info":"#)
    }

    static func recordedItem(turn: Bool) -> String {
        let item = userItem("u-new", 5000, "Rebuild the index")
        return turn ? item.replacingOccurrences(of: #""kind":"user_message""#, with: #""turn_id":"t9","kind":"user_message""#) : item
    }

    /// Whatever order the record, the live state and the outbox arrive in, the bubble (then the record's message in
    /// its place) and the working line under it are on screen in every step, in the frames they had after the
    /// click, at full strength in the first frame drawn after each event: no new-row fade, no gap, no second copy.
    @MainActor
    @Test(arguments: Arrival.all)
    func aDeliveredSendKeepsItsBubbleAndLineInEveryOrderOfArrival(_ arrival: Arrival) throws {
        let h = try Harness()
        try h.draw()
        let before = h.c.cachedRows.map(\.id)
        let sid = h.c.beginSend("Rebuild the index", attachments: [])
        h.c.applyPush(.outbox([entry("c1", receipt: "pending")]))
        h.c.endSend(sid, receipt: SendReceipt(receipt: "delivered", commandId: "c1"), withdraw: true)
        h.c.applyPush(.outbox([entry("c1", receipt: "delivered")]))
        try h.draw()
        let bubble = try #require(h.frame(sid)), line = try #require(h.frame("working"))
        #expect(bubble.alpha > 0.99 && line.alpha > 0.99)
        var working = false, recorded = false
        for event in arrival.events {
            switch event {
            case "record": recorded = true; h.push(Self.header(working: working, turn: arrival.newTurn), [Self.recordedItem(turn: arrival.newTurn)])
            case "working": working = true; h.push(Self.header(working: true, turn: recorded && arrival.newTurn))
            default: h.c.applyPush(.outbox([]))
            }
            let message = recorded ? "u-new" : sid
            for settle in [false, true] {
                try h.draw(settle: settle)
                let step = "\(arrival) after \(event)\(settle ? ", settled" : ", first frame")"
                let b = try #require(h.frame(message), "\(step): the message is on screen")
                let w = try #require(h.frame("working"), "\(step): the working line is on screen")
                #expect(b.fromEnd == bubble.fromEnd && b.height == bubble.height, "\(step): the message's frame")
                #expect(w.fromEnd == line.fromEnd && w.height == line.height, "\(step): the working line's frame")
                #expect(b.alpha > 0.99 && w.alpha > 0.99, "\(step): opacity \(b.alpha), \(w.alpha)")
                #expect(h.c.cachedRows.map(\.id) == before + [message, "working"], "\(step): the rows")
            }
        }
    }

    /// The record may show the message while its receipt still says on its way: the record's message takes the
    /// dim bubble's place at once (never both), and the line stays through the receipt, the work and the entry
    /// leaving.
    @MainActor
    @Test func theRecordShowingASendBeforeItsReceiptTakesTheBubblesPlace() throws {
        let h = try Harness()
        try h.draw()
        let before = h.c.cachedRows.map(\.id)
        let sid = h.c.beginSend("Rebuild the index", attachments: [])
        h.c.applyPush(.outbox([entry("c1", receipt: "pending")]))
        try h.draw()
        let bubble = try #require(h.frame(sid)), line = try #require(h.frame("working"))
        let steps: [(String, () -> Void)] = [
            ("record", { h.push(Self.header(working: false, turn: true), [Self.recordedItem(turn: true)]) }),
            ("receipt", {
                h.c.endSend(sid, receipt: SendReceipt(receipt: "delivered", commandId: "c1"), withdraw: true)
                h.c.applyPush(.outbox([entry("c1", receipt: "delivered")]))
            }),
            ("working", { h.push(Self.header(working: true, turn: true)) }),
            ("leaves", { h.c.applyPush(.outbox([])) }),
        ]
        for (name, apply) in steps {
            apply()
            for settle in [false, true] {
                try h.draw(settle: settle)
                let b = try #require(h.frame("u-new"), "\(name)"), w = try #require(h.frame("working"), "\(name)")
                #expect(b.fromEnd == bubble.fromEnd && b.height == bubble.height && b.alpha > 0.99, "\(name): \(b.alpha)")
                #expect(w.fromEnd == line.fromEnd && w.alpha > 0.99, "\(name)")
                #expect(h.c.cachedRows.map(\.id) == before + ["u-new", "working"], "\(name)")
            }
        }
    }

    /// The line carried on after the record's message took the bubble's place is bounded by the send's life: it
    /// goes when the message's turn ends, or when the agent shows no work for `lineWait` after the send; a bubble
    /// whose entry left waits at most `handOverWait` for the record.
    @MainActor
    @Test func theCarriedLineAndAHandedOverBubbleAreBounded() throws {
        for ending in ["turn ended", "no work"] {
            let h = try Harness()
            _ = h.c.beginSend("Rebuild the index", attachments: [])
            h.c.applyPush(.outbox([entry("c1", receipt: "delivered")]))
            try h.draw()
            h.push(Self.header(working: false, turn: true), [Self.recordedItem(turn: true)])
            try h.draw()
            #expect(h.workingLine != nil, "\(ending): carried")
            if ending == "turn ended" {
                h.push(Self.header(working: false, turn: true).replacingOccurrences(of: #""state":"active""#, with: #""state":"completed""#))
            } else {
                h.c.clock = { Date().addingTimeInterval(ZeroKitChatController.lineWait + 1) }
                h.push(Self.header(working: false, turn: true))
            }
            try h.draw()
            #expect(h.workingLine == nil, "\(ending): gone")
        }
        let h = try Harness()
        let sid = h.c.beginSend("Rebuild the index", attachments: [])
        h.c.applyPush(.outbox([entry("c1", receipt: "delivered")]))
        try h.draw()
        h.c.applyPush(.outbox([]))
        try h.draw()
        #expect(h.frame(sid) != nil, "waits for the record")
        h.c.clock = { Date().addingTimeInterval(ZeroKitChatController.handOverWait + 1) }
        h.push(Self.header(working: false))
        try h.draw()
        #expect(h.frame(sid) == nil && h.workingLine == nil, "gone after the wait")
    }

    /// Sent while the agent works, the bubble has its mark line from the click: the Queued tag's arrival, or the
    /// agent taking it at once, moves nothing.
    @MainActor
    @Test func aSendToAWorkingAgentHasItsMarkLineFromTheClick() throws {
        for taken in [false, true] {
            let h = try Harness(working: true)
            try h.draw()
            let sid = h.c.beginSend("Then rebuild the docs", attachments: [])
            try h.draw(shot: taken ? nil : "held-click")
            let click = try #require(h.frame(sid)), line = try #require(h.frame("working"))
            h.c.applyPush(.outbox([entry("c1", receipt: "pending", text: "Then rebuild the docs")]))
            try h.draw()
            h.c.endSend(sid, receipt: SendReceipt(receipt: "delivered", commandId: "c1"), withdraw: true)
            h.c.applyPush(.outbox([entry("c1", receipt: "delivered", text: "Then rebuild the docs", queue: taken ? nil : "queued")]))
            try h.draw(shot: taken ? nil : "held-tagged")
            let b = try #require(h.frame(sid)), w = try #require(h.frame("working"))
            #expect(b.height == click.height && b.fromEnd == click.fromEnd, "taken \(taken): the bubble's frame")
            #expect(w.fromEnd == line.fromEnd, "taken \(taken): the line above it stays")
        }
    }

    /// Sent to a working agent → held → the record shows it as the message the agent took (tagged Queued) while the
    /// outbox still says held → the agent takes it (the outbox lets it go). The working line stands before it
    /// throughout, and the bubble's frame never changes; the agent's answer is then drawn under it.
    @MainActor
    @Test func aHeldMessageKeepsItsFrameWhenTheRecordTakesIt() throws {
        let h = try Harness(working: true)
        let sid = h.c.beginSend("Then rebuild the docs", attachments: [])
        try h.draw()
        #expect(h.c.cachedRows.suffix(2).map(\.id) == ["working", sid])
        h.c.applyPush(.outbox([entry("c1", receipt: "delivered", text: "Then rebuild the docs", queue: "queued")]))
        let hits = try h.draw(shot: "queued-one")
        #expect(hits.contains("outbox-steer:c1") && hits.contains("outbox-edit:c1"))
        #expect(h.c.cachedRows.suffix(2).map(\.id) == ["working", sid])
        let held = try #require(h.frame(sid)), line = try #require(h.frame("working"))
        // The record shows it, tagged: it takes the bubble's frame, after the working line, in the same frame.
        h.push(Self.header(working: true), [Self.userItem("u-new", 5000, "Then rebuild the docs", delivery: "queued")])
        try h.draw(settle: false)
        #expect(h.c.cachedRows.suffix(2).map(\.id) == ["working", "u-new"])
        #expect(!h.c.cachedRows.contains { $0.id == sid })
        for step in ["recorded", "taken", "gone"] {
            if step == "taken" { h.c.applyPush(.outbox([entry("c1", receipt: "delivered", text: "Then rebuild the docs")])) }
            if step == "gone" { h.c.applyPush(.outbox([])) }
            try h.draw(shot: step == "recorded" ? "queued-recorded" : nil)
            let r = try #require(h.frame("u-new"), "\(step)")
            #expect(r.fromEnd == held.fromEnd && r.height == held.height && r.alpha > 0.99, "\(step)")
            #expect(h.frame("working")?.fromEnd == line.fromEnd && h.c.cachedRows.suffix(2).map(\.id) == ["working", "u-new"], "\(step)")
        }
        // The agent answers it: the answer is under it.
        h.push(Self.header(working: true), [Self.assistantItem("a-new", 5100, "Rebuilding the docs.")])
        try h.draw()
        #expect(h.c.cachedRows.suffix(2).map(\.id) == ["u-new", "a-new"])
    }

    /// Taken by the agent before the record shows it: the bubble keeps its line and frame, and the record's message
    /// takes them, still after the working line.
    @MainActor
    @Test func aMessageTakenBeforeTheRecordShowsItKeepsItsFrame() throws {
        let h = try Harness(working: true)
        let sid = h.c.beginSend("Then rebuild the docs", attachments: [])
        h.c.applyPush(.outbox([entry("c1", receipt: "delivered", text: "Then rebuild the docs", queue: "queued")]))
        try h.draw()
        let queued = try #require(h.frame(sid))
        h.c.applyPush(.outbox([entry("c1", receipt: "delivered", text: "Then rebuild the docs")]))
        try h.draw()
        #expect(h.c.cachedRows.last?.sent?.mark == .taken)
        #expect(h.frame(sid)?.fromEnd == queued.fromEnd && h.frame(sid)?.height == queued.height)
        h.push(Self.header(working: true), [Self.userItem("u-new", 5000, "Then rebuild the docs", delivery: "queued")])
        try h.draw(settle: false)
        #expect(h.c.cachedRows.suffix(2).map(\.id) == ["working", "u-new"])
        #expect(h.frame("u-new")?.fromEnd == queued.fromEnd && h.frame("u-new")?.height == queued.height)
    }

    /// A tagged message that begins a turn of its own is that turn's prompt: the working line is under it.
    @MainActor
    @Test func aTaggedMessageThatBeginsItsTurnHasTheWorkingLineUnderIt() throws {
        let h = try Harness(working: true)
        let turn = #""turns":[{"id":"t9","revision":"1","state":"active","started_at":"\#(Self.secondsAgo(1))"}],"#
        let header = Self.header(working: true).replacingOccurrences(of: #""info":"#, with: turn + #""info":"#)
        let item = Self.userItem("u-new", 5000, "Then rebuild the docs", delivery: "queued")
            .replacingOccurrences(of: #""kind":"user_message""#, with: #""turn_id":"t9","kind":"user_message""#)
        h.push(header, [item])
        try h.draw()
        #expect(h.c.cachedRows.suffix(2).map(\.id) == ["u-new", "working"])
    }

    /// The Mac's box and the touch box send through `ZeroKitPromptSend`: the bubble and the chips leave the box at
    /// the click; a refusal gives both back into an empty box, or keeps the bubble marked Not sent.
    @MainActor
    @Test func aBoxsSendIsItsBubbleFromTheClickAndARefusalGivesItBack() async throws {
        for boxEmpty in [true, false] {
            let h = try Harness()
            try h.draw()
            let before = h.c.cachedRows.map(\.id)
            let s = RecordingComposerSession()
            s.policy = AttachmentPolicy(maxBytes: 1024, maxCount: 3)
            let files = ZeroKitAttachmentManager()
            files.sync(draftKey: "machine-a/conv-\(UUID().uuidString)")
            files.addBytes(name: "notes.txt", mime: "text/plain", data: Data(count: 8), session: s)
            try #require(s.uploads["notes.txt"]).ready("att-1")
            for _ in 0..<400 where files.chips.first?.state != "ready" { try? await Task.sleep(for: .milliseconds(5)) }
            s.sendReceipt = SendReceipt(receipt: "refused", reason: "agent_busy", commandId: "c1", overridable: true)
            let sent = try #require(ZeroKitPromptSend.begin("Rebuild the index", files: files, bubbles: h.c))
            // The click: the bubble with its attachment at the end, the chips out of the box.
            try h.draw(settle: false)
            let bubble = h.c.cachedRows.last { $0.sent != nil }?.sent
            #expect(bubble?.mark == .pending && bubble?.attachments == ["notes.txt"])
            #expect(h.c.cachedRows.last?.id == "working", "its working line with it")
            #expect(files.chips.isEmpty)
            h.c.applyPush(.outbox([entry("c1", receipt: "refused", overridable: true)]))
            h.c.composerHasText = !boxEmpty
            let (r, giveBack) = await sent.finish(session: s, force: false, files: files, machineId: "m1", boxEmpty: { boxEmpty })
            #expect(r.receipt == "refused" && giveBack == boxEmpty)
            let hits = try h.draw(shot: boxEmpty ? nil : "not-sent-attachment")
            if boxEmpty {
                #expect(h.c.cachedRows.map(\.id) == before)
                #expect(files.chips.map(\.name) == ["notes.txt"] && files.chips.first?.state == "ready")
                #expect(s.calls == ["send:Rebuild the index:false", "dismiss:c1"])
                #expect(ZeroKitPromptSend.givenBack("Rebuild the index", into: " ") == "Rebuild the index")
            } else {
                #expect(h.c.cachedRows.last?.sent?.mark == .refused)
                #expect(hits.contains("outbox-anyway:c1") && hits.contains("outbox-dismiss:c1") && !hits.contains("outbox-edit:c1"))
                #expect(files.chips.isEmpty, "nothing overwritten: the chips stay with the bubble")
                #expect(s.calls == ["send:Rebuild the index:false"])
            }
        }
    }

    @MainActor
    @Test func theChipsStayAsTheyAreWhileTheReceiptIsPending() {
        var caps = ZeroKitChatTimeline.CapabilitiesState()
        caps.unavailable = ["prompt.submit": "input_busy", "setting.set": "input_busy"]
        let gate = ZeroKitSend.chips(ComposerState(mode: "send", canSend: false, sendReason: "input_busy"), caps)
        #expect(gate.canSet && gate.canType)
        caps.unavailable = ["prompt.submit": "agent_busy", "setting.set": "agent_busy"]
        let off = ZeroKitSend.chips(ComposerState(mode: "send", canSend: false, sendReason: "agent_busy"), caps)
        #expect(!off.canSet && !off.canType)
    }

    @MainActor
    @Test func aMessageWaitingForTheSignInIsTheSameBubbleWithItsWordsAndActions() throws {
        for (light, width) in [(true, CGFloat(720)), (false, CGFloat(380))] {
            let h = try Harness(width: width, light: light)
            h.c.heldMessages = [ZeroKitHeldMessage(id: "h1", text: "Rebuild the index", state: nil, launchId: "", until: .signIn)]
            h.c.requestRender()
            let hits = try h.draw(shot: "waiting-signin-\(light ? "light" : "dark")-\(Int(width))")
            let last = try #require(h.c.cachedRows.last)
            #expect(last.sent?.mark == .waiting && last.sent?.word(agentName: "Example") == "Held until sign-in")
            #expect(hits.isSuperset(of: ["held-edit:h1", "held-dismiss:h1"]))
            #expect(h.c.sessionFooterHeight(widthPt: Float(width)) == 0)
        }
    }

    /// On a narrow column a long mark puts its actions under its words: the agent's name is never cut.
    @MainActor
    @Test func aLongMarkWrapsItsActionsOnANarrowColumn() throws {
        var heights: [Float] = []
        for width in [CGFloat(720), CGFloat(380)] {
            let h = try Harness(width: width)
            h.c.applyPush(.outbox([entry("c1", receipt: "unknown", typed: true)]))
            try h.draw(shot: "typed-\(Int(width))")
            heights.append(h.tail.last!.height)
        }
        #expect(heights[1] - heights[0] == 18)
    }

    @MainActor
    @Test func sentToAnIdleAgentThatHoldsItTheWorkingLineMovesAboveIt() throws {
        let h = try Harness()
        let sid = h.c.beginSend("Rebuild the index", attachments: [])
        h.c.applyPush(.outbox([entry("c1", receipt: "delivered")]))
        h.push(Self.header(working: true))
        try h.draw(shot: "working-under-bubble")
        #expect(h.c.cachedRows.suffix(2).map(\.id) == [sid, "working"])
        h.c.applyPush(.outbox([entry("c1", receipt: "delivered", queue: "queued")]))
        let hits = try h.draw(shot: "working-above-bubble")
        #expect(h.c.cachedRows.suffix(2).map(\.id) == ["working", sid])
        #expect(hits.contains("outbox-steer:c1"))
    }

    @MainActor
    @Test func refusedWithAnEmptyBoxTheBubbleIsWithdrawn() throws {
        let h = try Harness()
        try h.draw()
        let before = h.c.cachedRows.map(\.id)
        let sid = h.c.beginSend("Rebuild the index", attachments: [])
        h.c.applyPush(.outbox([entry("c1", receipt: "pending")]))
        try h.draw()
        h.c.applyPush(.outbox([entry("c1", receipt: "refused", overridable: true)]))
        h.c.endSend(sid, receipt: SendReceipt(receipt: "refused", reason: "agent_busy", commandId: "c1", overridable: true), withdraw: true)
        try h.draw()
        #expect(h.c.cachedRows.map(\.id) == before)
    }

    @MainActor
    @Test func refusedWithTextInTheBoxTheBubbleStaysMarkedNotSent() throws {
        let h = try Harness()
        let sid = h.c.beginSend("Rebuild the index", attachments: [])
        h.c.composerHasText = true
        h.c.applyPush(.outbox([entry("c1", receipt: "refused", overridable: true)]))
        h.c.endSend(sid, receipt: SendReceipt(receipt: "refused", reason: "agent_busy", commandId: "c1", overridable: true), withdraw: false)
        var hits = try h.draw(shot: "not-sent-text-in-box")
        #expect(h.c.cachedRows.last?.id == sid && h.c.cachedRows.last?.sent?.mark == .refused)
        #expect(hits.contains("outbox-anyway:c1") && hits.contains("outbox-dismiss:c1") && !hits.contains("outbox-edit:c1"))
        h.c.composerHasText = false
        h.c.requestRender()
        hits = try h.draw()
        #expect(hits.contains("outbox-edit:c1"))
    }

    /// Pictures of the other marks (written when YAHUI_SEND_SHOTS_DIR is set): each state's actions are drawn.
    @MainActor
    @Test func theOtherMarksDrawTheirActions() throws {
        let long = (1...24).map { "Line \($0) of a long held message" }.joined(separator: "\\n")
        let queue = #"[{"id":"q1","text":"From elsewhere","delivery":"queued"},{"id":"q2","text":"\#(long)","delivery":"queued"}]"#
        for (light, width) in [(true, CGFloat(720)), (false, CGFloat(380))] {
            let tag = "\(light ? "light" : "dark")-\(Int(width))"
            let three = try Harness(width: width, light: light, working: true)
            three.push(Self.header(working: true, queue: queue))
            three.c.applyPush(.outbox([entry("c1", receipt: "delivered", text: "Then rebuild the docs", queue: "queued")]))
            let qh = try three.draw(shot: "queued-three-\(tag)")
            #expect(qh.contains("agentq-steer:q1") && qh.contains("agentq-edit:q2") && qh.contains("outbox-steer:c1"))
            for (name, e, hit) in [("unconfirmed", entry("c1", receipt: "delivered", unconfirmed: "source_lost"), "outbox-retry:c1"),
                                   ("unknown", entry("c1", receipt: "unknown"), "outbox-check:c1"),
                                   ("typed", entry("c1", receipt: "unknown", typed: true), "outbox-terminal:c1"),
                                   ("unseen", entry("c1", receipt: "delivered", unseen: true), "outbox-dismiss:c1")] {
                let h = try Harness(width: width, light: light)
                h.c.applyPush(.outbox([e]))
                #expect(try h.draw(shot: "\(name)-\(tag)").contains(hit))
            }
        }
    }
    #endif
}
