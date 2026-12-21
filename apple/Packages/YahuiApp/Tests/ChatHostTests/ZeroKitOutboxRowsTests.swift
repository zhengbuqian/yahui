import AppState
import CoreGraphics
import Foundation
import Testing
@testable import ChatHost
#if os(macOS)
import AppKit
import ZeroKitMac
#endif

@Suite("Outbox rows at the transcript's end", .serialized)
struct ZeroKitOutboxRowsTests {
    private func entry(_ id: String, _ kind: String = "prompt.submit", receipt: String, text: String? = "Rebuild the index",
                       queue: String? = nil, unseen: Bool = false, unconfirmed: String? = nil) -> OutboxEntryValue {
        OutboxEntryValue(commandId: id, kind: kind, text: text, receipt: receipt, queue: queue, unseen: unseen, unconfirmed: unconfirmed)
    }

    private func ids(_ outbox: [OutboxEntryValue], own: ZeroKitOutboxRows.Own? = nil, recorded: Set<String> = []) -> [String] {
        ZeroKitOutboxRows.rows(outbox, own: own, recorded: recorded).map(\.commandId)
    }

    private static func userItem(_ id: String, _ pos: Int, _ text: String) -> String {
        #"{"id":"\#(id)","position":"\#(pos)","revision":"1","kind":"user_message","blocks":[{"type":"text","body":{"text":"\#(text)"}}]}"#
    }

    private static func assistantItem(_ id: String, _ pos: Int, _ text: String) -> String {
        #"{"id":"\#(id)","position":"\#(pos)","revision":"1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"\#(text)"}}]}"#
    }

    @Test func aPromptIsDrawnUntilTheRecordShowsItDelivered() {
        let outbox = [
            entry("pending", receipt: "pending"),
            entry("delivered", receipt: "delivered"),
            entry("shown", receipt: "delivered"),
            entry("unconfirmed", receipt: "delivered", unconfirmed: "source_lost"),
            entry("unknown", receipt: "unknown"),
            entry("refused", receipt: "refused"),
            entry("unseen", receipt: "delivered", unseen: true),
        ]
        // Only the delivered, confirmed one the record shows goes; an unconfirmed one stays though its text is there.
        #expect(ids(outbox, recorded: ["shown", "unconfirmed"]) == ["pending", "delivered", "unconfirmed", "unknown", "refused", "unseen"])
    }

    @Test func aPromptTheAgentHoldsStaysWhateverTheRecordShows() {
        let outbox = [entry("queued", receipt: "delivered", queue: "queued"), entry("steer", receipt: "delivered", queue: "steer")]
        #expect(ids(outbox, recorded: ["queued", "steer"]) == ["queued", "steer"])
    }

    @Test func anotherCommandIsDrawnOnlyWhileItsResultIsUnknownUnconfirmedOrRefused() {
        let outbox = [
            entry("stop-pending", "agent.interrupt", receipt: "pending", text: nil),
            entry("stop-delivered", "agent.interrupt", receipt: "delivered", text: nil),
            entry("stop-unknown", "agent.interrupt", receipt: "unknown", text: nil),
            entry("steer-unconfirmed", "agent.steer", receipt: "delivered", text: nil, unconfirmed: "limit_passed"),
            entry("edit-refused", "agent.edit_queued", receipt: "refused"),
            entry("answer-delivered", "request.answer", receipt: "delivered", text: nil),
            entry("answer-refused", "request.answer", receipt: "refused", text: nil),
            entry("setting-pending", "setting.set", receipt: "pending", text: nil),
            entry("verify-refused", "agent.verify_session", receipt: "refused", text: nil),
            entry("verify-unknown", "agent.verify_session", receipt: "unknown", text: nil),
        ]
        #expect(ids(outbox) == ["stop-unknown", "steer-unconfirmed", "edit-refused", "answer-refused", "verify-unknown"])
    }

    @Test func theComposersOwnSendIsDrawnInTheComposerOnly() {
        let outbox = [
            entry("earlier", receipt: "unknown"),
            entry("own", receipt: "pending"),
            entry("stop", "agent.interrupt", receipt: "unknown", text: nil),
        ]
        // Named by its command: that entry only, whatever its state.
        #expect(ids(outbox, own: .command("own")) == ["earlier", "stop"])
        #expect(ids([entry("own", receipt: "unknown")], own: .command("own")).isEmpty)
        #expect(ids([entry("own", receipt: "delivered", unconfirmed: "source_lost")], own: .command("own")).isEmpty)
        // Before the receipt names it: a prompt not in the outbox when it was sent.
        #expect(ids(outbox, own: .before(["earlier"])) == ["earlier", "stop"])
        // No own send (the Mac's composer view sends without the model): everything by its state.
        #expect(ids(outbox, own: nil) == ["earlier", "own", "stop"])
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
        let start: ZeroKitChatTimeline.PositionKey? = nil   // the record was empty when the send was seen
        let delivered = [entry("d", receipt: "delivered")]
        // White space run together; only user messages after the mark count.
        #expect(ZeroKitOutboxRows.recorded(delivered, entries: entries, after: ["d": start]) == ["d"])
        #expect(ZeroKitOutboxRows.recorded(delivered, entries: entries, after: ["d": key("200")]) == ["d"])
        #expect(ZeroKitOutboxRows.recorded(delivered, entries: entries, after: ["d": key("300")]).isEmpty)
        #expect(ZeroKitOutboxRows.recorded([entry("d", receipt: "delivered", text: "Other text")], entries: entries, after: ["d": start]).isEmpty)
        // Not marked yet, not delivered, unconfirmed, held, or without text: never matched.
        #expect(ZeroKitOutboxRows.recorded(delivered, entries: entries, after: [:]).isEmpty)
        let others = [
            entry("p", receipt: "pending"),
            entry("u", receipt: "delivered", unconfirmed: "source_lost"),
            entry("q", receipt: "delivered", queue: "queued"),
            entry("n", receipt: "delivered", text: nil),
        ]
        let marks: [String: ZeroKitChatTimeline.PositionKey?] = ["p": start, "u": start, "q": start, "n": start]
        #expect(ZeroKitOutboxRows.recorded(others, entries: entries, after: marks).isEmpty)
    }

    #if os(macOS)
    // MARK: - The controller

    private static let header = #"{"capabilities":{"available":["prompt.submit","agent.steer","agent.edit_queued"],"unavailable":{}},"info":{"title":"Outbox"}}"#

    @MainActor
    private static func controller() -> ZeroKitChatController {
        let c = ZeroKitChatController(machineId: "m1", paneId: "p1", model: nil)
        let upserts = (0..<18).map { assistantItem("a\($0)", ($0 + 1) * 100, "Message line \($0) with enough height for the content to scroll.") }
        c.applyPush(.apply(headerJSON: header, upserts: upserts, removed: []))
        return c
    }

    /// The content's scroll range and the hit regions, drawn at the bottom.
    @MainActor
    private static func draw(_ c: ZeroKitChatController) throws -> (maxOffset: Float, hits: Set<String>) {
        let canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: CGSize(width: 720, height: 480)))
        canvas.controller = c
        c.canvasView = canvas
        canvas.layoutSubtreeIfNeeded()
        c.snapToLatest()
        let snap = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        return (c.scroll.maxOffset, Set(snap.scene.hitRegions.map(\.id)))
    }

    @MainActor
    @Test func aDeliveredPromptTheRecordShowsDrawsNoRowAndReservesNoHeight() throws {
        let echo = Self.userItem("u-d", 1900, "Rebuild the index")
        let plain = Self.controller()
        plain.applyPush(.apply(headerJSON: Self.header, upserts: [echo], removed: []))
        let base = try Self.draw(plain)

        let c = Self.controller()
        c.applyPush(.outbox([entry("cmd-d", receipt: "pending")]))
        c.applyPush(.apply(headerJSON: Self.header, upserts: [echo], removed: []))
        c.applyPush(.outbox([entry("cmd-d", receipt: "delivered")]))
        let shown = try Self.draw(c)
        #expect(abs(shown.maxOffset - base.maxOffset) < 0.5)

        // Delivered before the record shows it: still drawn, one row's height.
        let waiting = Self.controller()
        waiting.applyPush(.outbox([entry("cmd-d", receipt: "pending")]))
        waiting.applyPush(.outbox([entry("cmd-d", receipt: "delivered")]))
        let early = try Self.draw(waiting)
        let noOutbox = try Self.draw(Self.controller())
        #expect(abs(early.maxOffset - (noOutbox.maxOffset + 56)) < 0.5)
    }

    @MainActor
    @Test func aQueuedPromptIsStillDrawnWithItsActions() throws {
        let echo = Self.userItem("u-q", 1900, "Rebuild the index")
        let plain = Self.controller()
        plain.applyPush(.apply(headerJSON: Self.header, upserts: [echo], removed: []))
        let base = try Self.draw(plain)

        let c = Self.controller()
        c.applyPush(.outbox([entry("cmd-q", receipt: "delivered", queue: "queued")]))
        c.applyPush(.apply(headerJSON: Self.header, upserts: [echo], removed: []))
        let drawn = try Self.draw(c)
        #expect(drawn.hits.contains("outbox-steer:cmd-q"))
        #expect(drawn.hits.contains("outbox-edit:cmd-q"))
        #expect(abs(drawn.maxOffset - (base.maxOffset + 56)) < 0.5)
    }

    @MainActor
    @Test func theEntryTheComposerFollowsDrawsNoRow() async throws {
        let base = try Self.draw(Self.controller())

        let c = Self.controller()
        let session = RecordingComposerSession()
        session.sendReceipt = SendReceipt(receipt: "unknown", commandId: "cmd-own")
        c.composer.session = session
        c.composer.reset(draft: "Rebuild the index")
        c.composer.update(header: c.timeline.header, outbox: [], composer: ComposerState(mode: "send", canSend: true))
        await c.composer.send(force: false)?.value
        #expect(c.composer.own?.id == "cmd-own")
        c.applyPush(.outbox([entry("cmd-own", receipt: "unknown")]))
        let drawn = try Self.draw(c)
        #expect(!drawn.hits.contains("outbox-resolve:cmd-own"))
        #expect(!drawn.hits.contains("outbox-check:cmd-own"))
        #expect(abs(drawn.maxOffset - base.maxOffset) < 0.5)

        // Another entry in the same state is drawn.
        c.applyPush(.outbox([entry("cmd-own", receipt: "unknown"), entry("cmd-other", receipt: "unknown")]))
        let other = try Self.draw(c)
        #expect(other.hits.contains("outbox-resolve:cmd-other"))
        #expect(!other.hits.contains("outbox-resolve:cmd-own"))
    }
    #endif
}
