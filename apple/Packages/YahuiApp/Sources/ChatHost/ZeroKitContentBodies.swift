import Foundation

/// Bodies held by reference (`{content: ContentRef, preview?}`, 03.03 §4): read through `agent.content.read` in parts
/// when they are drawn, and shown as far as they are read. One mechanism for every place a referenced body appears:
/// a tool call's input and output, a message's text and pasted blocks, a plan's document.
extension ZeroKitChatTimeline {
    /// A body held by reference, with the preview the item carries.
    public struct ContentBody: Equatable, Hashable, Sendable {
        public let content: ContentRef
        public let preview: String?
        public init(content: ContentRef, preview: String?) { self.content = content; self.preview = preview }
    }

    /// What has been read of a body: its text up to the last whole character, and how far the read got.
    public struct LoadedContent: Equatable, Sendable {
        public private(set) var text = ""
        /// The bytes read: where the next read starts.
        public private(set) var bytes: UInt64 = 0
        public private(set) var eof = false
        /// The bytes of a character a read split, kept until the next part brings the rest.
        private var carry = Data()

        public init() {}

        mutating func append(_ data: Data, nextOffset: UInt64, eof end: Bool) {
            var all = carry + data
            var keep = all.count
            if !end {
                // Leave out a character the read split: at most three bytes of an unfinished UTF-8 sequence.
                var i = all.count - 1
                while i >= 0, i >= all.count - 3, all[all.startIndex + i] & 0xC0 == 0x80 { i -= 1 }
                if i >= 0, i >= all.count - 4 {
                    let lead = all[all.startIndex + i]
                    let need = lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : lead >= 0xC0 ? 2 : 1
                    if all.count - i < need { keep = i }
                }
            }
            text += String(decoding: all.prefix(keep), as: UTF8.self)
            all.removeFirst(keep)
            carry = all
            bytes = nextOffset
            eof = end
        }
    }

    /// What one read asks for at most (the protocol's limit).
    public static let contentChunkBytes: UInt64 = 32 * 1024
    /// How much of a body a row reads at most; the rest is said in one quiet line.
    public static let contentRowLimit: UInt64 = 1024 * 1024

    /// The id a read of `ref` is tracked under, next to the items' (`beginRead`, `loadingItemIds`, `failedLoadIds`).
    public static func contentReadId(_ ref: ContentRef) -> String { "content:\(ref.key)" }

    /// A body held by reference, nil when it is inline (`text`) or not a body.
    static func contentBody(_ raw: Any?) -> ContentBody? {
        guard let b = raw as? [String: Any], b["text"] as? String == nil, let c = b["content"] as? [String: Any],
              let id = c["id"] as? String, let v = c["version"] as? String else { return nil }
        let size = (c["size"] as? NSNumber)?.uint64Value ?? 0
        let preview = (b["preview"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return ContentBody(content: ContentRef(id: id, version: v, size: size, mime: c["mime"] as? String), preview: preview)
    }

    /// A body's rows as far as it is read: its whole lines numbered from `startLine` (or by the numbers the text gives
    /// on every line), the line a read cut short left out until the rest comes; before any read, its preview's lines.
    static func contentRows(_ loaded: LoadedContent?, preview: String?, startLine: Int?) -> [ToolViewRow] {
        var text: Substring
        if let loaded {
            text = Substring(loaded.text)
            if !loaded.eof { text = text.lastIndex(of: "\n").map { text[..<$0] } ?? "" }
        } else {
            text = Substring(preview ?? "")
        }
        guard !text.isEmpty else { return [] }
        return readView(path: nil, startLine: startLine ?? 1, text: String(text), cap: .max).rows
    }

    /// The quiet facts of a body: its lines once it is read whole, and its size.
    static func contentFacts(_ loaded: LoadedContent?, size: UInt64) -> String {
        let bytes = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        guard let loaded, loaded.eof else { return bytes }
        var n = loaded.text.reduce(into: 0) { if $1 == "\n" { $0 += 1 } }
        if !loaded.text.isEmpty && !loaded.text.hasSuffix("\n") { n += 1 }
        return "\(n.formatted()) \(n == 1 ? "line" : "lines") · \(bytes)"
    }

    /// What a body's card says under what it shows.
    public enum ContentTail: Equatable, Sendable {
        /// A read is in flight (or is about to begin, for a body not read yet).
        case loading
        /// The last read failed: Retry.
        case failed
        /// Part of it is read (`read` of `size` bytes): the rest comes as the reader reaches the end, or (`atLimit`) the
        /// row read as much as it reads.
        case partial(read: UInt64, size: UInt64, atLimit: Bool)
    }

    /// The tail of a body's card: Loading only while a read is in flight (or before the first one), a failed read's
    /// Retry, how much of a body read in part is read; nil once it is read whole.
    func contentTail(_ ref: ContentRef) -> ContentTail? {
        let id = Self.contentReadId(ref)
        if loadingItemIds.contains(id) { return .loading }
        if failedLoadIds.contains(id) { return .failed }
        guard let loaded = loadedContent[ref.key] else { return .loading }
        if loaded.eof { return nil }
        return .partial(read: loaded.bytes, size: max(ref.size, loaded.bytes), atLimit: loaded.bytes >= Self.contentRowLimit)
    }

    /// The referenced bodies of a message's blocks.
    static func referencedBodies(_ blocks: [ZeroKitMarkdown.Block]) -> [ContentBody] {
        blocks.compactMap { if case .referenced(let b) = $0 { return b }; return nil }
    }

    /// The referenced bodies an item draws: a call's input, output, plan and diffs; a message's text and pasted blocks.
    static func referencedBodies(_ kind: EntryKind) -> [ContentBody] {
        switch kind {
        case .toolCall(let tc):
            return tc.contentViews.compactMap(\.content) + (tc.view?.content.map { [$0] } ?? []) + tc.diffFiles.compactMap(\.content)
        case .userMessage(let blocks, _, _, _, _), .assistantMessage(let blocks, _, _, _, _):
            return referencedBodies(blocks)
        default:
            return []
        }
    }

    /// Where the reads of `bodies` stand, for the heights cached per state.
    func contentStateTag(_ bodies: [ContentBody]) -> String {
        guard !bodies.isEmpty else { return "" }
        return bodies.map { b in
            let l = loadedContent[b.content.key]
            let t: String = switch contentTail(b.content) {
            case nil: "-"
            case .loading: "l"
            case .failed: "f"
            case .partial: "p"
            }
            return "\(l?.bytes ?? 0)\(l?.eof == true ? "e" : "")\(t)"
        }.joined(separator: ",")
    }
}
