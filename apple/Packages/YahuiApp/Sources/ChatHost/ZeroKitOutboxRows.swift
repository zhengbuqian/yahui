import AppState
import Foundation

/// Which entries of this client's outbox the transcript draws as rows at its end (03.03 §9 "Where the GUI draws
/// an entry"), decided by the entry's `kind`, `receipt`, `queue`, `unconfirmed` and command id, and by the record:
/// - the composer's own send is drawn in the composer only, never here;
/// - a prompt is drawn until the record shows it: a delivered, confirmed prompt the agent does not hold leaves once
///   a user message recorded after it was first seen has its text; one the agent holds (`queued`, `steer`) stays;
/// - any other command is drawn only while its result is unknown, unconfirmed or refused (a refused answer too:
///   the request's card here does not say the refusal); a refused `agent.verify_session` is not (the session
///   warning's line says why).
/// Layout and drawing both take the rows from here, so they cannot disagree.
public enum ZeroKitOutboxRows {
    /// The composer's own send: its command once the receipt names it, else (before the receipt) the prompt
    /// entries that were not in the outbox when it was sent.
    public enum Own: Equatable, Sendable {
        case command(String)
        case before(Set<String>)
    }

    /// The entries drawn, in outbox order. `recorded`: command ids of delivered prompts the record already shows.
    public static func rows(_ outbox: [OutboxEntryValue], own: Own?, recorded: Set<String> = []) -> [OutboxEntryValue] {
        outbox.filter { drawn($0, own: own, recorded: recorded.contains($0.commandId)) }
    }

    static func drawn(_ o: OutboxEntryValue, own: Own?, recorded: Bool) -> Bool {
        if o.kind == "agent.verify_session" && o.receipt == "refused" { return false }
        if isOwn(o, own) { return false }
        if o.kind != "prompt.submit" {
            return o.unconfirmed != nil || o.receipt == "unknown" || o.receipt == "refused"
        }
        if held(o) { return true }
        return !(o.receipt == "delivered" && o.unconfirmed == nil && recorded)
    }

    static func isOwn(_ o: OutboxEntryValue, _ own: Own?) -> Bool {
        switch own {
        case .command(let id)?: return o.commandId == id
        case .before(let earlier)?: return o.kind == "prompt.submit" && !earlier.contains(o.commandId)
        case nil: return false
        }
    }

    /// A delivered, confirmed prompt the agent holds (`queue`: `queued` or `steer`).
    static func held(_ o: OutboxEntryValue) -> Bool {
        o.kind == "prompt.submit" && o.receipt == "delivered" && o.unconfirmed == nil && (o.queue == "queued" || o.queue == "steer")
    }

    /// The delivered, confirmed prompts not held whose text a user message shows that was recorded after the send
    /// was first seen. `after`: per command id, the last item's position then (nil: the record was empty); a send
    /// without a mark is not matched. `entries` in position order.
    public static func recorded(_ outbox: [OutboxEntryValue], entries: [ZeroKitChatTimeline.Entry],
                                after: [String: ZeroKitChatTimeline.PositionKey?]) -> Set<String> {
        var out: Set<String> = []
        for o in outbox where o.kind == "prompt.submit" && o.receipt == "delivered" && o.unconfirmed == nil && !held(o) {
            guard let mark = after[o.commandId] else { continue }
            let want = squash(o.text ?? "")
            guard !want.isEmpty else { continue }
            for e in entries.reversed() {
                if let mark, e.positionKey <= mark { break }
                guard case .userMessage = e.kind else { continue }
                if squash(e.rawMarkdown ?? "") == want { out.insert(o.commandId); break }
            }
        }
        return out
    }

    /// White space runs as one space, none at the ends.
    static func squash(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
