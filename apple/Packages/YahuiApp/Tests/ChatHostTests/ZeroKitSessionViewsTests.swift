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

/// A conversation with a constructed header (its live state and capabilities) and items; records what it is asked.
private final class SessionConversation: ConversationHandle, @unchecked Sendable {
    private let lock = NSLock()
    private var headerValue: ConversationHeaderValue
    private let itemsById: [String: String]
    private let order: [String]
    private var outboxValue: [OutboxEntryValue] = []
    private var sentTexts: [String] = []
    private var steers = 0

    init(header: ConversationHeaderValue, items: [(String, String)]) {
        headerValue = header
        order = items.map(\.0)
        itemsById = Dictionary(uniqueKeysWithValues: items)
    }

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
    var sent: [String] { locked { sentTexts } }
    var steered: Int { locked { steers } }
    func setLive(_ live: String?) { locked { headerValue.liveJSON = live; headerValue.revision = UUID().uuidString } }
    func setOutbox(_ o: [OutboxEntryValue]) { locked { outboxValue = o } }

    func next() async -> ConversationSignal? { nil }
    func header() -> ConversationHeaderValue? { locked { headerValue } }
    func itemStamps() -> [String: ItemStampValue] {
        Dictionary(uniqueKeysWithValues: order.map { ($0, ItemStampValue(revision: "2", head: false)) })
    }
    func items(ids: [String]) -> [String] { ids.compactMap { itemsById[$0] } }
    func loadEarlier(limit: UInt32?) async throws -> Int { 0 }
    func loadItems(ids: [String], runs: [String], head: Bool, since: String?) async throws -> Int { 0 }
    func readContent(id: String, version: String, size: UInt64, offset: UInt64, maxBytes: UInt64) async throws -> ContentChunkValue {
        ContentChunkValue(data: Data(), nextOffset: 0, eof: true, size: 0)
    }
    func outbox() -> [OutboxEntryValue] { locked { outboxValue } }
    func sendPrompt(_ text: String) async throws -> SentValue {
        locked { sentTexts.append(text) }
        return SentValue(commandId: "c\(locked { sentTexts.count })", receipt: "delivered")
    }
    func stop() async throws -> SentValue { SentValue(commandId: "s1", receipt: "delivered") }
    func steer() async throws -> SentValue { locked { steers += 1 }; return SentValue(commandId: "st1", receipt: "delivered") }
    func answer(requestId: String, optionId: String, text: String?, answers: [QuestionAnswerValue]) async throws -> SentValue {
        SentValue(commandId: "a1", receipt: "delivered")
    }
    func check(commandId: String) async throws {}
    func resolve(commandId: String) async throws {}
    func dismiss(commandId: String) {}
    func close() {}
}

/// The session's state around the transcript in the ZeroKit chat: the launch drawn in place of the conversation (its
/// ask, the sign-in and needs-terminal cards, the messages held until the agent takes them), the banner above the
/// transcript and the messages queued at the agent, each laid out without overlap as it comes and goes.
@Suite("ZeroKit session views", .serialized)
@MainActor
struct ZeroKitSessionViewsTests {
    static let starting = #"{"id":"l1","agent":"example","name":"Example","state":"starting"}"#
    static let ready = #"{"id":"l1","agent":"example","name":"Example","state":"ready"}"#
    static let asking = #"{"id":"l1","agent":"example","name":"Example","state":"asking","ask":{"id":"ask1","kind":"question","title":"Trust the files in this folder?","options":[{"id":"yes","label":"Yes, continue","kind":"allow_once"},{"id":"no","label":"No, exit","kind":"deny"}]}}"#
    static let signedOut = #"{"id":"l1","agent":"example","name":"Example","state":"needs_terminal","reason":"signed_out","detail":"Run the login command in the terminal"}"#
    static let needsTerminal = #"{"id":"l1","agent":"example","name":"Example","state":"needs_terminal","reason":"command_not_found","detail":"example: command not found","diagnosis":{"screen_shape":"$ example\nexample: command not found\n$ _"}}"#

    static let capabilities = #"{"available":["prompt.submit","agent.steer","agent.edit_queued"]}"#
    /// A five-hour limit that resets in about two hours.
    static var limitLive: String {
        let at = ISO8601DateFormatter().string(from: Date().addingTimeInterval(2 * 3600 + 754))
        return #"{"activity":{"state":"idle"},"limit":{"window":"five_hour","resets_at":"\#(at)"}}"#
    }
    static let queueLive = #"{"activity":{"state":"working"},"queue":[{"id":"q1","text":{"text":"Also run the linter"},"delivery":"queued"},{"id":"q2","text":{"text":"Then update the notes"},"delivery":"queued"}]}"#

    @MainActor
    final class Fixture {
        let model = AppModel(storage: MemoryStorage())
        let controller: ZeroKitChatController
        let canvas: ZeroKitCanvasView
        fileprivate let conversation: SessionConversation
        let session: ChatSession
        let viewport: CGSize
        let light: Bool
        private var now = 10.0

        init(light: Bool = true, width: CGFloat = 760, height: CGFloat = 620, live: String? = #"{"activity":{"state":"idle"}}"#,
             launch: String? = nil, attached: Bool = true, rows: Int = 6) throws {
            self.light = light
            viewport = CGSize(width: width, height: height)
            var items: [(String, String)] = []
            for i in 0..<rows {
                let kind = i % 2 == 0 ? "user_message" : "assistant_message"
                let text = i % 2 == 0 ? "Question number \(i / 2 + 1) about the build" : "Answer \(i / 2 + 1): the build passes and the notes are up to date."
                items.append(("i\(i)", #"{"id":"i\#(i)","position":"\#(100 + i)","revision":"2","turn_id":"t\#(i / 2)","kind":"\#(kind)","blocks":[{"type":"text","body":{"text":"\#(text)"}}]}"#))
            }
            let header = ConversationHeaderValue(conversationId: "c1", agentKind: "example", agentName: "Example", generation: "g1", revision: "2",
                                                 title: "Session", infoJSON: #"{"title":"Session","cwd":"/Users/example/project"}"#,
                                                 liveJSON: live, capabilitiesJSON: ZeroKitSessionViewsTests.capabilities)
            conversation = SessionConversation(header: header, items: items)
            session = ChatSession(machineId: "m1", conversationId: "c1", handle: conversation)
            controller = ZeroKitChatController(machineId: "m1", paneId: "p1", model: model)
            controller.theme = Theme.system(for: light ? .light : .dark)
            canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: viewport))
            canvas.isLightMode = light
            canvas.controller = controller
            controller.canvasView = canvas
            session.refresh()
            controller.attach(session: attached ? session : nil, launchJSON: launch)
            canvas.layoutSubtreeIfNeeded()
            _ = try settle()
        }

        /// Draws until every motion has ended, at the top; the hit regions of the last frame. `shot`: also writes the
        /// frame when `YAHUI_SESSION_SHOTS_DIR` is set.
        @discardableResult
        func settle(shot: String? = nil, top: Bool = true) throws -> [HitRegion] {
            _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
            for _ in 0..<90 {
                _ = controller.step(dt: 1.0 / 60.0, viewportPt: viewport, now: now)
                now += 1.0 / 60.0
            }
            if top {
                controller.isAutoFollow = false
                controller.scroll.snapTo(0)
            }
            let snap = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
            if let shot { saveShot(snap.image, name: shot) }
            return snap.scene.hitRegions
        }

        func click(_ id: String) { controller.handleAction(id: id, pointPt: .zero, modifiers: [], clickCount: 1) }

        /// Pushes a new live state the way the source does.
        func setLive(_ live: String?) {
            conversation.setLive(live)
            session.refresh()
        }

        func wait(_ what: String, _ cond: () -> Bool) async {
            for _ in 0..<300 {
                if cond() { return }
                try? await Task.sleep(for: .milliseconds(10))
            }
            Issue.record("timed out: \(what)")
        }

        /// The top of the first transcript line drawn.
        var firstLineTop: CGFloat? { controller.textSelection.lines.map(\.rectPt.minY).min() }

        private func saveShot(_ image: CGImage, name: String) {
            guard let dir = ProcessInfo.processInfo.environment["YAHUI_SESSION_SHOTS_DIR"], !dir.isEmpty,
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

    static func ids(_ hits: [HitRegion]) -> Set<String> { Set(hits.map(\.id)) }

    // MARK: - Launch views

    /// Each launch state draws its view in place of the conversation, with the one action its card offers.
    @Test(arguments: [(starting, "starting"), (ready, "ready"), (asking, "ask"), (signedOut, "signin"), (needsTerminal, "terminal")])
    func launchDrawsItsViewInPlaceOfTheConversation(json: String, name: String) throws {
        for light in [true, false] {
            for narrow in [false, true] {
                let f = try Fixture(light: light, width: narrow ? 390 : 760, launch: json, attached: false)
                let hits = try f.settle(shot: "launch-\(name)-\(light ? "light" : "dark")\(narrow ? "-narrow" : "")")
                let ids = Self.ids(hits)
                switch name {
                case "ask":
                    #expect(ids.contains("launch-opt:ask1:yes") && ids.contains("launch-opt:ask1:no"))
                    #expect(f.controller.sessionActions["launch-opt:ask1:yes"] == .launchAnswer(requestId: "ask1", optionId: "yes", inTerminal: false))
                case "signin":
                    #expect(ids.contains("auth-terminal"))
                    #expect(f.controller.sessionActions["auth-terminal"] == .openTerminal)
                    let card = f.controller.signInCard(name: "Example", auth: ZeroKitAuth(state: "signed_out", detail: nil))
                    #expect(card.title == "Example needs you to sign in" && card.kicker == "Example is signed out")
                case "terminal":
                    #expect(ids.contains("launch-terminal") && ids.contains("launch-details"))
                    #expect(f.controller.sessionActions["launch-terminal"] == .openTerminal)
                default:
                    #expect(!ids.contains { $0.hasPrefix("launch-") || $0.hasPrefix("auth-") })
                }
                // Every control sits inside the pane.
                for h in hits where h.id.hasPrefix("launch-") || h.id.hasPrefix("auth-") {
                    #expect(h.rectPt.minX >= 0 && h.rectPt.maxX <= f.viewport.width, "\(h.id) at \(h.rectPt)")
                }
            }
        }
    }

    /// The needs-terminal card says what is wrong in one sentence and opens the screen's diagnosis behind Details.
    @Test func needsTerminalCardOpensItsDiagnosis() throws {
        let l = try #require(ZeroKitLaunch.parse(Self.needsTerminal))
        #expect(l.view == .terminal)
        #expect(l.terminalText == ZeroKitCommandCatalog.reasonDescription("command_not_found", agentName: "Example").text)
        let f = try Fixture(launch: Self.needsTerminal, attached: false)
        let closed = try f.settle()
        let closedBottom = try #require(closed.first { $0.id == "launch-terminal" }).rectPt.maxY
        #expect(f.controller.needsTerminalCard(l).diagnosis == nil)
        f.click("launch-details")
        let open = try f.settle(shot: "launch-terminal-details-light")
        #expect(f.controller.needsTerminalCard(l).diagnosis?.first == "$ example")
        // The card grew around the open diagnosis: its buttons moved down, still inside the pane.
        let openRect = try #require(open.first { $0.id == "launch-terminal" }).rectPt
        #expect(openRect.maxY > closedBottom && openRect.maxY <= f.viewport.height)
        // A version names it: Yahui doesn't support it yet.
        let v = try #require(ZeroKitLaunch.parse(#"{"id":"l1","agent":"example","name":"Example","state":"needs_terminal","reason":"screen_unrecognized","diagnosis":{"screen_shape":"x","agent_version":"0.174.0"}}"#))
        #expect(v.terminalText == "Yahui doesn't support Example 0.174 yet")
    }

    /// A message sent while the agent starts waits in Yahui (its row says so, with Edit and Dismiss); a launch that
    /// ends without a conversation gives it back to the composer, and its rows go.
    @Test func heldMessageWaitsForTheLaunchAndComesBackWhenItEnds() async throws {
        let f = try Fixture(launch: Self.starting, attached: false)
        // The touch box sends through the composer model: the launch holds it.
        f.controller.composer.input("Fix the failing test")
        #expect(f.controller.composer.sendState().disabled == false)
        f.controller.composer.send(force: false)
        #expect(f.controller.composer.draft.isEmpty)
        #expect(f.controller.holdForLaunch("Then run the build"))
        #expect(f.controller.heldMessages.map(\.text) == ["Fix the failing test", "Then run the build"])
        for light in [true, false] {
            f.controller.theme = Theme.system(for: light ? .light : .dark)
            f.canvas.isLightMode = light
            let ids = Self.ids(try f.settle(shot: "launch-held-\(light ? "light" : "dark")"))
            #expect(ids.isSuperset(of: ["held-edit:h1", "held-dismiss:h1", "held-edit:h2", "held-dismiss:h2"]))
        }
        f.click("held-dismiss:h2")
        #expect(f.controller.heldMessages.map(\.id) == ["h1"])
        // Ended without a conversation: the waiting message is a draft again.
        f.controller.attach(session: nil, launchJSON: nil)
        await f.wait("the draft back") { f.controller.composer.draft.contains("Fix the failing test") }
        #expect(f.controller.heldMessages.isEmpty)
        #expect(!Self.ids(try f.settle()).contains { $0.hasPrefix("held-") })
    }

    /// A launch that needs the terminal does not hold: what waited goes back into the composer.
    @Test func launchThatNeedsTheTerminalGivesTheWaitingMessagesBack() async throws {
        let f = try Fixture(launch: Self.starting, attached: false)
        #expect(f.controller.holdForLaunch("Fix it"))
        f.controller.attach(session: nil, launchJSON: Self.needsTerminal)
        #expect(f.controller.heldMessages.isEmpty)
        await f.wait("the draft back") { f.controller.composer.draft == "Fix it" }
        #expect(!f.controller.holdForLaunch("Another"))
    }

    /// Handed over (the conversation bound as the launch goes), the held messages go with prompt.submit, one at a
    /// time; the launch's view gives way to the transcript.
    @Test func heldMessagesGoToTheConversationTheLaunchHandsOverTo() async throws {
        let f = try Fixture(launch: Self.starting, attached: false)
        #expect(f.controller.holdForLaunch("First message"))
        #expect(f.controller.holdForLaunch("Second message"))
        f.controller.attach(session: f.session, launchJSON: nil)
        await f.wait("both sent") { f.conversation.sent == ["First message", "Second message"] }
        await f.wait("rows gone") { f.controller.heldMessages.isEmpty }
        let hits = try f.settle()
        #expect(!Self.ids(hits).contains { $0.hasPrefix("held-") || $0.hasPrefix("launch-") })
        #expect(f.controller.launch == nil && f.firstLineTop != nil)
    }

    // MARK: - Banner

    @Test func bannerWords() throws {
        let now = try #require(ZeroKitBanner.date("2030-01-01T00:00:00Z"))
        let clock: (Date) -> String = { _ in "09:30" }
        let limit = ZeroKitBanner.limit(.init(window: "five_hour", resetsAt: "2030-01-01T01:02:03Z"))
        #expect(limit.words(now: now, windowNames: ["five_hour": "5-hour"], clock: clock)
                == .init(title: "5-hour limit", detail: "resets in 1:02:03 · won’t continue automatically · 09:30", tone: .bad, ticks: true))
        let scheduled = ZeroKitBanner.limit(.init(window: "weekly", continuesAt: "2030-01-01T00:05:00Z", autoContinue: "scheduled"))
        #expect(scheduled.words(now: now, windowNames: [:], clock: clock).detail == "continues automatically in 5:00 · 09:30")
        let passed = ZeroKitBanner.limit(.init(continuesAt: "2029-12-31T23:59:00Z", autoContinue: "scheduled"))
        #expect(passed.words(now: now, windowNames: [:], clock: clock) == .init(title: "Usage limit", detail: "about to continue", tone: .bad, ticks: false))
        let awaiting = ZeroKitBanner.limit(.init(resetsAt: "2029-12-31T23:00:00Z", autoContinue: "awaiting_user"))
        #expect(awaiting.words(now: now, windowNames: [:], clock: clock).detail == "has reset · waiting for you to continue")
        let retry = ZeroKitBanner.retry(.init(reason: "Overloaded\nmore", nextAt: "2030-01-01T00:00:12Z", attempt: 2, maxAttempts: 10))
        #expect(retry.words(now: now, windowNames: [:], clock: clock) == .init(title: "Overloaded", detail: "retrying in 0:12 · 2 of 10", tone: .warn, ticks: true))
        #expect(ZeroKitBanner.stale(observedAt: "2030-01-01T00:00:00Z").words(now: now, windowNames: [:], clock: clock).detail == "last update 09:30")
        // A limit wins over a retry, a retry over a stale activity.
        #expect(ZeroKitBanner.parse(live: ["limit": [:], "retry": [:]]).map { if case .limit = $0 { true } else { false } } == true)
        #expect(ZeroKitBanner.parse(live: ["activity": ["freshness": "stale", "observed_at": "x"]]) == .stale(observedAt: "x"))
        #expect(ZeroKitBanner.parse(live: ["activity": ["freshness": "live"]]) == nil)
    }

    /// The banner takes its own space at the top: the first message moves below it while it is shown, and back up
    /// when it is cleared; no row is drawn under it.
    @Test func bannerTakesItsOwnSpaceAndGivesItBack() throws {
        let f = try Fixture(rows: 4)
        let before = try #require(f.firstLineTop)
        f.setLive(Self.limitLive)
        #expect(f.controller.timeline.header.banner != nil)
        for light in [true, false] {
            for narrow in [false, true] {
                let g = try Fixture(light: light, width: narrow ? 390 : 760, live: Self.limitLive, rows: 4)
                _ = try g.settle(shot: "banner-\(light ? "light" : "dark")\(narrow ? "-narrow" : "")")
            }
        }
        _ = try f.settle()
        let with = try #require(f.firstLineTop)
        let bannerBottom = f.controller.bannerRowClip(CGRect(origin: .zero, size: f.viewport)).minY
        #expect(with >= bannerBottom, "the first line at \(with), the banner ends at \(bannerBottom)")
        #expect(with > before)
        f.setLive(#"{"activity":{"state":"idle"}}"#)
        _ = try f.settle()
        #expect(f.controller.timeline.header.banner == nil)
        #expect(abs((f.firstLineTop ?? 0) - before) < 0.5)
    }

    // MARK: - Queued at the agent

    /// The messages the agent holds are listed after the transcript with Edit and Send now as the capabilities offer;
    /// one Yahui's own outbox row draws is not listed twice; the list goes when the queue drains, and so does its space.
    @Test func messagesQueuedAtTheAgentAreListedAndGoWhenTheQueueDrains() async throws {
        let f = try Fixture(live: Self.queueLive, rows: 2)
        for light in [true, false] {
            for narrow in [false, true] {
                let g = try Fixture(light: light, width: narrow ? 390 : 760, live: Self.queueLive, rows: 2)
                _ = try g.settle(shot: "at-agent-\(light ? "light" : "dark")\(narrow ? "-narrow" : "")")
            }
        }
        let hits = try f.settle()
        let ids = Self.ids(hits)
        #expect(ids.isSuperset(of: ["agentq-edit:q1", "agentq-steer:q1", "agentq-edit:q2", "agentq-steer:q2"]))
        #expect(f.controller.sessionActions["agentq-edit:q2"] == .queuedEdit("Then update the notes"))
        // The rows sit below the transcript and do not overlap each other.
        let q1 = try #require(hits.first { $0.id == "agentq-steer:q1" }).rectPt
        let q2 = try #require(hits.first { $0.id == "agentq-steer:q2" }).rectPt
        #expect(q2.minY >= q1.maxY)
        let lastLine = try #require(f.controller.textSelection.lines.map(\.rectPt.maxY).max())
        #expect(q1.minY >= lastLine)
        f.click("agentq-steer:q1")
        await f.wait("steered") { f.conversation.steered == 1 }
        // A held message naming Yahui's own send is that send's row.
        let paired = ZeroKitQueuedMessage.atAgent(
            [ZeroKitQueuedMessage(id: "q1", text: "a", delivery: "queued", commandId: "c9"), ZeroKitQueuedMessage(id: "q2", text: "Same  text", delivery: "queued", commandId: nil)],
            outbox: [OutboxEntryValue(commandId: "c9", kind: "prompt.submit", text: "a", receipt: "delivered"),
                     OutboxEntryValue(commandId: "c10", kind: "prompt.submit", text: "Same text", receipt: "delivered")])
        #expect(paired.isEmpty)
        f.setLive(#"{"activity":{"state":"idle"},"queue":[]}"#)
        let drained = try f.settle()
        #expect(!Self.ids(drained).contains { $0.hasPrefix("agentq-") })
        #expect(f.controller.sessionFooterHeight(widthPt: 600) == 0)
    }

    /// The agent's own sign-in in a conversation (`live.auth`): its card after the transcript, Open terminal on it.
    @Test func signInCardFollowsTheTranscript() throws {
        let f = try Fixture(live: #"{"activity":{"state":"idle"},"auth":{"state":"signed_out","detail":"Session expired"}}"#, rows: 2)
        let hits = try f.settle(shot: "signin-conversation-light")
        let btn = try #require(hits.first { $0.id == "auth-terminal" }).rectPt
        let lastLine = try #require(f.controller.textSelection.lines.map(\.rectPt.maxY).max())
        #expect(btn.minY > lastLine)
        f.setLive(#"{"activity":{"state":"idle"}}"#)
        #expect(!Self.ids(try f.settle()).contains("auth-terminal"))
    }
}
#endif
