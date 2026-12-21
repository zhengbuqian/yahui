import AppState
import Foundation

/// Platform-independent timeline model and incremental protocol parser for the experimental
/// ZeroKit chat renderer. Consumes `ChatPush` events from `ChatSession` without touching
/// the existing Web Chat DOM or `Resources/Chat/`.
public final class ZeroKitChatTimeline {
    public struct DiffFileEntry: Equatable, Sendable {
        public let path: String
        public let op: String
        public let added: Int?
        public let removed: Int?
        public let diffLines: [String]
    }

    public static let userLongLines = 20
    public static let userPreviewLines = 8

    public enum EntryKind: Equatable, Sendable {
        case userMessage(
            blocks: [ZeroKitMarkdown.Block],
            previewBlocks: [ZeroKitMarkdown.Block]?,
            totalLines: Int,
            attachments: [String]
        )
        case assistantMessage(blocks: [ZeroKitMarkdown.Block], phase: String?, streaming: Bool, authorName: String?)
        case workRun(
            lastPosition: String,
            toolCalls: Int,
            reasoning: Int,
            messages: Int,
            filesChanged: Int,
            addedLines: Int,
            removedLines: Int
        )
        case toolCall(
            name: String,
            toolKind: String,
            state: String,
            summary: String,
            command: String?,
            exitCode: Int?,
            outputLines: [String],
            diffFiles: [DiffFileEntry],
            images: [ZeroKitMarkdown.ImageSource],
            error: String?,
            durationMs: Int?,
            head: Bool
        )
        case reasoning(subject: String?, visibility: String, lines: [String], durationMs: Int?, streaming: Bool, head: Bool)
        case statusEvent(badge: String, title: String, detail: String?, isError: Bool)
    }

    public struct PositionKey: Comparable, Equatable, Sendable {
        public let numeric: UInt64?
        public let raw: String

        public init(_ raw: String) {
            self.raw = raw
            if !raw.isEmpty, raw.utf8.count <= 19, raw.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
               let val = UInt64(raw) {
                self.numeric = val
            } else {
                self.numeric = nil
            }
        }

        public static func < (lhs: PositionKey, rhs: PositionKey) -> Bool {
            if let ln = lhs.numeric, let rn = rhs.numeric {
                return ln < rn
            }
            return ZeroKitChatTimeline.comparePosition(lhs.raw, rhs.raw) == .orderedAscending
        }
    }

    public struct Entry: Equatable, Sendable, Identifiable {
        public let id: String
        public let position: String
        public let positionKey: PositionKey
        public let revision: String
        public let turnId: String?
        public let createdAt: String?
        public let kind: EntryKind

        public init(id: String, position: String, revision: String, turnId: String?, createdAt: String?, kind: EntryKind) {
            self.id = id
            self.position = position
            self.positionKey = PositionKey(position)
            self.revision = revision
            self.turnId = turnId
            self.createdAt = createdAt
            self.kind = kind
        }

        public var isWorkMember: Bool {
            switch kind {
            case .toolCall, .reasoning: return true
            case .statusEvent(let badge, _, _, _): return badge == "Peer"
            default: return false
            }
        }
    }

    public struct SettingChip: Equatable, Sendable {
        public let category: String
        public let label: String
    }

    public struct PendingRequestOption: Equatable, Sendable {
        public let id: String
        public let label: String
        public let kind: String?
        public let takesText: Bool
    }

    public struct PendingRequest: Equatable, Sendable, Identifiable {
        public let id: String
        public let kind: String
        public let title: String
        public let summary: String?
        public let options: [PendingRequestOption]
    }

    public struct HeaderState: Equatable, Sendable {
        public var title: String?
        public var cwd: String?
        public var branch: String?
        public var hasMore: Bool = false
        public var indexState: String = "ready"
        public var isWorking: Bool = false
        public var activityLabel: String?
        public var settings: [SettingChip] = []
        public var usedTokens: Int?
        public var windowTokens: Int?
        public var windowEstimated: Bool = false
        public var requests: [PendingRequest] = []
    }

    public struct DisplayRow: Identifiable, Equatable, Sendable {
        public let entry: Entry
        public let indented: Bool
        public let isExpanded: Bool
        public let isLoading: Bool

        public var id: String { entry.id }
    }

    public private(set) var header = HeaderState()
    public private(set) var itemsById: [String: Entry] = [:]
    public private(set) var orderedEntries: [Entry] = []
    private var entryIndexById: [String: Int] = [:]
    private var cachedVisibleRows: [DisplayRow]? = nil
    public private(set) var outbox: [OutboxEntryValue] = []
    public private(set) var composer = ComposerState(mode: "send", canSend: false)
    public private(set) var isLoadingEarlier = false
    public private(set) var loadError: String?
    public private(set) var closedReason: String?

    public private(set) var expandedWorkIds: Set<String> = []
    public private(set) var expandedItemIds: Set<String> = []
    public private(set) var loadingItemIds: Set<String> = []
    public private(set) var mermaidShowSourceIds: Set<String> = []
    public private(set) var revisionCounter: UInt64 = 0

    public init() {}

    public func bumpLayoutRevision() {
        revisionCounter &+= 1
    }

    public func toggleMermaidSource(_ key: String) {
        if mermaidShowSourceIds.contains(key) {
            mermaidShowSourceIds.remove(key)
        } else {
            mermaidShowSourceIds.insert(key)
        }
        revisionCounter &+= 1
    }

    public func invalidateVisibleRows() {
        cachedVisibleRows = nil
    }

    public func apply(_ push: ChatPush) {
        switch push {
        case .reset:
            revisionCounter &+= 1
            header = HeaderState()
            itemsById.removeAll()
            orderedEntries.removeAll()
            entryIndexById.removeAll()
            invalidateVisibleRows()
            outbox.removeAll()
            loadError = nil
            closedReason = nil
            loadingItemIds.removeAll()

        case let .apply(headerJSON, upserts, removed):
            revisionCounter &+= 1
            closedReason = nil
            parseHeader(headerJSON)
            var needsFullSort = !removed.isEmpty
            for id in removed {
                itemsById.removeValue(forKey: id)
                loadingItemIds.remove(id)
            }
            for raw in upserts {
                if let entry = Self.parseItem(raw) {
                    let old = itemsById[entry.id]
                    itemsById[entry.id] = entry
                    loadingItemIds.remove(entry.id)
                    if !needsFullSort,
                       let old,
                       old.position == entry.position,
                       let idx = entryIndexById[entry.id],
                       idx < orderedEntries.count,
                       orderedEntries[idx].id == entry.id {
                        orderedEntries[idx] = entry
                    } else {
                        needsFullSort = true
                    }
                }
            }
            if needsFullSort {
                rebuildOrder()
            }
            if !removed.isEmpty || !upserts.isEmpty {
                invalidateVisibleRows()
            }

        case let .loading(on, error):
            if isLoadingEarlier != on || loadError != error {
                isLoadingEarlier = on
                loadError = error
                revisionCounter &+= 1
            }

        case .outbox(let entries):
            if outbox != entries {
                outbox = entries
                revisionCounter &+= 1
            }

        case .composer(let state):
            composer = state

        case .closed(let reason):
            if closedReason != reason {
                closedReason = reason
                revisionCounter &+= 1
            }
        }
    }

    public func setLoading(_ id: String, loading: Bool) {
        if loading {
            guard loadingItemIds.insert(id).inserted else { return }
        } else {
            guard loadingItemIds.remove(id) != nil else { return }
        }
        invalidateVisibleRows()
        revisionCounter &+= 1
    }

    public func toggleWorkExpanded(_ id: String) -> Bool {
        invalidateVisibleRows()
        if expandedWorkIds.contains(id) {
            expandedWorkIds.remove(id)
            revisionCounter &+= 1
            return false
        } else {
            expandedWorkIds.insert(id)
            revisionCounter &+= 1
            return true
        }
    }

    public func toggleItemExpanded(_ id: String) -> Bool {
        invalidateVisibleRows()
        if expandedItemIds.contains(id) {
            expandedItemIds.remove(id)
            revisionCounter &+= 1
            return false
        } else {
            expandedItemIds.insert(id)
            revisionCounter &+= 1
            return true
        }
    }

    /// Returns the flattened list of rows currently visible in the transcript:
    /// `work` runs group their member work items (`[work.position, work.lastPosition]`),
    /// hiding them while collapsed and showing them indented when expanded.
    public func visibleRows() -> [DisplayRow] {
        if let cached = cachedVisibleRows {
            return cached
        }
        var workRanges: [(id: String, start: PositionKey, end: PositionKey, expanded: Bool)] = []
        for e in orderedEntries {
            if case .workRun(let lastPos, _, _, _, _, _, _) = e.kind {
                workRanges.append((e.id, e.positionKey, PositionKey(lastPos), expandedWorkIds.contains(e.id)))
            }
        }

        var rows: [DisplayRow] = []
        rows.reserveCapacity(orderedEntries.count)
        var wIdx = 0
        for entry in orderedEntries {
            if case .workRun = entry.kind {
                rows.append(DisplayRow(
                    entry: entry,
                    indented: false,
                    isExpanded: expandedWorkIds.contains(entry.id),
                    isLoading: loadingItemIds.contains(entry.id)
                ))
                continue
            }

            if entry.isWorkMember {
                while wIdx < workRanges.count && workRanges[wIdx].end < entry.positionKey {
                    wIdx += 1
                }
                var ownerExpanded: Bool? = nil
                if wIdx < workRanges.count && workRanges[wIdx].start <= entry.positionKey {
                    var scan = wIdx
                    while scan < workRanges.count && workRanges[scan].start <= entry.positionKey {
                        if entry.positionKey <= workRanges[scan].end {
                            ownerExpanded = workRanges[scan].expanded
                            break
                        }
                        scan += 1
                    }
                }
                if let expanded = ownerExpanded {
                    if !expanded {
                        continue
                    }
                    rows.append(DisplayRow(
                        entry: entry,
                        indented: true,
                        isExpanded: expandedItemIds.contains(entry.id),
                        isLoading: loadingItemIds.contains(entry.id)
                    ))
                    continue
                }
            }

            let defaultExpanded: Bool
            if case .toolCall(_, _, let state, _, _, _, _, _, _, _, _, let head) = entry.kind {
                defaultExpanded = !head && (state == "running" || state == "preparing" || expandedItemIds.contains(entry.id))
            } else {
                defaultExpanded = expandedItemIds.contains(entry.id)
            }
            rows.append(DisplayRow(
                entry: entry,
                indented: false,
                isExpanded: defaultExpanded,
                isLoading: loadingItemIds.contains(entry.id)
            ))
        }
        cachedVisibleRows = rows
        return rows
    }

    public static func plainText(for entry: Entry) -> String {
        switch entry.kind {
        case .userMessage(let blocks, _, _, _):
            return blocks.map(\.plainText).joined(separator: "\n\n")
        case .assistantMessage(let blocks, _, _, _):
            return blocks.map(\.plainText).joined(separator: "\n\n")
        case .workRun(_, let tools, let reasoning, _, let files, let add, let rem):
            var parts = ["\(tools) tool \(tools == 1 ? "call" : "calls")"]
            if reasoning > 0 { parts.append("\(reasoning) thinking") }
            if files > 0 { parts.append("\(files) files (+\(add) -\(rem))") }
            return parts.joined(separator: " · ")
        case .toolCall(let name, _, let state, let summary, let cmd, _, let out, let diffs, _, let err, _, _):
            var lines = ["\(name) [\(state)] \(summary)".trimmingCharacters(in: .whitespaces)]
            if let cmd, !cmd.isEmpty { lines.append("$ \(cmd)") }
            lines.append(contentsOf: out)
            for f in diffs {
                lines.append("\(f.op) \(f.path)")
                lines.append(contentsOf: f.diffLines)
            }
            if let err, !err.isEmpty { lines.append("error: \(err)") }
            return lines.joined(separator: "\n")
        case .reasoning(let subject, _, let lines, _, _, _):
            let head = subject.map { "Thinking: \($0)" } ?? "Thinking"
            return ([head] + lines).joined(separator: "\n")
        case .statusEvent(let badge, let title, let detail, _):
            return [badge, title, detail].compactMap { $0 }.joined(separator: " · ")
        }
    }

    // MARK: - Ordering

    public static func comparePosition(_ a: String, _ b: String) -> ComparisonResult {
        if a == b { return .orderedSame }
        let aDigits = !a.isEmpty && a.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
        let bDigits = !b.isEmpty && b.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
        if aDigits && bDigits {
            let ta = a.drop(while: { $0 == "0" })
            let tb = b.drop(while: { $0 == "0" })
            if ta.count != tb.count {
                return ta.count < tb.count ? .orderedAscending : .orderedDescending
            }
            if ta != tb {
                return ta < tb ? .orderedAscending : .orderedDescending
            }
            return .orderedSame
        }
        return a.compare(b)
    }

    private func rebuildOrder() {
        orderedEntries = itemsById.values.sorted { lhs, rhs in
            if lhs.positionKey != rhs.positionKey {
                return lhs.positionKey < rhs.positionKey
            }
            return lhs.id < rhs.id
        }
        entryIndexById.removeAll(keepingCapacity: true)
        for (i, entry) in orderedEntries.enumerated() {
            entryIndexById[entry.id] = i
        }
    }

    // MARK: - Header Parsing

    private func parseHeader(_ raw: String) {
        guard !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              !obj.isEmpty else { return }

        if let t = obj["title"] as? String { header.title = t }
        if let hm = obj["has_more"] as? Bool { header.hasMore = hm }
        if let idx = obj["index_state"] as? String { header.indexState = idx }

        if let info = obj["info"] as? [String: Any] {
            if let t = info["title"] as? String { header.title = t }
            if let cwd = info["cwd"] as? String { header.cwd = cwd }
            if let branch = info["branch"] as? String { header.branch = branch }
            if let settings = info["settings"] as? [[String: Any]] {
                header.settings = settings.compactMap { s in
                    guard let cat = s["category"] as? String else { return nil }
                    let label = (s["label"] as? String) ?? (s["value"] as? String) ?? ""
                    return label.isEmpty ? nil : SettingChip(category: cat, label: label)
                }
            }
            if let ctx = info["context"] as? [String: Any] {
                header.usedTokens = ctx["used_tokens"] as? Int
                header.windowTokens = ctx["window_tokens"] as? Int
                header.windowEstimated = (ctx["window_estimated"] as? Bool) ?? false
            }
        }

        if let live = obj["live"] as? [String: Any] {
            if let act = live["activity"] as? [String: Any] {
                let state = act["state"] as? String ?? "idle"
                let fresh = act["freshness"] as? String ?? "live"
                header.isWorking = (state == "working" && fresh != "stale")
                header.activityLabel = (state == "idle") ? nil : state
            } else {
                header.isWorking = false
                header.activityLabel = nil
            }
            if let reqs = live["requests"] as? [[String: Any]] {
                header.requests = reqs.compactMap { r in
                    guard let id = r["id"] as? String else { return nil }
                    let kind = r["kind"] as? String ?? "permission"
                    let title = (r["title"] as? String) ?? kind.capitalized
                    var summary: String?
                    if let subj = r["subject"] as? [String: Any] {
                        if let paths = subj["paths"] as? [String], !paths.isEmpty {
                            summary = paths.joined(separator: ", ")
                        } else if let cmd = subj["command"] as? String {
                            summary = cmd
                        }
                    }
                    let opts = ((r["options"] as? [[String: Any]]) ?? []).compactMap { o -> PendingRequestOption? in
                        guard let oid = o["id"] as? String, let label = o["label"] as? String else { return nil }
                        return PendingRequestOption(
                            id: oid,
                            label: label,
                            kind: o["kind"] as? String,
                            takesText: o["takes_text"] as? Bool ?? false
                        )
                    }
                    return PendingRequest(id: id, kind: kind, title: title, summary: summary, options: opts)
                }
            } else {
                header.requests = []
            }
        } else if obj.keys.contains("live") {
            header.isWorking = false
            header.activityLabel = nil
            header.requests = []
        }
    }

    // MARK: - Item Parsing

    public static func parseItem(_ raw: String) -> Entry? {
        guard let data = raw.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = obj["id"] as? String,
              let position = obj["position"] as? String,
              let kind = obj["kind"] as? String else { return nil }

        let revision = (obj["revision"] as? String) ?? "0"
        let turnId = obj["turn_id"] as? String
        let createdAt = obj["created_at"] as? String
        let isHead = (obj["head"] as? Bool) ?? false

        let bodyKind: EntryKind
        switch kind {
        case "user_message":
            let rawBlocks = obj["blocks"] as? [[String: Any]] ?? []
            let joinedText = rawBlocks
                .filter { ($0["type"] as? String) == "text" }
                .compactMap { bodyText($0["body"]) }
                .joined(separator: "\n\n")
            let lines = joinedText.isEmpty ? [] : joinedText.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            let totalLines = lines.count
            let isLong = totalLines > Self.userLongLines
            let isMarkdown = isLong && Self.looksLikeMarkdown(joinedText)
            let parsed = parseMessageBlocks(rawBlocks, asMarkdown: isMarkdown)
            let previewBlocks: [ZeroKitMarkdown.Block]?
            if isLong {
                let previewText = lines.prefix(Self.userPreviewLines).joined(separator: "\n")
                let previewParsed = parseMessageBlocks(
                    [["type": "text", "body": ["text": previewText]]],
                    asMarkdown: isMarkdown
                )
                previewBlocks = previewParsed.blocks
            } else {
                previewBlocks = nil
            }
            bodyKind = .userMessage(
                blocks: parsed.blocks,
                previewBlocks: previewBlocks,
                totalLines: totalLines,
                attachments: parsed.attachments
            )

        case "assistant_message":
            let parsed = parseMessageBlocks(obj["blocks"] as? [[String: Any]] ?? [], asMarkdown: true)
            let phase = obj["phase"] as? String
            let streaming = (obj["streaming"] as? Bool) ?? false
            let authorName = (obj["author"] as? [String: Any])?["name"] as? String
            bodyKind = .assistantMessage(blocks: parsed.blocks, phase: phase, streaming: streaming, authorName: authorName)

        case "work":
            bodyKind = .workRun(
                lastPosition: (obj["last_position"] as? String) ?? position,
                toolCalls: (obj["tool_calls"] as? Int) ?? 0,
                reasoning: (obj["reasoning"] as? Int) ?? 0,
                messages: (obj["messages"] as? Int) ?? 0,
                filesChanged: (obj["files_changed"] as? Int) ?? 0,
                addedLines: (obj["added_lines"] as? Int) ?? 0,
                removedLines: (obj["removed_lines"] as? Int) ?? 0
            )

        case "tool_call":
            bodyKind = parseToolCall(obj, head: isHead)

        case "reasoning":
            let subject = obj["subject"] as? String
            let vis = (obj["visibility"] as? String) ?? "summary"
            let dur = obj["duration_ms"] as? Int
            let streaming = (obj["streaming"] as? Bool) ?? false
            let text = bodyText(obj["body"]) ?? ""
            let lines = text.isEmpty ? [] : text.components(separatedBy: "\n")
            bodyKind = .reasoning(subject: subject, visibility: vis, lines: lines, durationMs: dur, streaming: streaming, head: isHead)

        case "compaction":
            let st = (obj["state"] as? String) ?? "completed"
            let before = obj["tokens_before"] as? Int
            let after = obj["tokens_after"] as? Int
            let detail = (before != nil && after != nil) ? "\(before!) → \(after!) tokens" : st
            bodyKind = .statusEvent(badge: "Compaction", title: "Context compacted (\(st))", detail: detail, isError: st == "failed")

        case "command":
            let name = (obj["name"] as? String) ?? ""
            let args = (obj["args"] as? String) ?? ""
            let title = [name, args].filter { !$0.isEmpty }.joined(separator: " ")
            bodyKind = .statusEvent(badge: "Command", title: title.isEmpty ? "Command" : title, detail: bodyText(obj["output"]), isError: false)

        case "hook":
            let name = (obj["name"] as? String) ?? (obj["event"] as? String) ?? "Hook"
            let outcome = (obj["outcome"] as? String) ?? "passed"
            bodyKind = .statusEvent(badge: "Hook", title: "\(name) · \(outcome)", detail: bodyText(obj["output"]), isError: outcome == "failed" || outcome == "blocked")

        case "config_change":
            let cat = (obj["category"] as? String) ?? "setting"
            let val = (obj["value"] as? String) ?? ""
            bodyKind = .statusEvent(badge: "Config", title: "\(cat): \(val)", detail: obj["reason"] as? String, isError: false)

        case "notice":
            let level = (obj["level"] as? String) ?? "info"
            let text = (obj["text"] as? String) ?? ""
            bodyKind = .statusEvent(badge: level.capitalized, title: text, detail: obj["source_label"] as? String, isError: level == "error")

        case "recap":
            let text = bodyText(obj["body"]) ?? "Session recap"
            bodyKind = .statusEvent(badge: "Recap", title: text, detail: nil, isError: false)

        case "peer_message":
            let from = ((obj["from"] as? [String: Any])?["name"] as? String) ?? "Agent"
            let detail = bodyText(obj["body"]) ?? (obj["summary"] as? String)
            bodyKind = .statusEvent(badge: "Peer", title: "From \(from)", detail: detail, isError: false)

        case "task_notice":
            let title = (obj["summary"] as? String) ?? (obj["state"] as? String) ?? "Background task"
            bodyKind = .statusEvent(badge: "Task", title: title, detail: nil, isError: false)

        case "request_record":
            let title = (obj["title"] as? String) ?? "Request"
            let decision = ((obj["decision"] as? [String: Any])?["kind"] as? String) ?? (obj["outcome"] as? String)
            bodyKind = .statusEvent(badge: "Decision", title: title, detail: decision, isError: false)

        case "boundary":
            let title = (obj["label"] as? String) ?? (obj["reason"] as? String) ?? "Session boundary"
            bodyKind = .statusEvent(badge: "Boundary", title: title, detail: nil, isError: false)

        case "gap":
            let title = (obj["reason"] as? String) ?? "History gap"
            bodyKind = .statusEvent(badge: "Gap", title: title, detail: nil, isError: true)

        default:
            let title = (obj["label"] as? String) ?? kind
            bodyKind = .statusEvent(badge: "Item", title: title, detail: nil, isError: false)
        }

        return Entry(id: id, position: position, revision: revision, turnId: turnId, createdAt: createdAt, kind: bodyKind)
    }

    private static func parseToolCall(_ obj: [String: Any], head: Bool) -> EntryKind {
        let name = (obj["name"] as? String) ?? "Tool"
        let toolKind = (obj["tool_kind"] as? String) ?? "other"
        let state = (obj["state"] as? String) ?? "unknown"
        let summary = (obj["summary"] as? String) ?? (obj["title"] as? String) ?? ""
        let error = obj["error"] as? String
        let dur = obj["duration_ms"] as? Int

        var command: String?
        var exitCode: Int?
        var diffFiles: [DiffFileEntry] = []
        var outputLines: [String] = []
        var images: [ZeroKitMarkdown.ImageSource] = []

        if let rawImages = obj["images"] as? [[String: Any]] {
            images = rawImages.compactMap { parseImageSource($0) }
        }

        if let disp = obj["display"] as? [String: Any], let dtype = disp["type"] as? String {
            switch dtype {
            case "shell":
                command = disp["command"] as? String
                exitCode = disp["exit_code"] as? Int
            case "diff":
                if let files = disp["files"] as? [[String: Any]] {
                    diffFiles = files.compactMap { f in
                        guard let path = f["path"] as? String else { return nil }
                        let op = (f["op"] as? String) ?? "modify"
                        let added = f["added"] as? Int
                        let removed = f["removed"] as? Int
                        let dText = bodyText(f["diff"]) ?? ""
                        let dLines = dText.isEmpty ? [] : dText.components(separatedBy: "\n")
                        return DiffFileEntry(path: path, op: op, added: added, removed: removed, diffLines: dLines)
                    }
                }
            case "read":
                if let path = disp["path"] as? String, summary.isEmpty {
                    outputLines.append(path)
                }
            case "search":
                if let pat = disp["pattern"] as? String {
                    outputLines.append("pattern: \(pat)")
                }
            default:
                break
            }
        }

        if let outText = bodyText(obj["output"]), !outText.isEmpty {
            let split = outText.components(separatedBy: "\n")
            outputLines.append(contentsOf: split.prefix(120))
            if split.count > 120 {
                outputLines.append("… (\(split.count - 120) more lines)")
            }
        } else if outputLines.isEmpty, diffFiles.isEmpty, images.isEmpty, let inText = bodyText(obj["input"]), !inText.isEmpty {
            outputLines.append(contentsOf: inText.components(separatedBy: "\n").prefix(24))
        }

        return .toolCall(
            name: name,
            toolKind: toolKind,
            state: state,
            summary: summary,
            command: command,
            exitCode: exitCode,
            outputLines: outputLines,
            diffFiles: diffFiles,
            images: images,
            error: error,
            durationMs: dur,
            head: head
        )
    }

    private static func parseImageSource(_ obj: [String: Any]) -> ZeroKitMarkdown.ImageSource? {
        let mime = obj["mime"] as? String
        let name = obj["name"] as? String
        if let path = obj["path"] as? String, !path.isEmpty {
            return .localPath(path: path, mime: mime, name: name ?? (path as NSString).lastPathComponent)
        }
        if let content = obj["content"] as? [String: Any],
           let id = content["id"] as? String,
           let version = content["version"] as? String {
            let size = (content["size"] as? NSNumber)?.uint64Value ?? 0
            return .contentRef(id: id, version: version, size: size, mime: (content["mime"] as? String) ?? mime, name: name)
        }
        return nil
    }

    private static func bodyText(_ raw: Any?) -> String? {
        guard let b = raw as? [String: Any] else { return nil }
        if let t = b["text"] as? String { return t }
        if let p = b["preview"] as? String { return p }
        if let c = b["content"] as? [String: Any], let size = c["size"] as? Int {
            return "[\(size) bytes]"
        }
        return nil
    }

    private static func parseMessageBlocks(_ rawBlocks: [[String: Any]], asMarkdown: Bool) -> (blocks: [ZeroKitMarkdown.Block], attachments: [String]) {
        var blocks: [ZeroKitMarkdown.Block] = []
        var attachments: [String] = []
        for b in rawBlocks {
            let type = b["type"] as? String ?? ""
            switch type {
            case "text":
                if let text = bodyText(b["body"]), !text.isEmpty {
                    if asMarkdown {
                        blocks.append(contentsOf: ZeroKitMarkdown.parse(text, allowHerdr: true))
                    } else {
                        for para in text.components(separatedBy: "\n\n") where !para.isEmpty {
                            for line in para.components(separatedBy: "\n") {
                                blocks.append(.paragraph(inlines: ZeroKitMarkdown.linkifyPlainText(line, allowHerdr: true)))
                            }
                        }
                    }
                }
            case "image":
                let name = (b["name"] as? String) ?? ((b["path"] as? String).map { ($0 as NSString).lastPathComponent }) ?? "Image"
                if let src = parseImageSource(b) {
                    blocks.append(.image(source: src, alt: name))
                } else {
                    attachments.append(name)
                }
            case "file":
                let name = (b["name"] as? String) ?? ((b["path"] as? String).map { ($0 as NSString).lastPathComponent }) ?? type
                attachments.append(name)
            case "mention":
                if let path = b["path"] as? String {
                    blocks.append(.paragraph(inlines: [.text("@\(path)", ZeroKitMarkdown.InlineStyle(isCode: true))]))
                }
            case "paste":
                if let text = bodyText(b["body"]), !text.isEmpty {
                    blocks.append(.codeBlock(language: "paste", lines: Array(text.components(separatedBy: "\n").prefix(60)), isClosed: true))
                }
            case "command":
                let name = (b["name"] as? String) ?? ""
                let args = (b["args"] as? String) ?? ""
                let line = [name, args].filter { !$0.isEmpty }.joined(separator: " ")
                if !line.isEmpty {
                    blocks.append(.paragraph(inlines: [.text(line, ZeroKitMarkdown.InlineStyle(isCode: true))]))
                }
            case "link":
                let uri = (b["uri"] as? String) ?? ""
                let title = (b["title"] as? String) ?? uri
                if !uri.isEmpty {
                    blocks.append(.paragraph(inlines: [.text(title, ZeroKitMarkdown.InlineStyle(target: .link(url: uri)))]))
                }
            default:
                break
            }
        }
        return (blocks, attachments)
    }

    private static let markdownRegexes: [NSRegularExpression] = [
        #"(?m)^ {0,3}#{1,6}[ \t]+\S"#,
        #"(?m)^ {0,3}(?:[-*+]|\d{1,9}[.)])[ \t]+\S[^\n]*\n[ \t]*(?:[-*+]|\d{1,9}[.)])[ \t]+\S"#,
        #"(?m)^ {0,3}(`{3,}|~{3,})[^\n]*\n[\s\S]*?\n {0,3}\1"#,
        #"(?m)^[^\n]*\|[^\n]*\n[ \t]*\|?[ \t]*:?-+:?[ \t]*(?:\|[ \t]*:?-+:?[ \t]*)+\|?[ \t]*$"#,
        #"\*\*[^\s*](?:[^*\n]*[^\s*])?\*\*"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    /// Mirrors `render.js` `looksLikeMarkdown`: long user messages written as Markdown
    /// render with rich headings/lists/code/tables/math when expanded.
    private static func looksLikeMarkdown(_ s: String) -> Bool {
        let len = (s as NSString).length
        let range = NSRange(location: 0, length: len)
        for rx in markdownRegexes {
            if rx.firstMatch(in: s, range: range) != nil {
                return true
            }
        }
        return s.contains("$$") || s.contains("\\[") || s.contains("\\(")
    }
}
