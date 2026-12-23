import AppState
import Foundation

/// A message this client sent that the record does not show yet, or one the agent holds, drawn as the user bubble
/// the record will draw, at the conversation's end (03.03 §9 "Where the GUI draws an entry"). It appears once, at
/// the click, in its final form and place; what happens to it afterwards changes only its mark.
public struct ZeroKitSentBubble: Equatable, Sendable {
    public enum Mark: String, Equatable, Sendable {
        /// Not delivered yet: drawn slightly dim, no word.
        case pending
        case delivered
        case queued
        case steer
        case unseen
        case unconfirmed
        case unknown
        /// `unknown` whose text waits in the agent's input box, not submitted.
        case typed
        case refused
        /// Waits here for the agent's launch or its sign-in (`waiting`), never typed yet.
        case waiting
        /// Delivered, taken by the agent from where it held it (`note`: the record's tag for that, "Queued" or "Steer"),
        /// until the record shows it: its line stays, so the record taking it keeps its height.
        case taken
    }

    /// Its row's id, the same from the click until the record's item takes its place.
    public var id: String
    public var text: String
    public var attachments: [String]
    /// When it was sent (or first seen): its time line.
    public var sentAt: String?
    public var mark: Mark
    /// Drawn after the working line: the agent holds it, or it was sent while the agent worked.
    public var held: Bool
    /// The outbox entry once it is seen (its actions); nil before, and for a held message of other origin.
    public var entry: OutboxEntryValue?
    /// A held message of other origin (`live.queue`).
    public var queued: ZeroKitQueuedMessage?
    /// A message waiting here for the launch or the sign-in.
    public var waiting: ZeroKitHeldMessage?
    /// The words of a `waiting` (`ZeroKitHeldMessage.badge`) or `taken` mark.
    public var note: String?

    /// The words under the bubble, where the time line sits (nil: the time line).
    func word(agentName: String) -> String? {
        switch mark {
        case .pending, .delivered: nil
        case .queued: "Queued"
        case .steer: "Steering"
        case .unseen: "Not in the conversation"
        case .unconfirmed: "Couldn't confirm delivery"
        case .unknown: "Result unknown"
        case .typed: "Typed, not submitted · still in \(agentName)'s input box"
        case .refused:
            "Not sent · " + ZeroKitCommandCatalog.reasonDescription(entry?.reason, agentName: agentName, fallback: entry?.message).text
        case .waiting, .taken: note
        }
    }

    /// Its actions by its mark and the agent's capabilities: (action, label). `boxEmpty`: Edit of a refused one is
    /// offered only while the message box is empty (it puts the text there).
    func actions(_ caps: ZeroKitChatTimeline.CapabilitiesState, boxEmpty: Bool) -> [(action: String, label: String)] {
        switch mark {
        case .pending, .delivered, .steer, .waiting, .taken: return []
        case .queued:
            var out: [(String, String)] = []
            if caps.canSteer { out.append(("steer", "Send now")) }
            if caps.canEditQueued && !text.isEmpty { out.append(("edit", "Edit")) }
            return out
        case .unseen: return [("dismiss", "Dismiss")]
        case .unconfirmed: return [("retry", "Retry"), ("dismiss", "Dismiss")]
        case .unknown, .typed:
            var out: [(String, String)] = [mark == .typed ? ("terminal", "Open terminal") : ("check", "Check status")]
            if entry?.resolved != true { out.append(("resolve", "Unblock")) }
            return out
        case .refused:
            var out: [(String, String)] = []
            if entry?.overridable == true { out.append(("anyway", "Send anyway")) }
            if boxEmpty && !text.isEmpty { out.append(("edit", "Edit")) }
            out.append(("dismiss", "Dismiss"))
            return out
        }
    }

    static func mark(_ e: OutboxEntryValue) -> Mark {
        if e.unconfirmed != nil { return .unconfirmed }
        switch e.receipt {
        case "refused": return .refused
        case "unknown": return e.typed ? .typed : .unknown
        case "delivered":
            if e.queue == "steer" { return .steer }
            if e.queue == "queued" { return .queued }
            return e.unseen ? .unseen : .delivered
        default: return .pending
        }
    }
}

/// Which entries of this client's outbox the transcript draws at its end (03.03 §9 "Where the GUI draws an
/// entry"), decided by the entry's `kind`, `receipt`, `queue`, `unconfirmed` and command id, and by the record:
/// - a prompt is a user bubble (`bubbles`) until the record shows it: a confirmed prompt on its way or delivered leaves once a
///   user message recorded after it was first seen has its text (one the agent holds, `queued` or `steer`, only by
///   a message the record tags as taken that way), and that message takes its place;
/// - any other command is a row (`rows`) only while its result is unknown, unconfirmed or refused (a refused
///   answer too: the request's card here does not say the refusal); a refused `agent.verify_session` is not (the
///   session warning's line says why).
/// Layout and drawing both take the rows from here, so they cannot disagree.
public enum ZeroKitOutboxRows {
    /// A send of a message box, drawn from the click on: its command once the receipt names it, else the first
    /// prompt entry that was not in the outbox when it was sent.
    public struct Local: Equatable, Sendable {
        public var id: String
        public var text: String
        public var attachments: [String]
        /// Its attachments' ids: a refused one's Edit puts their chips back in the box.
        public var attachmentIds: [String] = []
        public var sentAt: String
        public var whileWorking: Bool
        public var earlier: Set<String>
        public var commandId: String?
        public init(id: String, text: String, attachments: [String], attachmentIds: [String] = [], sentAt: String,
                    whileWorking: Bool, earlier: Set<String>, commandId: String? = nil) {
            self.id = id; self.text = text; self.attachments = attachments; self.attachmentIds = attachmentIds; self.sentAt = sentAt
            self.whileWorking = whileWorking; self.earlier = earlier; self.commandId = commandId
        }
    }

    /// When an entry was first seen, whether the agent worked then, and where the agent last held it (`queue`).
    public struct Seen: Equatable, Sendable {
        public var at: String?
        public var working: Bool
        public var heldAs: String?
        public init(at: String?, working: Bool, heldAs: String? = nil) { self.at = at; self.working = working; self.heldAs = heldAs }
    }

    /// The commands that are not prompts drawn as rows, in outbox order.
    public static func rows(_ outbox: [OutboxEntryValue]) -> [OutboxEntryValue] {
        outbox.filter { $0.kind != "prompt.submit" && drawn($0) }
    }

    static func drawn(_ o: OutboxEntryValue) -> Bool {
        if o.kind == "agent.verify_session" && o.receipt == "refused" { return false }
        return o.unconfirmed != nil || o.receipt == "unknown" || o.receipt == "refused"
    }

    /// The outbox entry each local send stands for, by the local send's id.
    public static func pairs(_ outbox: [OutboxEntryValue], local: [Local]) -> [String: OutboxEntryValue] {
        var out: [String: OutboxEntryValue] = [:]
        var taken: Set<String> = []
        for l in local {
            let e = l.commandId.map { id in outbox.first { $0.commandId == id } }
                ?? outbox.first { $0.kind == "prompt.submit" && !l.earlier.contains($0.commandId) && !taken.contains($0.commandId) }
            if let e { out[l.id] = e; taken.insert(e.commandId) }
        }
        return out
    }

    /// The bubbles drawn at the conversation's end, in the order sent: the prompts of the outbox the record does not
    /// show (each local send in its entry's place, or at the end before its entry is seen), then the messages the
    /// agent holds that no send of this client draws. `recorded`: command ids the record shows.
    public static func bubbles(_ outbox: [OutboxEntryValue], queue: [ZeroKitQueuedMessage], local: [Local],
                               recorded: Set<String>, seen: [String: Seen]) -> [ZeroKitSentBubble] {
        let paired = pairs(outbox, local: local)
        let localOf = Dictionary(paired.map { ($1.commandId, $0) }, uniquingKeysWith: { a, _ in a })
        let localById = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [ZeroKitSentBubble] = []
        for e in outbox where e.kind == "prompt.submit" {
            var mark = ZeroKitSentBubble.mark(e)
            if showable(e) && recorded.contains(e.commandId) { continue }
            let l = localOf[e.commandId].flatMap { localById[$0] }
            let s = seen[e.commandId]
            let taken = mark == .delivered ? s?.heldAs.flatMap { $0 == "steer" ? "Steer" : $0 == "queued" ? "Queued" : nil } : nil
            if taken != nil { mark = .taken }
            out.append(ZeroKitSentBubble(
                id: l?.id ?? "sent:\(e.commandId)", text: l?.text ?? e.text ?? "", attachments: l?.attachments ?? [],
                sentAt: l?.sentAt ?? s?.at, mark: mark,
                held: e.queue != nil || taken != nil || (l?.whileWorking ?? s?.working ?? false), entry: e, note: taken))
        }
        for l in local where paired[l.id] == nil {
            out.append(ZeroKitSentBubble(id: l.id, text: l.text, attachments: l.attachments, sentAt: l.sentAt,
                                         mark: .pending, held: l.whileWorking))
        }
        for q in ZeroKitQueuedMessage.atAgent(queue, outbox: outbox) {
            out.append(ZeroKitSentBubble(id: "sent:q:\(q.id)", text: q.text, attachments: [], sentAt: nil,
                                         mark: q.delivery == "steer" ? .steer : .queued, held: true, queued: q))
        }
        return out
    }

    /// A delivered, confirmed prompt the agent holds (`queue`: `queued` or `steer`).
    static func held(_ o: OutboxEntryValue) -> Bool {
        o.kind == "prompt.submit" && o.receipt == "delivered" && o.unconfirmed == nil && (o.queue == "queued" || o.queue == "steer")
    }

    /// A confirmed prompt on its way or delivered: the record can show it (the record may show a prompt before its
    /// receipt says delivered).
    static func showable(_ o: OutboxEntryValue) -> Bool {
        o.kind == "prompt.submit" && (o.receipt == "delivered" || o.receipt == "pending") && o.unconfirmed == nil
    }

    /// The confirmed prompts on their way or delivered whose text a user message shows that was recorded after the
    /// send was first seen, with that message's id; each message shows one send. A prompt the agent holds is shown
    /// only by a message the record tags as taken while it worked (`delivery`): the record is then newer than the
    /// queue the outbox read, and an untagged message of the same text is another send's. `after`: per command id,
    /// the last item's position then (nil: the record was empty); a send without a mark is not matched. `entries` in
    /// position order. `within`: the message's text holds the prompt's anywhere (for prompts the outbox already let
    /// go because the record shows them, which the agent may have recorded joined with others or with its own
    /// lead-in).
    public static func recorded(_ outbox: [OutboxEntryValue], entries: [ZeroKitChatTimeline.Entry],
                                after: [String: ZeroKitChatTimeline.PositionKey?], within: Bool = false) -> [String: String] {
        var out: [String: String] = [:]
        var claimed: Set<String> = []
        for o in outbox where showable(o) {
            guard let mark = after[o.commandId] else { continue }
            let want = squash(o.text ?? "")
            guard !want.isEmpty else { continue }
            let isHeld = held(o)
            for e in entries.reversed() {
                if let mark, e.positionKey <= mark { break }
                guard case .userMessage(_, _, _, _, let delivery) = e.kind, !claimed.contains(e.id), !isHeld || delivery != nil else { continue }
                let has = squash(e.rawMarkdown ?? "")
                if within ? has.contains(want) : has == want { out[o.commandId] = e.id; claimed.insert(e.id); break }
            }
        }
        return out
    }

    /// White space runs as one space, none at the ends.
    static func squash(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// What a message box's send asks of the conversation drawn: the bubble from the click on, ended by the receipt
/// (`ZeroKitChatController`).
@MainActor public protocol ZeroKitSentBubbles: AnyObject {
    func beginSend(_ text: String, attachments: [String], attachmentIds: [String]) -> String
    func endSend(_ id: String, receipt: SendReceipt, withdraw: Bool)
}

/// A prompt a message box sent, from the click to its receipt: one rule for the Mac's box and the touch box. At the
/// click its bubble is drawn in its final place and its chips leave the box with it; the box clears in the same
/// frame and stays editable, only Send waits for the receipt. Refused, nothing was typed into the agent: with the box
/// empty by then (or no command to keep), the bubble is withdrawn, the entry let go, and the text and chips go back
/// into the box (the box says the reason); with other text there nothing is overwritten: the bubble stays, marked
/// Not sent.
@MainActor struct ZeroKitPromptSend {
    let text: String
    private let bubble: String?
    private let attachmentIds: [String]
    private let sentPairs: [(SentAttachment, AttachmentChip)]
    private let draftKey: String
    private weak var bubbles: (any ZeroKitSentBubbles)?

    /// At the click, with the box's chips all ready (nil: one is not).
    static func begin(_ text: String, files: ZeroKitAttachmentManager, bubbles: (any ZeroKitSentBubbles)?) -> ZeroKitPromptSend? {
        guard let p = files.prepareSentPayload() else { return nil }
        let id = bubbles?.beginSend(text, attachments: p.sentPairs.map(\.1.name), attachmentIds: p.attachmentIds)
        let key = files.draftKey
        files.takeForSend(p.chipIds)
        return ZeroKitPromptSend(text: text, bubble: id, attachmentIds: p.attachmentIds, sentPairs: p.sentPairs, draftKey: key,
                                 bubbles: bubbles)
    }

    /// Sends it; the receipt, and whether the text goes back into the box (`boxEmpty`: the box holds no text then).
    func finish(session: any ZeroKitComposerSession, force: Bool, files: ZeroKitAttachmentManager, machineId: String,
                boxEmpty: () -> Bool) async -> (receipt: SendReceipt, giveBack: Bool) {
        let r = await session.send(text, attachments: attachmentIds, force: force)
        let giveBack = r.receipt == "refused" && (r.commandId == nil || boxEmpty())
        files.completeSend(sentPairs: sentPairs, machineId: machineId, commandId: r.commandId, receipt: r.receipt,
                           reason: r.reason, giveBack: giveBack, draftKey: draftKey)
        if let bubble { bubbles?.endSend(bubble, receipt: r, withdraw: giveBack) }
        if giveBack, let c = r.commandId { session.dismiss(c) }
        return (r, giveBack)
    }

    /// The box's text after a give-back: the message's, above what was typed since.
    static func givenBack(_ text: String, into box: String) -> String {
        box.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text : text + "\n" + box
    }
}
