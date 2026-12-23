import AppState
import Foundation

/// The session's state around the transcript, without any drawing: the terminal's launch (`Terminal.launch`,
/// 03.03 §2.2), the banner above the transcript (`live.limit`, `live.retry`, a stale activity), the sign-in the
/// agent needs (`live.auth`) and the messages the agent holds in its own queue (`live.queue`).

/// The pane's launch as the source gives it.
public struct ZeroKitLaunch: Equatable, Sendable {
    public enum View: Equatable, Sendable {
        /// Starting (and a state word not known here); `ready`: the agent is up and takes the first message.
        case start(ready: Bool)
        /// Asking: the ask as a request card.
        case ask
        /// Needs the terminal for a sign-in.
        case signIn
        /// Needs the terminal for any other reason.
        case terminal
    }

    /// Empty for the window's placeholder until the catalog shows the launch.
    public let id: String
    public let name: String
    public let state: String
    public let ask: ZeroKitChatTimeline.PendingRequest?
    public let reason: String?
    /// One line as the source gives it.
    public let detail: String?
    /// A message may be sent anyway while it needs the terminal (`launch.send` with `force`).
    public let overridable: Bool
    public let screenShape: String?
    public let agentVersion: String?

    public static func parse(_ json: String?) -> ZeroKitLaunch? {
        guard let json, let data = json.data(using: .utf8),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let agent = o["agent"] as? String ?? ""
        let name = (o["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (agent.isEmpty ? "The agent" : ChatSession.displayName(agent))
        let diag = o["diagnosis"] as? [String: Any]
        let shape = (diag?["screen_shape"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let detail = (o["detail"] as? String).flatMap { $0.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) }
        return ZeroKitLaunch(id: o["id"] as? String ?? "", name: name, state: o["state"] as? String ?? "starting",
                             ask: (o["ask"] as? [String: Any]).flatMap(ZeroKitChatTimeline.parsePendingRequest),
                             reason: o["reason"] as? String, detail: detail.flatMap { $0.isEmpty ? nil : $0 },
                             overridable: o["overridable"] as? Bool == true,
                             screenShape: shape, agentVersion: diag?["agent_version"] as? String)
    }

    public var view: View {
        if state == "asking" && ask != nil { return .ask }
        if state == "needs_terminal" { return reason == "signed_out" ? .signIn : .terminal }
        return .start(ready: state == "ready")
    }

    /// A message sent now waits for the agent (starting, asking, ready).
    public var holds: Bool { state != "needs_terminal" }
    /// A waiting message goes now (`launch.send`).
    public var ready: Bool { state == "ready" }

    /// What needs the terminal, in one sentence: with the agent's version, that Yahui doesn't support it yet; else the
    /// reason's words, or that the agent needs the user in the terminal.
    public var terminalText: String {
        if let v = agentVersion, !v.isEmpty {
            let short = v.replacingOccurrences(of: #"^(\d+\.\d+)\.0$"#, with: "$1", options: .regularExpression)
            return "Yahui doesn't support \(name) \(short) yet"
        }
        return ZeroKitCommandCatalog.reasonDescription(reason, agentName: name, fallback: "\(name) needs you in the terminal").text
    }
}

/// A message sent while the agent starts, held by Yahui until the agent takes it: with `launch.send` once the launch
/// is ready, with `prompt.submit` once the conversation the launch hands over to takes messages.
public struct ZeroKitHeldMessage: Equatable, Sendable {
    public let id: String
    public let text: String
    /// nil: waiting; `sending`; `sent`; `unknown` (never sent again, and nothing after it goes until it is let go).
    public var state: String?
    /// The launch it was typed for ("" while the placeholder has no id).
    public var launchId: String
    public var commandId: String?

    public var badge: String {
        switch state {
        case "sending": "Sending…"
        case "sent": "Sent"
        case "unknown": "Result unknown"
        default: "Sends when ready"
        }
    }
}

/// The notice above the transcript: a usage limit wins over a retry, a retry over a stale activity.
public enum ZeroKitBanner: Equatable, Sendable {
    public struct Limit: Equatable, Sendable {
        public var window: String? = nil
        public var resetsAt: String? = nil
        public var continuesAt: String? = nil
        public var autoContinue: String? = nil
        public var message: String? = nil
    }
    public struct Retry: Equatable, Sendable {
        public var reason: String? = nil
        public var nextAt: String? = nil
        public var attempt: Int? = nil
        public var maxAttempts: Int? = nil
    }
    case limit(Limit)
    case retry(Retry)
    case stale(observedAt: String?)

    public enum Tone: Equatable, Sendable { case bad, warn, plain }

    /// The banner in words at `now`: its title, what follows it, its tone, and whether it changes every second.
    public struct Words: Equatable, Sendable {
        public var title: String
        public var detail: String
        public var tone: Tone
        public var ticks: Bool
    }

    static func parse(live: [String: Any]) -> ZeroKitBanner? {
        if let l = live["limit"] as? [String: Any] {
            return .limit(Limit(window: l["window"] as? String, resetsAt: l["resets_at"] as? String, continuesAt: l["continues_at"] as? String,
                                autoContinue: l["auto_continue"] as? String, message: l["message"] as? String))
        }
        if let r = live["retry"] as? [String: Any] {
            return .retry(Retry(reason: r["reason"] as? String, nextAt: r["next_at"] as? String,
                                attempt: (r["attempt"] as? NSNumber)?.intValue, maxAttempts: (r["max_attempts"] as? NSNumber)?.intValue))
        }
        if let act = live["activity"] as? [String: Any], act["freshness"] as? String == "stale" {
            return .stale(observedAt: act["observed_at"] as? String)
        }
        return nil
    }

    public func words(now: Date, windowNames: [String: String], clock: (Date) -> String = ZeroKitBanner.clockTime) -> Words {
        switch self {
        case .limit(let l):
            let title = l.window.map { "\(windowNames[$0] ?? $0) limit" } ?? "Usage limit"
            let w = Self.limitWords(l, now: now)
            if let until = w.until {
                let parts = ["\(w.lead) in \(Self.countdown(until.timeIntervalSince(now)))", w.note, clock(until)].filter { !$0.isEmpty }
                return Words(title: title, detail: parts.joined(separator: " · "), tone: .bad, ticks: true)
            }
            let parts = (w.lead.isEmpty ? [l.message ?? "", w.note] : [w.lead, w.note]).filter { !$0.isEmpty }
            return Words(title: title, detail: parts.joined(separator: " · "), tone: .bad, ticks: false)
        case .retry(let r):
            let title = r.reason.flatMap { $0.split(separator: "\n").first.map { String($0.prefix(60)) } } ?? "Retrying"
            var parts: [String] = []
            if let at = r.nextAt.flatMap(Self.date) { parts.append("retrying in \(Self.countdown(at.timeIntervalSince(now)))") } else { parts.append("retrying") }
            if let a = r.attempt { parts.append(r.maxAttempts.map { "\(a) of \($0)" } ?? "\(a)") }
            return Words(title: title, detail: parts.joined(separator: " · "), tone: .warn, ticks: r.nextAt != nil)
        case .stale(let at):
            return Words(title: "Status unknown", detail: at.flatMap(Self.date).map { "last update \(clock($0))" } ?? "", tone: .plain, ticks: false)
        }
    }

    /// When the limit goes on (`until`), what happens then (`lead`) and whether the agent goes on by itself (`note`):
    /// scheduled continues automatically, counting down to `continues_at`, else to the reset, and once that passed is
    /// about to continue; awaiting_user waits for the user; unknown says the reset only; cancelled or absent won't
    /// continue automatically. With no time at all only an explicit scheduled or cancelled is said.
    static func limitWords(_ l: Limit, now: Date) -> (until: Date?, lead: String, note: String) {
        let ac = l.autoContinue
        if ac == "awaiting_user" { return (nil, "has reset", "waiting for you to continue") }
        let at = ac == "scheduled" ? l.continuesAt.flatMap(date) : nil
        let goes = ac == "scheduled" ? at ?? l.resetsAt.flatMap(date) : nil
        if let goes, goes <= now { return (nil, "about to continue", "") }
        let until = at ?? l.resetsAt.flatMap(date)
        var note = ac == "scheduled" ? (at != nil ? "" : "continues automatically")
            : (ac == nil || ac == "cancelled") ? "won’t continue automatically" : ""
        if until == nil && ac == nil { note = "" }
        return (until, until == nil ? "" : at != nil ? "continues automatically" : "resets", note)
    }

    /// m:ss, and h:mm:ss from an hour.
    static func countdown(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        let ss = String(format: "%02d", s % 60)
        return s < 3600 ? "\(s / 60):\(ss)" : "\(s / 3600):\(String(format: "%02d", (s / 60) % 60)):\(ss)"
    }

    static func date(_ iso: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: iso) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: iso)
    }

    public static func clockTime(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
}

/// The agent needs its own sign-in (`live.auth`): `signed_out`, or `signing_in` while its flow runs in the terminal.
public struct ZeroKitAuth: Equatable, Sendable {
    public var state: String
    public var detail: String?
    public var waiting: Bool { state == "signing_in" }
}

/// A message the agent holds in its own queue (`live.queue`): `queued` waits for the turn to end, `steer` goes at its
/// next opening.
public struct ZeroKitQueuedMessage: Equatable, Sendable, Identifiable {
    public let id: String
    public let text: String
    public let delivery: String
    public let commandId: String?

    static func parse(_ q: [String: Any], index: Int) -> ZeroKitQueuedMessage? {
        guard let delivery = q["delivery"] as? String, delivery == "queued" || delivery == "steer" else { return nil }
        let text = ((q["text"] as? [String: Any])?["text"] as? String) ?? (q["text"] as? String) ?? ""
        return ZeroKitQueuedMessage(id: q["id"] as? String ?? "q\(index)", text: text, delivery: delivery, commandId: q["command_id"] as? String)
    }

    /// The held messages not drawn by an outbox row of Yahui's own sends. A held message that names its command pairs
    /// with that send only; one that names none pairs by its exact text (white space run together) with the earliest
    /// send not paired yet. Candidates: prompts delivered or on their way, still followed.
    static func atAgent(_ queue: [ZeroKitQueuedMessage], outbox: [OutboxEntryValue]) -> [ZeroKitQueuedMessage] {
        guard !queue.isEmpty else { return [] }
        let squash = { (s: String) in s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        var sends = outbox.filter { $0.kind == "prompt.submit" && $0.unconfirmed == nil && ($0.receipt == "delivered" || $0.receipt == "pending") }
        var out: [ZeroKitQueuedMessage] = []
        for q in queue {
            if let c = q.commandId {
                if let i = sends.firstIndex(where: { $0.commandId == c }) { sends.remove(at: i); continue }
                out.append(q)
            } else if let i = sends.firstIndex(where: { squash($0.text ?? "") == squash(q.text) && !q.text.isEmpty }) {
                sends.remove(at: i)
            } else {
                out.append(q)
            }
        }
        return out
    }
}
