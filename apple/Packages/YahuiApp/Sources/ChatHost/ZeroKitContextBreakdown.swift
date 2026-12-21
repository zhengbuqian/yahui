import AppState
import Foundation
import Observation

/// The agent's context breakdown (`info.context.breakdown`, 03.03 §7.2.1): its content read when the ring's
/// popover opens, and the report in the words the popover shows (the reading's head, the bar, a row per category,
/// the detail lists, "As of …"), the same on every platform.
enum ZeroKitContextBreakdown {
    /// What a read of a breakdown's content gave.
    enum Read {
        case loading
        /// The report (a `ContextBreakdown` object).
        case ready([String: Any])
        /// Not read: `gone`, the content is no longer there.
        case failed(gone: Bool)
    }

    /// The most read of one breakdown.
    static let readMax: UInt64 = 4 * 1024 * 1024

    /// One read of a content: its bytes from `offset`, at most `maxBytes`.
    typealias Reader = @MainActor (_ offset: UInt64, _ maxBytes: UInt64) async throws -> (data: Data, nextOffset: UInt64, eof: Bool)

    /// Reads the content of `ref` in as many reads as it takes (at most `readMax`) and parses it.
    @MainActor static func read(_ ref: ZeroKitChatTimeline.ContextBreakdownRef, _ reader: Reader) async -> Read {
        var full = Data()
        var offset: UInt64 = 0
        do {
            while true {
                let r = try await reader(offset, ref.size > offset ? ref.size - offset : 1)
                full.append(r.data)
                // Longer than one read: the rest from where this one stopped.
                guard !r.eof, r.nextOffset > offset, r.nextOffset < ref.size, UInt64(full.count) < readMax else { break }
                offset = r.nextOffset
            }
        } catch let e as ChatSendError {
            return .failed(gone: e.contentGone)
        } catch {
            return .failed(gone: false)
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: full)) as? [String: Any], obj["categories"] is [Any] else {
            return .failed(gone: false)
        }
        return .ready(obj)
    }

    // MARK: - Words

    /// The kinds a category's colour is known for; any other is `other`.
    static let kinds: Set<String> = ["system_prompt", "system_tools", "mcp_tools", "agents", "memory", "skills", "messages",
                                     "autocompact_buffer", "free", "other"]
    /// The room left in the context (in the bar after the counted categories).
    static let room: Set<String> = ["free", "autocompact_buffer"]
    /// The detail lists: the report's field, its heading, what a row's `count` counts.
    static let groups: [(key: String, head: String, unit: String?)] = [
        ("memory_files", "Memory files", nil), ("skills", "Skills", nil), ("agents", "Custom agents", nil),
        ("mcp_tools", "MCP tools", nil), ("mcp_servers", "Deferred MCP tools", "tools"),
    ]

    static func kind(_ k: Any?) -> String { (k as? String).map { kinds.contains($0) ? $0 : "other" } ?? "other" }

    /// One decimal at most, without a trailing ".0".
    private static func oneDecimal(_ x: Double) -> String {
        let r = (x * 10).rounded() / 10
        return r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r)
    }

    /// Tokens as the agent rounds them: "476", "1.8k", "228.3k", "1.2M".
    static func tokens(_ n: Double) -> String {
        n >= 999_950 ? oneDecimal(n / 1e6) + "M" : n >= 1000 ? oneDecimal(n / 1000) + "k" : String(Int(n))
    }

    static func percent(_ p: Double) -> String { oneDecimal(p) + "%" }

    private static func number(_ v: Any?) -> Double? {
        guard let n = v as? NSNumber, !(v is Bool), n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }

    /// "N% used" and used / window (`est`: "~" before a derived window), or used alone; nil without a reading.
    static func head(used: Double?, window: Double?, est: String) -> [String: Any]? {
        if let used, let window, window > 0 {
            let p = used / window * 100
            return ["head": "\(p > 0 && p < 1 ? "<1" : String(Int(p.rounded())))% used", "amount": "\(tokens(used)) / \(est)\(tokens(window))"]
        }
        return used.map { ["head": "\(tokens($0)) used", "amount": NSNull()] }
    }

    /// When the agent reported it: "just now", "5 min ago", "2 h ago", else its date and time ("Dec 1, 10:05").
    static func ago(_ iso: String?, now: Date) -> String {
        guard let iso, let t = date(iso) else { return "" }
        let m = Int((now.timeIntervalSince(t) / 60).rounded(.down))
        if m < 1 { return "just now" }
        if m < 60 { return "\(m) min ago" }
        if m < 24 * 60 { return "\(m / 60) h ago" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d, HH:mm"
        return f.string(from: t)
    }

    static func date(_ iso: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: iso) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: iso)
    }

    /// The report as the popover draws it: `top` (the report's own total and window, else the reading's), the bar
    /// (the counted categories, then the room, and the rest of the window), the rows (`part`: counted, room,
    /// deferred) and the detail lists. A memory file is named from the working folder, the home as "~".
    static func parts(_ d: [String: Any], used: Int?, window: Int?, windowEstimated: Bool, cwd: String?, home: String?) -> [String: Any] {
        let cats = (d["categories"] as? [[String: Any]] ?? []).filter { number($0["tokens"]) != nil }
        let usedN = number(d["used_tokens"]) ?? used.map(Double.init)
        let winN = number(d["window_tokens"]) ?? window.map(Double.init)
        let est = d["window_tokens"] == nil && windowEstimated ? "~" : ""
        let deferred = { (x: [String: Any]) in x["deferred"] as? Bool == true }
        let counted = cats.filter { !deferred($0) && !room.contains(kind($0["kind"])) }
        let roomCats = cats.filter { !deferred($0) && room.contains(kind($0["kind"])) }
        let later = cats.filter(deferred)
        let inBar = counted + roomCats
        let sum = inBar.reduce(0) { $0 + (number($1["tokens"]) ?? 0) }
        let win = winN ?? 0
        let full = win > 0 ? win : sum
        func pct(_ x: [String: Any]) -> String {
            if deferred(x) { return "—" }
            if let p = number(x["percent"]) { return percent(p) }
            return win > 0 ? percent((number(x["tokens"]) ?? 0) / win * 100) : ""
        }
        func row(_ part: String) -> ([String: Any]) -> [String: Any] {
            { x in ["kind": kind(x["kind"]), "label": x["label"].map { "\($0)" } ?? "", "tokens": tokens(number(x["tokens"]) ?? 0),
                    "percent": pct(x), "part": part] }
        }
        var lists: [[String: Any]] = []
        for g in groups {
            let list = (d[g.key] as? [[String: Any]] ?? []).filter { $0["name"] != nil && !($0["name"] is NSNull) }
            guard !list.isEmpty else { continue }
            let count = list.reduce(0) { $0 + Int(number($1["count"]) ?? 1) }
            lists.append(["key": g.key, "head": g.head, "count": count, "rows": list.map { r -> [String: Any] in
                let name = "\(r["name"]!)"
                let n = number(r["count"]).map { String(Int($0)) + (g.unit.map { " " + $0 } ?? "") } ?? ""
                return ["name": g.key == "memory_files" ? display(relative(name, cwd), home) : name,
                        "source": [r["source"] as? String ?? "", n].filter { !$0.isEmpty }.joined(separator: " · "),
                        "tokens": tokens(number(r["tokens"]) ?? 0)]
            }])
        }
        let bar: Any = full > 0 && !inBar.isEmpty
            ? ["segs": inBar.filter { (number($0["tokens"]) ?? 0) > 0 }.map { ["kind": kind($0["kind"]), "tokens": number($0["tokens"]) ?? 0] },
               "rest": full > sum ? full - sum : 0] as [String: Any]
            : NSNull()
        return ["top": head(used: usedN, window: winN, est: est) ?? NSNull(), "bar": bar,
                "rows": counted.map(row("counted")) + roomCats.map(row("room")) + later.map(row("deferred")), "groups": lists]
    }

    /// `path` from the working folder when it is inside it.
    static func relative(_ path: String, _ cwd: String?) -> String {
        guard let cwd, !cwd.isEmpty, path.hasPrefix(cwd + "/") else { return path }
        return String(path.dropFirst(cwd.count + 1))
    }

    /// `path` with the machine's home as "~".
    static func display(_ path: String, _ home: String?) -> String {
        guard let home, !home.isEmpty, path.hasPrefix(home) else { return path }
        return "~" + path.dropFirst(home.count)
    }
}

/// Loads and formats `info.context.breakdown` for the context popover.
@MainActor @Observable
final class ZeroKitContextBreakdownModel {
    struct CategoryRow: Equatable, Identifiable {
        var id: String { "\(part):\(kind):\(label)" }
        let kind: String
        let label: String
        let tokens: Int
        let percentText: String
        let part: String // "counted", "room", "deferred"
    }

    struct DetailGroup: Equatable, Identifiable {
        var id: String { key }
        let key: String
        let title: String
        let rows: [DetailRow]
    }

    struct DetailRow: Equatable, Identifiable {
        var id: String { "\(name)|\(source ?? "")" }
        let name: String
        let source: String?
        let tokens: Int
    }

    private(set) var isLoading = false
    private(set) var errorText: String?
    private(set) var categories: [CategoryRow] = []
    private(set) var groups: [DetailGroup] = []
    private(set) var estimated = false

    @ObservationIgnored private var loadedKey: String?
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    func loadIfNeeded(ref: ZeroKitChatTimeline.ContextBreakdownRef?, windowTokens: Int?, session: ChatSession?) {
        guard let ref, let session else { return }
        let key = "\(ref.contentId)@\(ref.version)"
        if key == loadedKey && (!categories.isEmpty || isLoading) { return }
        loadedKey = key
        isLoading = true
        errorText = nil
        loadTask?.cancel()
        loadTask = Task { @MainActor [weak self] in
            let read = await ZeroKitContextBreakdown.read(ref) { offset, maxBytes in
                let r = try await session.readContent(id: ref.contentId, version: ref.version, size: ref.size, offset: offset, maxBytes: maxBytes)
                return (r.data, r.nextOffset, r.eof)
            }
            guard let self, !Task.isCancelled else { return }
            self.isLoading = false
            switch read {
            case .ready(let obj): self.parse(obj, fallbackWindow: windowTokens)
            case .failed(let gone): self.errorText = gone ? "No longer available" : "Couldn't load it"
            case .loading: break
            }
        }
    }

    private func parse(_ obj: [String: Any], fallbackWindow: Int?) {
        guard let rawCats = obj["categories"] as? [[String: Any]] else {
            errorText = "Unreadable breakdown"
            return
        }
        estimated = (obj["estimated"] as? Bool) ?? false
        let win = (obj["window_tokens"] as? Int) ?? fallbackWindow ?? 0
        var parsedCats: [CategoryRow] = []
        for c in rawCats {
            guard let tokens = c["tokens"] as? Int else { continue }
            let kind = (c["kind"] as? String) ?? "other"
            let label = (c["label"] as? String) ?? kind
            let deferred = (c["deferred"] as? Bool) ?? false
            let part = deferred ? "deferred" : ((kind == "free" || kind == "autocompact_buffer") ? "room" : "counted")
            let pct: String
            if deferred {
                pct = "—"
            } else if let p = c["percent"] as? Double {
                pct = String(format: "%.1f%%", p)
            } else if win > 0 {
                pct = String(format: "%.1f%%", Double(tokens) / Double(win) * 100.0)
            } else {
                pct = ""
            }
            parsedCats.append(CategoryRow(kind: kind, label: label, tokens: tokens, percentText: pct, part: part))
        }
        categories = parsedCats

        var nextGroups: [DetailGroup] = []
        for g in ZeroKitContextBreakdown.groups {
            guard let arr = obj[g.key] as? [[String: Any]], !arr.isEmpty else { continue }
            let rows = arr.compactMap { r -> DetailRow? in
                guard let name = r["name"] as? String else { return nil }
                return DetailRow(name: name, source: r["source"] as? String, tokens: (r["tokens"] as? Int) ?? 0)
            }
            if !rows.isEmpty {
                nextGroups.append(DetailGroup(key: g.key, title: g.head, rows: rows))
            }
        }
        groups = nextGroups
    }

    static func formatTokens(_ n: Int) -> String {
        if n >= 999_500 { return String(format: "%.1fM", Double(n) / 1_000_000.0) }
        if n >= 1000 { return String(format: "%.1fk", Double(n) / 1000.0) }
        return "\(n)"
    }
}
