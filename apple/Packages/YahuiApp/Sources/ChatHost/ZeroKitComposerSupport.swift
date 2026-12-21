import AppState
import DesignSystem
import Foundation
import Observation
#if os(macOS)
import AppKit
import SwiftUI
#endif

/// Platform-independent slash command catalog, model/effort chip resolution, and the reasons in words, as the
/// chat page words them (requests.js `REASONS`).
public struct ZeroKitCommandCatalog: Equatable, Sendable {
    public struct CommandItem: Equatable, Sendable, Identifiable {
        public var id: String { text }
        public let text: String
        public let description: String?
        public let argumentHint: String?
        public let origin: String?
        public let provenance: String?
        public let verified: Bool
        public let behavior: String?

        public init(
            text: String,
            description: String? = nil,
            argumentHint: String? = nil,
            origin: String? = nil,
            provenance: String? = nil,
            verified: Bool = false,
            behavior: String? = nil
        ) {
            self.text = text
            self.description = description
            self.argumentHint = argumentHint
            self.origin = origin
            self.provenance = provenance
            self.verified = verified
            self.behavior = behavior
        }

        public var nameWithoutSigil: String {
            if text.hasPrefix("/") || text.hasPrefix("$") {
                return String(text.dropFirst())
            }
            return text
        }
    }

    public struct SettingOption: Equatable, Sendable, Identifiable {
        public var id: String { value }
        public let value: String
        public let label: String
        public let description: String?
        public let efforts: [String]?

        public init(value: String, label: String, description: String? = nil, efforts: [String]? = nil) {
            self.value = value
            self.label = label
            self.description = description
            self.efforts = efforts
        }
    }

    public struct SettingDefinition: Equatable, Sendable {
        public let category: String
        public let switchKind: String?
        public let scope: String?
        public let terminalCommand: String?
        public let options: [SettingOption]

        public init(
            category: String,
            switchKind: String? = nil,
            scope: String? = nil,
            terminalCommand: String? = nil,
            options: [SettingOption] = []
        ) {
            self.category = category
            self.switchKind = switchKind
            self.scope = scope
            self.terminalCommand = terminalCommand
            self.options = options
        }
    }

    public struct CommandMatch: Equatable, Sendable, Identifiable {
        public var id: String { item.text }
        public let item: CommandItem
        public let rank: Int
        public let matchOffset: Int
        public let matchLength: Int
    }

    public struct CommandWarning: Equatable, Sendable {
        public let kind: String
        public let text: String
        public let needsTerminal: Bool
    }

    public struct ResolvedSettingChip: Equatable, Sendable {
        public let category: String
        public let value: String?
        public let label: String
        public let fromLive: Bool
        public let definition: SettingDefinition?
    }

    public enum ChipMenuAction: Equatable, Sendable {
        case none(fixed: Bool)
        case terminal(command: String)
        case menu(options: [SettingOption], current: String?, note: String?, needsFilter: Bool)
    }

    public static let filterThreshold = 10

    public let commands: [CommandItem]
    public let settings: [SettingDefinition]
    public let notes: [String]

    public init(commands: [CommandItem] = [], settings: [SettingDefinition] = [], notes: [String] = []) {
        self.commands = commands
        self.settings = settings
        self.notes = notes
    }

    public static func parse(_ rawJSON: String?) -> ZeroKitCommandCatalog? {
        guard let rawJSON,
              let data = rawJSON.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }

        let cmds = ((obj["commands"] as? [[String: Any]]) ?? []).compactMap { c -> CommandItem? in
            guard let text = c["text"] as? String, !text.isEmpty else { return nil }
            return CommandItem(
                text: text,
                description: c["description"] as? String,
                argumentHint: c["argument_hint"] as? String,
                origin: c["origin"] as? String,
                provenance: c["provenance"] as? String,
                verified: (c["verified"] as? Bool) ?? false,
                behavior: c["behavior"] as? String
            )
        }

        let defs = ((obj["settings"] as? [[String: Any]]) ?? []).compactMap { s -> SettingDefinition? in
            guard let cat = s["category"] as? String else { return nil }
            let opts = ((s["options"] as? [[String: Any]]) ?? []).compactMap { o -> SettingOption? in
                guard let val = o["value"] as? String else { return nil }
                let label = (o["label"] as? String) ?? val
                return SettingOption(
                    value: val,
                    label: label,
                    description: o["description"] as? String,
                    efforts: o["efforts"] as? [String]
                )
            }
            return SettingDefinition(
                category: cat,
                switchKind: s["switch"] as? String,
                scope: s["scope"] as? String,
                terminalCommand: s["terminal_command"] as? String,
                options: opts
            )
        }

        let notes = (obj["notes"] as? [String]) ?? []
        return ZeroKitCommandCatalog(commands: cmds, settings: defs, notes: notes)
    }

    public static func slashQuery(_ draft: String) -> (sigil: Character, word: String)? {
        let trimmedLead = draft.drop { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }
        guard let first = trimmedLead.first, first == "/" || first == "$" else { return nil }
        let rest = trimmedLead.dropFirst()
        if rest.contains(where: { $0.isWhitespace || $0 == "/" }) {
            return nil
        }
        return (first, String(rest).lowercased())
    }

    public func slashMatches(for draft: String, closedFor: String?) -> [CommandMatch]? {
        guard let q = Self.slashQuery(draft) else { return nil }
        if let closedFor, closedFor == draft { return nil }
        let word = q.word
        struct Scored {
            let match: CommandMatch
            let fileRank: Int
            let originalIndex: Int
        }
        var out: [Scored] = []
        for (idx, item) in commands.enumerated() {
            let nameLower = item.nameWithoutSigil.lowercased()
            let rank: Int
            let offset: Int
            if word.isEmpty {
                rank = 0
                offset = -1
            } else if nameLower.hasPrefix(word) {
                rank = 0
                offset = 0
            } else if let r = nameLower.range(of: word) {
                rank = 1
                offset = nameLower.distance(from: nameLower.startIndex, to: r.lowerBound)
            } else if word.count >= 3,
                      let desc = item.description?.lowercased(),
                      desc.contains(word) {
                rank = 2
                offset = -1
            } else {
                continue
            }
            let len = (rank <= 1 && !word.isEmpty && offset >= 0) ? word.count : 0
            let fRank = (item.origin == "builtin") ? 0 : 1
            out.append(Scored(
                match: CommandMatch(item: item, rank: rank, matchOffset: offset, matchLength: len),
                fileRank: fRank,
                originalIndex: idx
            ))
        }
        out.sort { lhs, rhs in
            if lhs.match.rank != rhs.match.rank { return lhs.match.rank < rhs.match.rank }
            if !word.isEmpty && lhs.fileRank != rhs.fileRank { return lhs.fileRank < rhs.fileRank }
            return lhs.originalIndex < rhs.originalIndex
        }
        return out.map(\.match)
    }

    public static func insertion(for item: CommandItem) -> String {
        if let hint = item.argumentHint, !hint.isEmpty {
            return item.text + " "
        }
        return item.text
    }

    public func typedCommand(in draft: String) -> CommandItem? {
        let trimmedLead = draft.drop { $0.isWhitespace }
        guard let first = trimmedLead.first, first == "/" || first == "$" else { return nil }
        let word = String(trimmedLead.prefix { !$0.isWhitespace })
        return commands.first { $0.text == word }
    }

    public func warning(for draft: String, agentName: String) -> CommandWarning? {
        guard let item = typedCommand(in: draft) else { return nil }
        let agent = agentName.isEmpty ? "The agent" : agentName
        switch item.behavior {
        case "session_change":
            return CommandWarning(
                kind: "session",
                text: "\(item.text) moves \(agent) to another session. This chat stays on the session \(agent) started with until \(agent) is restarted.",
                needsTerminal: false
            )
        case "terminal_answer":
            return CommandWarning(
                kind: "terminal_answer",
                text: "\(agent) answers \(item.text) in its terminal",
                needsTerminal: true
            )
        case "picker":
            let rest = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                .dropFirst(item.text.count)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty && item.argumentHint != nil {
                return nil
            }
            return CommandWarning(
                kind: "picker",
                text: "\(item.text) opens a picker in \(agent)'s terminal",
                needsTerminal: true
            )
        default:
            return nil
        }
    }

    public func settingDefinition(for category: String) -> SettingDefinition? {
        settings.first { $0.category == category }
    }

    public func option(in definition: SettingDefinition?, matching value: String?) -> SettingOption? {
        guard let definition, let value, !value.isEmpty else { return nil }
        return definition.options.first { $0.value == value }
            ?? definition.options.first { $0.label == value }
            ?? definition.options.first { $0.value.hasSuffix("/" + value) || value.hasSuffix("/" + $0.value) }
    }

    public func resolvedChip(category: String, header: ZeroKitChatTimeline.HeaderState) -> ResolvedSettingChip? {
        let shown = header.liveSettings.first { $0.category == category }
        let rec = header.infoSettings.first { $0.category == category }
        let s = shown ?? rec
        let def = settingDefinition(for: category)
        guard let s else {
            if let def, def.switchKind == "command", !def.options.isEmpty {
                let fallbackLabel = category == "effort" ? "Effort" : category.capitalized
                return ResolvedSettingChip(category: category, value: nil, label: fallbackLabel, fromLive: false, definition: def)
            }
            return nil
        }
        let matched = option(in: def, matching: s.value ?? s.label)
        let val = matched?.value ?? s.value
        let label = matched?.label ?? s.label
        return ResolvedSettingChip(category: category, value: val, label: label, fromLive: shown != nil, definition: def)
    }

    public func efforts(forModel modelValue: String?) -> [String]? {
        let modelDef = settingDefinition(for: "model")
        return option(in: modelDef, matching: modelValue)?.efforts
    }

    public func effortAfter(newModel: String, currentEffort: String?) -> String? {
        guard let ef = efforts(forModel: newModel), !ef.isEmpty, let currentEffort else { return nil }
        if ef.contains(currentEffort) { return nil }
        let offered = Set((settingDefinition(for: "effort")?.options ?? []).map(\.value))
        return ef.first { offered.contains($0) }
    }

    public func chipAction(
        category: String,
        header: ZeroKitChatTimeline.HeaderState,
        canSet: Bool,
        canType: Bool,
        activeModelValue: String?
    ) -> ChipMenuAction {
        guard let chip = resolvedChip(category: category, header: header), let def = chip.definition else {
            return .none(fixed: false)
        }
        if def.switchKind == "command", !def.options.isEmpty {
            let modelEfforts = (category == "effort") ? efforts(forModel: activeModelValue) : nil
            let filtered = modelEfforts.map { allowed in
                def.options.filter { allowed.contains($0.value) }
            } ?? def.options
            if filtered.isEmpty { return .none(fixed: true) }
            if !canSet { return .none(fixed: false) }
            let note = (def.scope == "default") ? "Also becomes the default for new sessions" : nil
            return .menu(
                options: filtered,
                current: chip.value,
                note: note,
                needsFilter: filtered.count >= Self.filterThreshold
            )
        }
        if let cmd = def.terminalCommand, !cmd.isEmpty, canType {
            return .terminal(command: cmd)
        }
        return .none(fixed: false)
    }

    public static func filterOptions(_ options: [SettingOption], query: String) -> [SettingOption] {
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return options }
        return options.filter { opt in
            let haystack = "\(opt.label) \(opt.value)".lowercased()
            return words.allSatisfy { haystack.contains($0) }
        }
    }

    private static let terminalHelpCodes: Set<String> = [
        "draft_present", "menu_open", "screen_unknown", "at_terminal_prompt",
        "dialog_unreadable", "answer_in_terminal", "text_unsupported",
        "selection_not_confirmed", "request_pending", "session_moved",
        "session_unclear", "session_unverified", "exits_agent"
    ]

    public static func reasonDescription(_ code: String?, agentName: String, fallback: String? = nil) -> (text: String, helpsInTerminal: Bool) {
        let agent = agentName.isEmpty ? "The agent" : agentName
        guard let code, !code.isEmpty else {
            return (fallback ?? "", false)
        }
        let template: String? = switch code {
        case "view_only": "View only on this device"
        case "not_bound": "No agent is bound to this terminal"
        case "binding_changed": "The agent or its session changed"
        case "at_terminal_prompt": "{agent} is waiting at a terminal prompt"
        case "not_working": "{agent} is not working"
        case "status_unknown": "{agent}'s status is unknown"
        case "input_busy": "Sending the previous message…"
        case "outcome_unknown": "An earlier message's result is unknown"
        case "offline": "Offline"
        case "signed_out": "{agent} is signed out"
        case "not_supported": "{agent} doesn't support this"
        case "read_only_child": "Subagents are read-only"
        case "agent_busy": "Can't do this while {agent} is working"
        case "dialog_unreadable": "Answer in the terminal: Yahui can't read this dialog."
        case "not_ready": "{agent} is not ready"
        case "empty_text": "Write a message first"
        case "text_too_large": "The message is over 64 KiB"
        case "control_characters": "The message has control characters"
        case "exits_agent": "Yahui doesn't send commands that quit {agent}: use the terminal"
        case "multiline_unsupported": "{agent} can't take line breaks from here"
        case "session_moved": "{agent} moved to another session in its terminal. This chat shows the session it started with; restart {agent} to follow it"
        case "setting_value_unknown": "{agent} doesn't offer that value"
        case "unreachable": "The machine can't be reached"
        case "panel_not_seen": "{agent} didn't show which session it's in. Look at the terminal: the command may be in its input box"
        case "session_unreadable": "Yahui couldn't read the session on {agent}'s panel. A wider pane may help"
        case "no_match": "{agent} named a session this terminal doesn't hold"
        case "session_unclear": "{agent} has another session open in its terminal besides the one this chat shows, and Yahui can't tell which one takes input. Use the terminal"
        case "session_unverified": "Read-only: without Herdr's integration Yahui can't tell in time if {agent} switched sessions in its terminal. Install it (herdr integration install) and restart {agent} to send from here, or use the terminal"
        case "draft_present": "{agent}'s input box in the terminal has text you haven't sent"
        case "request_pending": "Answer the request above first"
        case "menu_open": "A menu is open in {agent}'s terminal"
        case "screen_unknown": "Yahui doesn't recognise {agent}'s screen right now"
        case "answer_in_terminal": "Answer this in the terminal"
        case "nothing_held": "{agent} holds no queued message now"
        case "request_gone": "Not answered: this dialog is no longer open in the terminal"
        case "request_changed": "Not answered: the terminal shows a different request now. Read it before answering"
        case "option_gone": "Not answered: that choice is no longer offered"
        case "text_unsupported": "This answer needs text: answer it in the terminal"
        case "selection_not_confirmed": "Not answered: Yahui couldn't confirm the choice in the terminal"
        case "answer_differs": "{agent} recorded a different answer than the one chosen. Check the terminal"
        case "not_delivered": "Not answered: it never reached the machine"
        case "not_sent": "Not answered: the connection failed"
        case "first_run_setup": "{agent} shows its first-run setup: finish it in the terminal"
        case "launch_timeout": "{agent} is taking longer than expected to start"
        case "command_not_found": "{agent} wasn't found on this machine"
        case "agent_exited": "{agent} ended: the terminal is back at its shell"
        case "launch_ended": "{agent} is no longer starting in this terminal"
        default: nil
        }
        let resolved = (template ?? fallback ?? code).replacingOccurrences(of: "{agent}", with: agent)
        return (resolved, terminalHelpCodes.contains(code))
    }
}

/// Manages `@file` workspace path autocompletion cleanly across typing edits.
@MainActor @Observable
public final class ZeroKitMentionCompleter {
    public struct Candidate: Equatable, Identifiable, Sendable {
        public var id: String { insertPath }
        public let displayName: String
        public let insertPath: String
        public let isDirectory: Bool

        public init(displayName: String, insertPath: String, isDirectory: Bool) {
            self.displayName = displayName
            self.insertPath = insertPath
            self.isDirectory = isDirectory
        }
    }

    public private(set) var candidates: [Candidate] = []
    public private(set) var isLoading: Bool = false
    public private(set) var activeRange: NSRange?
    public private(set) var activeToken: String?

    @ObservationIgnored private var cache: [String: [FileEntry]] = [:]
    @ObservationIgnored private var fetchTask: Task<Void, Never>?
    @ObservationIgnored private var lastQueryKey: String = ""

    public init() {}

    public nonisolated static func activeMentionRange(in text: String, cursorUTF16: Int) -> (range: NSRange, token: String)? {
        let ns = text as NSString
        let len = ns.length
        let clamped = max(0, min(len, cursorUTF16))
        guard clamped > 0 else { return nil }

        var scan = clamped
        while scan > 0 {
            let ch = ns.character(at: scan - 1)
            if ch == 64 { // '@'
                if scan - 2 >= 0 {
                    let prev = ns.character(at: scan - 2)
                    if let sc = UnicodeScalar(prev), !CharacterSet.whitespacesAndNewlines.contains(sc) {
                        return nil
                    }
                }
                let start = scan - 1
                let tokenStart = scan
                let token = ns.substring(with: NSRange(location: tokenStart, length: clamped - tokenStart))
                if token.contains(where: { $0.isWhitespace }) { return nil }
                return (NSRange(location: start, length: clamped - start), token)
            }
            if let sc = UnicodeScalar(ch), CharacterSet.whitespacesAndNewlines.contains(sc) {
                return nil
            }
            scan -= 1
        }
        return nil
    }

    public func update(
        text: String,
        cursorUTF16: Int,
        closedForToken: String?,
        machineId: String,
        workspaceId: String?,
        filesAPI: (any FilesAPI)?
    ) {
        guard let found = Self.activeMentionRange(in: text, cursorUTF16: cursorUTF16),
              let workspaceId, !workspaceId.isEmpty, let filesAPI else {
            clear()
            return
        }
        if let closedForToken, closedForToken == found.token {
            clear()
            return
        }

        activeRange = found.range
        activeToken = found.token
        let (dir, prefix) = Self.splitToken(found.token)
        let queryKey = "\(machineId)/\(workspaceId)/\(dir)|\(prefix)"
        if queryKey == lastQueryKey && (!candidates.isEmpty || isLoading) {
            return
        }
        lastQueryKey = queryKey

        let cacheKey = "\(machineId)/\(workspaceId)/\(dir)"
        if let cached = cache[cacheKey] {
            isLoading = false
            candidates = Self.filterEntries(cached, dir: dir, prefix: prefix)
            return
        }

        fetchTask?.cancel()
        isLoading = true
        fetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let page = try await filesAPI.filesList(
                    machineId: machineId,
                    scope: .workspace(workspaceId),
                    path: dir,
                    depth: 1,
                    cursor: nil
                )
                guard !Task.isCancelled else { return }
                let entries = page.dirs.first?.entries ?? []
                self.cache[cacheKey] = entries
                if self.cache.count > 48, let firstKey = self.cache.keys.first {
                    self.cache.removeValue(forKey: firstKey)
                }
                if self.activeToken == found.token {
                    self.isLoading = false
                    self.candidates = Self.filterEntries(entries, dir: dir, prefix: prefix)
                }
            } catch {
                guard !Task.isCancelled else { return }
                if self.activeToken == found.token {
                    self.isLoading = false
                    self.candidates = []
                }
            }
        }
    }

    public func clear() {
        fetchTask?.cancel()
        fetchTask = nil
        lastQueryKey = ""
        if !candidates.isEmpty { candidates = [] }
        if isLoading { isLoading = false }
        activeRange = nil
        activeToken = nil
    }

    private static func splitToken(_ token: String) -> (dir: String, prefix: String) {
        guard let slash = token.lastIndex(of: "/") else {
            return ("", token)
        }
        let dir = String(token[..<slash])
        let prefix = String(token[token.index(after: slash)...])
        return (dir, prefix)
    }

    private static func filterEntries(_ entries: [FileEntry], dir: String, prefix: String) -> [Candidate] {
        let lowerPrefix = prefix.lowercased()
        let showHidden = lowerPrefix.hasPrefix(".")
        var matches: [(rank: Int, cand: Candidate)] = []
        for entry in entries {
            if entry.hidden && !showHidden { continue }
            let nameLower = entry.name.lowercased()
            let rank: Int
            if lowerPrefix.isEmpty {
                rank = entry.isDirectory ? 0 : 1
            } else if nameLower.hasPrefix(lowerPrefix) {
                rank = 0
            } else if nameLower.contains(lowerPrefix) {
                rank = 1
            } else {
                continue
            }
            let full = dir.isEmpty ? entry.name : "\(dir)/\(entry.name)"
            matches.append((rank, Candidate(displayName: entry.name, insertPath: full, isDirectory: entry.isDirectory)))
        }
        matches.sort { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            if lhs.cand.isDirectory != rhs.cand.isDirectory { return lhs.cand.isDirectory }
            return lhs.cand.displayName.localizedStandardCompare(rhs.cand.displayName) == .orderedAscending
        }
        return Array(matches.prefix(24).map(\.cand))
    }
}

#if os(macOS)
/// Shared attachment manager backed by `ChatAttachmentDrafts.shared` so attachment chips
/// seamlessly persist across conversation switches and Web <-> ZeroKit transitions.
@MainActor @Observable
final class ZeroKitAttachmentManager {
    private(set) var chips: [AttachmentChip] = []
    private(set) var draftKey: String = ""
    @ObservationIgnored var onUploadsSettled: (() -> Void)?

    var hasUploading: Bool {
        chips.contains { $0.state == "preparing" || $0.state == "uploading" }
    }

    var hasFailed: Bool {
        chips.contains { $0.state == "failed" }
    }

    func sync(draftKey: String) {
        self.draftKey = draftKey
        chips = ChatAttachmentDrafts.shared.chips[draftKey] ?? []
    }

    func pickFiles(window: NSWindow?, session: ChatSession?) -> String? {
        guard session?.attachmentPolicy != nil else { return "This agent takes no attachments" }
        if let paths = ChatTestHooks.pickPaths {
            ChatTestHooks.pickPaths = nil
            for p in paths { addFile(path: p, session: session) }
            return nil
        }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = "Attach"
        let done: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
            guard resp == .OK, let self else { return }
            for u in panel.urls {
                self.addFile(path: u.path, session: session)
            }
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: done)
        } else {
            done(panel.runModal())
        }
        return nil
    }

    func addFile(path: String, session: ChatSession?) {
        guard let s = session, let policy = s.attachmentPolicy else { return }
        let key = draftKey
        let url = URL(fileURLWithPath: path)
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.uint64Value ?? 0
        let name = url.lastPathComponent
        let list = ChatAttachmentDrafts.shared.chips[key] ?? []
        if let why = AttachmentLimits.refusal(size: size, count: list.filter { $0.state != "failed" }.count, policy: policy) {
            appendFailure(name: name, size: size, error: why, draftKey: key)
            return
        }
        var thumb: String?
        let mime = ChatWebController.mime(url.pathExtension)
        if mime.hasPrefix("image/"), size <= 3 * 1024 * 1024, let d = try? Data(contentsOf: url) {
            thumb = "data:\(mime);base64," + d.base64EncodedString()
        }
        do {
            let up = try s.attachFile(path: path)
            startUpload(up, name: name, size: size, mime: mime, thumb: thumb, path: path, data: nil, draftKey: key)
        } catch {
            appendFailure(name: name, size: size, error: AttachmentLimits.text((error as? ChatSendError)?.code ?? "failed"), draftKey: key)
        }
    }

    func addBytes(name: String, mime: String?, data: Data, session: ChatSession?) {
        guard let s = session, let policy = s.attachmentPolicy else { return }
        let key = draftKey
        let size = UInt64(data.count)
        let list = ChatAttachmentDrafts.shared.chips[key] ?? []
        if let why = AttachmentLimits.refusal(size: size, count: list.filter { $0.state != "failed" }.count, policy: policy) {
            appendFailure(name: name, size: size, error: why, draftKey: key)
            return
        }
        let m = mime ?? ChatWebController.mime((name as NSString).pathExtension)
        let thumb = m.hasPrefix("image/") && data.count <= 3 * 1024 * 1024 ? "data:\(m);base64," + data.base64EncodedString() : nil
        do {
            let up = try s.attachBytes(name: name, data: data)
            startUpload(up, name: name, size: size, mime: m, thumb: thumb, path: nil, data: data, draftKey: key)
        } catch {
            appendFailure(name: name, size: size, error: AttachmentLimits.text((error as? ChatSendError)?.code ?? "failed"), draftKey: key)
        }
    }

    func remove(_ id: String) {
        let key = draftKey
        var list = ChatAttachmentDrafts.shared.chips[key] ?? []
        if let c = list.first(where: { $0.id == id }) {
            c.task?.cancel()
            if c.state != "ready" { c.upload?.cancel() }
            list.removeAll { $0.id == id }
            ChatAttachmentDrafts.shared.chips[key] = list
            chips = list
        }
    }

    func retry(_ id: String, session: ChatSession?) {
        guard let c = chips.first(where: { $0.id == id }) else { return }
        remove(id)
        if let p = c.path {
            addFile(path: p, session: session)
        } else if let d = c.data {
            addBytes(name: c.name, mime: c.mime, data: d, session: session)
        }
    }

    func readyAttachmentIds() -> [String]? {
        var out: [String] = []
        for c in chips {
            guard c.state == "ready", let info = c.info else { return nil }
            out.append(info.id)
        }
        return out
    }

    func prepareSentPayload() -> (chipIds: [String], attachmentIds: [String], sentPairs: [(SentAttachment, AttachmentChip)])? {
        guard let attIds = readyAttachmentIds() else { return nil }
        let chipIds = chips.map(\.id)
        let pairs: [(SentAttachment, AttachmentChip)] = chips.compactMap { c in
            guard let info = c.info else { return nil }
            var copy = c
            copy.task = nil
            copy.upload = nil
            return (SentAttachment(attachmentId: info.id, name: info.name, size: info.size, mime: info.mime ?? c.mime, path: info.path), copy)
        }
        return (chipIds, attIds, pairs)
    }

    func completeSend(
        chipIds: [String],
        sentPairs: [(SentAttachment, AttachmentChip)],
        machineId: String,
        commandId: String?,
        receipt: String,
        reason: String?,
        draftKey sendDraftKey: String
    ) {
        if receipt != "refused", let commandId, !sentPairs.isEmpty {
            let store = SentAttachments.shared
            store.putSend(machineId: machineId, commandId: commandId, sentPairs.map(\.0))
            for (att, chip) in sentPairs where att.isImage {
                if let t = chip.thumb {
                    store.putImage(machineId: machineId, path: att.path, SentImage(dataUrl: t, full: true))
                } else if let d = chip.data ?? chip.path.flatMap({ try? Data(contentsOf: URL(fileURLWithPath: $0)) }),
                          let made = SentImage.make(d, mime: att.mime ?? "image/png") {
                    store.putImage(machineId: machineId, path: att.path, made)
                }
            }
        }

        var list = ChatAttachmentDrafts.shared.chips[sendDraftKey] ?? []
        if receipt != "refused" {
            let drafts = ChatAttachmentDrafts.shared
            if drafts.sent.count > 64 { drafts.sent.removeAll() }
            for c in list where chipIds.contains(c.id) {
                if let info = c.info {
                    var copy = c
                    copy.task = nil
                    copy.upload = nil
                    drafts.sent[info.id] = copy
                }
            }
            list.removeAll { chipIds.contains($0.id) }
        } else if let reason, ["attachment_expired", "attachment_unknown", "attachment_incomplete", "too_large", "binding_changed", "not_supported"].contains(reason) {
            for idx in list.indices where chipIds.contains(list[idx].id) {
                list[idx].state = "failed"
                list[idx].error = AttachmentLimits.text(reason)
            }
        }
        ChatAttachmentDrafts.shared.chips[sendDraftKey] = list
        if draftKey == sendDraftKey {
            chips = list
        }
    }

    func restoreTakenBack(_ attachmentIds: [String]) {
        guard !attachmentIds.isEmpty else { return }
        let drafts = ChatAttachmentDrafts.shared
        let key = draftKey
        var list = drafts.chips[key] ?? []
        for id in attachmentIds {
            guard let restored = drafts.sent.removeValue(forKey: id),
                  !list.contains(where: { $0.info?.id == id }) else { continue }
            drafts.seq += 1
            var k = restored
            k.id = "a\(drafts.seq)"
            list.append(k)
        }
        drafts.chips[key] = list
        chips = list
    }

    private func appendFailure(name: String, size: UInt64, error: String, draftKey key: String) {
        ChatAttachmentDrafts.shared.seq += 1
        var list = ChatAttachmentDrafts.shared.chips[key] ?? []
        list.append(AttachmentChip(id: "a\(ChatAttachmentDrafts.shared.seq)", name: name, size: size, state: "failed", error: error))
        ChatAttachmentDrafts.shared.chips[key] = list
        if key == draftKey { chips = list }
    }

    private func startUpload(
        _ up: any AttachmentUpload,
        name: String,
        size: UInt64,
        mime: String,
        thumb: String?,
        path: String?,
        data: Data?,
        draftKey key: String
    ) {
        ChatAttachmentDrafts.shared.seq += 1
        let id = "a\(ChatAttachmentDrafts.shared.seq)"
        var chip = AttachmentChip(id: id, name: name, size: size, mime: mime, thumb: thumb, path: path, data: data, upload: up)
        applyProgress(&chip, up.progress())
        chip.task = Task { [weak self] in
            while let p = await up.next() {
                guard let self else { return }
                guard var list = ChatAttachmentDrafts.shared.chips[key],
                      let idx = list.firstIndex(where: { $0.id == id }) else { return }
                self.applyProgress(&list[idx], p)
                ChatAttachmentDrafts.shared.chips[key] = list
                if self.draftKey == key {
                    self.chips = list
                    if !self.hasUploading {
                        self.onUploadsSettled?()
                    }
                }
            }
        }
        var list = ChatAttachmentDrafts.shared.chips[key] ?? []
        list.append(chip)
        ChatAttachmentDrafts.shared.chips[key] = list
        if key == draftKey { chips = list }
    }

    private func applyProgress(_ c: inout AttachmentChip, _ p: AttachmentProgress) {
        c.sent = p.sent
        if p.size > 0 { c.size = p.size }
        switch p.state {
        case .preparing: c.state = "preparing"
        case .uploading: c.state = "uploading"
        case .ready(let info): c.state = "ready"; c.info = info; c.sent = c.size
        case .failed(let code, let message): c.state = "failed"; c.error = AttachmentLimits.text(code, message)
        case .cancelled: c.state = "failed"; c.error = AttachmentLimits.text("cancelled")
        }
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
            guard let self else { return }
            do {
                var full = Data()
                var offset: UInt64 = 0
                let cap = min(ref.size, 4 * 1024 * 1024)
                while true {
                    let maxRead = max(1, (cap > offset ? cap - offset : 32768))
                    let r = try await session.readContent(id: ref.contentId, version: ref.version, size: ref.size, offset: offset, maxBytes: maxRead)
                    full.append(r.data)
                    if r.eof || r.nextOffset <= offset || UInt64(full.count) >= cap { break }
                    offset = r.nextOffset
                }
                guard !Task.isCancelled else { return }
                self.parse(data: full, fallbackWindow: windowTokens)
                self.isLoading = false
            } catch let e as ChatSendError {
                guard !Task.isCancelled else { return }
                self.isLoading = false
                self.errorText = e.contentGone ? "No longer available" : "Couldn't load it"
            } catch {
                guard !Task.isCancelled else { return }
                self.isLoading = false
                self.errorText = "Couldn't load it"
            }
        }
    }

    private func parse(data: Data, fallbackWindow: Int?) {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rawCats = obj["categories"] as? [[String: Any]] else {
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

        let specs: [(String, String)] = [
            ("memory_files", "Memory files"),
            ("skills", "Skills"),
            ("agents", "Custom agents"),
            ("mcp_tools", "MCP tools"),
            ("mcp_servers", "Deferred MCP tools")
        ]
        var nextGroups: [DetailGroup] = []
        for (key, title) in specs {
            guard let arr = obj[key] as? [[String: Any]], !arr.isEmpty else { continue }
            let rows = arr.compactMap { r -> DetailRow? in
                guard let name = r["name"] as? String else { return nil }
                return DetailRow(name: name, source: r["source"] as? String, tokens: (r["tokens"] as? Int) ?? 0)
            }
            if !rows.isEmpty {
                nextGroups.append(DetailGroup(key: key, title: title, rows: rows))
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

/// Native pinned dock for pending approval, plan-review, and single/multi-question cards.
@MainActor struct ZeroKitRequestDockView: View {
    let requests: [ZeroKitChatTimeline.PendingRequest]
    let capabilities: ZeroKitChatTimeline.CapabilitiesState
    let agentName: String
    let session: ChatSession?
    let theme: Theme
    let onOpenTerminal: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(requests.enumerated()), id: \.element.id) { idx, req in
                ZeroKitRequestCardView(
                    request: req,
                    index: idx,
                    total: requests.count,
                    capabilities: capabilities,
                    agentName: agentName,
                    session: session,
                    theme: theme,
                    onOpenTerminal: onOpenTerminal
                )
            }
        }
    }
}

@MainActor private struct ZeroKitRequestCardView: View {
    let request: ZeroKitChatTimeline.PendingRequest
    let index: Int
    let total: Int
    let capabilities: ZeroKitChatTimeline.CapabilitiesState
    let agentName: String
    let session: ChatSession?
    let theme: Theme
    let onOpenTerminal: () -> Void

    @State private var singleChoiceId: String?
    @State private var singleOptionTexts: [String: String] = [:]
    @State private var multiChosenIds: [String: [String]] = [:]
    @State private var multiOtherTexts: [String: String] = [:]
    @State private var multiOtherActive: [String: Bool] = [:]
    @State private var showDiff = false
    @State private var submitting = false
    @State private var errorText: String?

    private var kickerText: String {
        switch request.kind {
        case "permission": return "Needs permission"
        case "question": return "\(agentName) is asking"
        case "plan_approval": return "Plan approval"
        case "mode_exit": return "Mode change"
        case "form": return "Needs input"
        case "url": return "Open a link"
        default: return request.kind.capitalized
        }
    }

    private var unavailableInfo: (text: String, helpsInTerminal: Bool)? {
        if let u = request.unavailable, !u.isEmpty {
            return ZeroKitCommandCatalog.reasonDescription(request.unavailableDetail ?? u, agentName: agentName)
        }
        if !capabilities.canAnswerRequest {
            let u = capabilities.unavailable["request.answer"]
            return ZeroKitCommandCatalog.reasonDescription(u, agentName: agentName, fallback: "\(agentName) can't be answered from here")
        }
        return nil
    }

    private var isMultiQuestion: Bool {
        request.answerBy == "questions" && !request.questions.isEmpty
    }

    private var isSingleQuestion: Bool {
        !isMultiQuestion && request.kind == "question" && request.questions.count == 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(request.blocking ? theme.color(.link) : theme.color(.secondary))
                    .frame(width: 7, height: 7)
                Text(kickerText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.color(.text))
                if !request.title.isEmpty && request.title != kickerText {
                    Text("· \(request.title)")
                        .font(.caption)
                        .foregroundStyle(theme.color(.secondary))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if total > 1 {
                    Text("\(index + 1) of \(total)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(theme.color(.secondary))
                }
            }

            if let cmd = request.command, !cmd.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(cmd)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(theme.color(.text))
                        .textSelection(.enabled)
                    if let cwd = request.cwd, !cwd.isEmpty {
                        Text("in \(cwd)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(theme.color(.secondary))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.color(.code), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else if !request.paths.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(request.paths, id: \.self) { path in
                        Text(path)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(theme.color(.text))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.color(.code), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            if let msg = request.messageText, !msg.isEmpty {
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(theme.color(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !request.diffLines.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        showDiff.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: showDiff ? "chevron.down" : "chevron.right")
                                .font(.caption2)
                            Text("Diff preview (\(request.diffLines.count) lines)")
                                .font(.caption.weight(.medium))
                        }
                        .foregroundStyle(theme.color(.link))
                    }
                    .buttonStyle(.plain)

                    if showDiff {
                        ScrollView(.horizontal, showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 1) {
                                ForEach(Array(request.diffLines.prefix(16).enumerated()), id: \.offset) { _, line in
                                    let isAdd = line.hasPrefix("+") && !line.hasPrefix("+++")
                                    let isDel = line.hasPrefix("-") && !line.hasPrefix("---")
                                    Text(line)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(
                                            isAdd ? theme.color(.diffAddText) :
                                                (isDel ? theme.color(.diffRemoveText) : theme.color(.secondary))
                                        )
                                }
                            }
                        }
                        .padding(6)
                        .background(theme.color(.code), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }

            if let unavail = unavailableInfo {
                if !request.questions.isEmpty {
                    ForEach(request.questions) { q in
                        VStack(alignment: .leading, spacing: 2) {
                            if let h = q.header, !h.isEmpty {
                                Text(h).font(.caption2.weight(.semibold)).foregroundStyle(theme.color(.secondary))
                            }
                            Text(q.text).font(.callout)
                        }
                    }
                }
                HStack(spacing: 8) {
                    Image(systemName: "terminal")
                        .font(.caption)
                    Text(unavail.text)
                        .font(.caption)
                        .foregroundStyle(theme.color(.secondary))
                    Spacer(minLength: 4)
                    if unavail.helpsInTerminal {
                        Button("Open Terminal") { onOpenTerminal() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            } else if isMultiQuestion {
                multiQuestionBody
            } else if isSingleQuestion, let q = request.questions.first {
                singleQuestionBody(q)
            } else {
                standardActionsBar
            }

            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(theme.color(.danger))
            }
        }
        .padding(12)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(theme.color(.link).opacity(0.45), lineWidth: 0.9)
        )
    }

    @ViewBuilder
    private var multiQuestionBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(request.questions) { q in
                    VStack(alignment: .leading, spacing: 4) {
                        if let h = q.header, !h.isEmpty {
                            Text(h)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(theme.color(.secondary))
                        }
                        if !q.text.isEmpty {
                            Text(q.text)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(theme.color(.text))
                        }
                        let chosen = multiChosenIds[q.id] ?? []
                        ForEach(q.options) { choice in
                            let on = chosen.contains(choice.id) && (q.multiSelect || !(multiOtherActive[q.id] ?? false))
                            Button {
                                toggleMultiQuestionChoice(q: q, choiceId: choice.id)
                            } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: q.multiSelect ? (on ? "checkmark.square.fill" : "square") : (on ? "largecircle.fill.circle" : "circle"))
                                        .foregroundStyle(on ? theme.color(.link) : theme.color(.secondary))
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(choice.label)
                                            .font(.callout)
                                            .foregroundStyle(theme.color(.text))
                                        if let desc = choice.description, !desc.isEmpty {
                                            Text(desc)
                                                .font(.caption2)
                                                .foregroundStyle(theme.color(.secondary))
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, 3)
                            }
                            .buttonStyle(.plain)
                        }

                        if request.typesText && q.allowsText {
                            let isOtherOn = multiOtherActive[q.id] ?? false
                            HStack(spacing: 8) {
                                Button {
                                    let next = !isOtherOn
                                    multiOtherActive[q.id] = next
                                    if next && !q.multiSelect { multiChosenIds[q.id] = [] }
                                } label: {
                                    Image(systemName: q.multiSelect ? (isOtherOn ? "checkmark.square.fill" : "square") : (isOtherOn ? "largecircle.fill.circle" : "circle"))
                                        .foregroundStyle(isOtherOn ? theme.color(.link) : theme.color(.secondary))
                                }
                                .buttonStyle(.plain)

                                let textBinding = Binding<String>(
                                    get: { multiOtherTexts[q.id] ?? "" },
                                    set: { val in
                                        multiOtherTexts[q.id] = val
                                        let hasText = !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                        if q.multiSelect {
                                            multiOtherActive[q.id] = hasText
                                        } else if hasText {
                                            multiOtherActive[q.id] = true
                                            multiChosenIds[q.id] = []
                                        }
                                    }
                                )
                                if q.secretUnknown {
                                    SecureField("Other…", text: textBinding)
                                        .textFieldStyle(.roundedBorder)
                                        .controlSize(.small)
                                } else {
                                    TextField("Other…", text: textBinding)
                                        .textFieldStyle(.roundedBorder)
                                        .controlSize(.small)
                                }
                            }
                        } else if q.allowsText {
                            Text("Or type your own answer in the terminal")
                                .font(.caption2)
                                .foregroundStyle(theme.color(.secondary))
                        }
                    }
                }
            }
        }
        .frame(maxHeight: 220)

        let submitOpt = request.options.first(where: { $0.kind == "submit" }) ?? request.options.first
        let complete = isMultiQuestionComplete
        HStack(spacing: 8) {
            ForEach(request.options.filter { $0.id != submitOpt?.id }) { opt in
                optionButton(opt)
            }
            Spacer(minLength: 0)
            if let submitOpt {
                Button(submitting ? "Submitting…" : submitOpt.label) {
                    submitMultiQuestion(submitOpt: submitOpt)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(submitting || !complete)
            }
        }
    }

    @ViewBuilder
    private func singleQuestionBody(_ q: ZeroKitChatTimeline.PendingRequestQuestion) -> some View {
        let qChoiceIds = Set(q.options.map(\.id))
        let choiceOptions = request.options.filter { qChoiceIds.contains($0.id) }
        VStack(alignment: .leading, spacing: 6) {
            if !q.text.isEmpty {
                Text(q.text)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(theme.color(.text))
            }
            ForEach(choiceOptions) { opt in
                let selected = (singleChoiceId == opt.id)
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        singleChoiceId = opt.id
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(selected ? theme.color(.link) : theme.color(.secondary))
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 4) {
                                    Text(opt.label)
                                        .font(.callout)
                                        .foregroundStyle(theme.color(.text))
                                    if opt.inTerminal || (opt.takesText && !request.typesText) {
                                        Text("· terminal")
                                            .font(.caption2)
                                            .foregroundStyle(theme.color(.secondary))
                                    }
                                }
                                if let desc = opt.description, !desc.isEmpty {
                                    Text(desc)
                                        .font(.caption2)
                                        .foregroundStyle(theme.color(.secondary))
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)

                    if selected && opt.takesText && request.typesText {
                        let binding = Binding<String>(
                            get: { singleOptionTexts[opt.id] ?? "" },
                            set: { singleOptionTexts[opt.id] = $0 }
                        )
                        if q.secretUnknown {
                            SecureField("Type your answer…", text: binding)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                                .padding(.leading, 22)
                        } else {
                            TextField("Type your answer…", text: binding)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                                .padding(.leading, 22)
                        }
                    }
                }
            }

            let chosenOpt = choiceOptions.first(where: { $0.id == singleChoiceId })
            let needsTerminal = chosenOpt.map { $0.inTerminal || ($0.takesText && !request.typesText) } ?? false
            let needsText = chosenOpt.map { $0.takesText && request.typesText && (singleOptionTexts[$0.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false

            HStack(spacing: 8) {
                ForEach(request.options.filter { !qChoiceIds.contains($0.id) }) { opt in
                    optionButton(opt)
                }
                Spacer(minLength: 0)
                Button(needsTerminal ? "Answer in Terminal" : (submitting ? "Submitting…" : "Submit")) {
                    guard let chosenOpt else { return }
                    if needsTerminal {
                        onOpenTerminal()
                    } else {
                        let typed = (chosenOpt.takesText && request.typesText) ? singleOptionTexts[chosenOpt.id] : nil
                        answerOption(chosenOpt.id, text: typed)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(submitting || chosenOpt == nil || (!needsTerminal && needsText))
            }
        }
    }

    @ViewBuilder
    private var standardActionsBar: some View {
        HStack(spacing: 8) {
            ForEach(request.options) { opt in
                optionButton(opt)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func optionButton(_ opt: ZeroKitChatTimeline.PendingRequestOption) -> some View {
        let isPrimary = opt.kind?.contains("allow") == true && !opt.inTerminal
        let isDanger = (opt.kind?.hasPrefix("reject") == true || opt.kind?.hasPrefix("decline") == true) && request.kind != "question"
        let opensTerm = opt.inTerminal || (opt.takesText && !request.typesText)
        let label = opensTerm ? "\(opt.label) (Terminal)" : opt.label
        Group {
            if isPrimary {
                Button(label) { answerStandardOption(opt, opensTerminal: opensTerm) }
                    .buttonStyle(.borderedProminent)
            } else if isDanger {
                Button(label) { answerStandardOption(opt, opensTerminal: opensTerm) }
                    .buttonStyle(.bordered)
                    .tint(theme.color(.danger))
            } else {
                Button(label) { answerStandardOption(opt, opensTerminal: opensTerm) }
                    .buttonStyle(.bordered)
            }
        }
        .controlSize(.small)
        .disabled(submitting)
        .help(opt.description ?? "")
    }

    private func answerStandardOption(_ opt: ZeroKitChatTimeline.PendingRequestOption, opensTerminal: Bool) {
        if opensTerminal {
            onOpenTerminal()
            return
        }
        answerOption(opt.id, text: nil)
    }

    private func answerOption(_ optionId: String, text: String?) {
        guard let session, !submitting else { return }
        submitting = true
        errorText = nil
        Task { @MainActor in
            let r = await session.answer(requestId: request.id, optionId: optionId, text: text, answers: [])
            submitting = false
            if r.receipt == "refused" {
                errorText = ZeroKitCommandCatalog.reasonDescription(r.reason, agentName: agentName, fallback: r.message).text
            }
        }
    }

    private func toggleMultiQuestionChoice(q: ZeroKitChatTimeline.PendingRequestQuestion, choiceId: String) {
        if q.multiSelect {
            var cur = multiChosenIds[q.id] ?? []
            if let idx = cur.firstIndex(of: choiceId) {
                cur.remove(at: idx)
            } else {
                cur.append(choiceId)
            }
            multiChosenIds[q.id] = cur
        } else {
            multiChosenIds[q.id] = [choiceId]
            multiOtherActive[q.id] = false
        }
    }

    private var isMultiQuestionComplete: Bool {
        guard !request.questions.isEmpty else { return false }
        return request.questions.allSatisfy { q in
            let chosen = multiChosenIds[q.id] ?? []
            let otherText = (multiOtherTexts[q.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let otherOn = (multiOtherActive[q.id] ?? false) && !otherText.isEmpty
            if q.multiSelect {
                return !chosen.isEmpty || otherOn
            }
            return otherOn || !chosen.isEmpty
        }
    }

    private func submitMultiQuestion(submitOpt: ZeroKitChatTimeline.PendingRequestOption) {
        guard let session, !submitting, isMultiQuestionComplete else { return }
        let answers: [QuestionAnswerValue] = request.questions.map { q in
            let rawText = multiOtherTexts[q.id] ?? ""
            let otherOn = (multiOtherActive[q.id] ?? false) && !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let optionIds: [String]
            if q.multiSelect {
                optionIds = multiChosenIds[q.id] ?? []
            } else if otherOn {
                optionIds = []
            } else {
                optionIds = Array((multiChosenIds[q.id] ?? []).prefix(1))
            }
            return QuestionAnswerValue(
                questionId: q.id,
                optionIds: optionIds,
                text: (request.typesText && q.allowsText && otherOn) ? rawText : nil
            )
        }
        submitting = true
        errorText = nil
        Task { @MainActor in
            let r = await session.answer(requestId: request.id, optionId: submitOpt.id, text: nil, answers: answers)
            submitting = false
            if r.receipt == "refused" {
                errorText = ZeroKitCommandCatalog.reasonDescription(r.reason, agentName: agentName, fallback: r.message).text
            }
        }
    }
}
#endif
