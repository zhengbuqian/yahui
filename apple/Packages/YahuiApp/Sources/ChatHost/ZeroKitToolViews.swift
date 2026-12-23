import Foundation

/// The opened views of read, search and web search tool calls and of an edit's diff, as rows: what each row says, its
/// line numbers, its marks and its link. Built once per item revision from the tool call's display fields and output;
/// drawn by the controller (`drawToolViewRows`), the same rows on every platform.
extension ZeroKitChatTimeline {
    public struct ToolViewRow: Equatable, Hashable, Sendable {
        public enum Kind: Equatable, Hashable, Sendable {
            /// A line of code: a read's line, a search hit, an unchanged line of a diff.
            case code
            case add
            case remove
            /// A diff's hunk header.
            case hunk
            /// A file: a search group's header or a path of a files-only result (`link` opens it).
            case file
            /// A quiet line that is not content ("New file", "120 more lines").
            case note
            /// A web search result: its number (`new`), its title (`text`), its URL (`detail`, `link`); one without a title
            /// is its URL alone (`text`, `link`).
            case citation
        }

        public let kind: Kind
        /// The line number in the old file (a diff's removed and unchanged lines).
        public let old: Int?
        /// The line number (a read's line, a search hit, a diff's added and unchanged lines; a citation's number).
        public let new: Int?
        /// What the row says, without its numbers: what selecting it copies.
        public let text: String
        /// The matched text of a search hit (UTF-16 ranges of `text`).
        public var marks: [Range<Int>] = []
        public var link: String? = nil
        public var linkLine: Int? = nil
        public var detail: String? = nil

        public init(kind: Kind, old: Int? = nil, new: Int? = nil, text: String, marks: [Range<Int>] = [],
                    link: String? = nil, linkLine: Int? = nil, detail: String? = nil) {
            self.kind = kind
            self.old = old
            self.new = new
            self.text = text
            self.marks = marks
            self.link = link
            self.linkLine = linkLine
            self.detail = detail
        }

        /// Notes say nothing of the content: they are not selected or copied.
        public var isSelectable: Bool { kind != .note }
        /// Rows of code text scroll sideways with the view; files, citations and notes stay in place.
        public var scrollsSideways: Bool { kind == .code || kind == .add || kind == .remove || kind == .hunk }
    }

    /// A read's, a search's or a web search's opened view: a header line (the read's path as a link, else the count
    /// line), then its rows in a box that scrolls inside the card.
    public struct ToolView: Equatable, Hashable, Sendable {
        public enum Kind: Equatable, Hashable, Sendable { case read, search, web }
        public let kind: Kind
        /// The read file: the header's link, opened at `line`.
        public var path: String? = nil
        public var line: Int? = nil
        /// The highlighter's language of the read file.
        public var language: String? = nil
        /// The quiet count line ("3 matches in 2 files", "4 results").
        public var count: String? = nil
        /// What the header's copy button copies (the path, the pattern).
        public var copyText: String? = nil
        public var copyLabel: String = "Copy"
        public let rows: [ToolViewRow]
    }

    /// The first rows of a diff drawn; "Show more" adds `diffMoreStep` at a time.
    public static let diffFirstRows = 40
    public static let diffMoreStep = 500

    /// How many rows of a diff of `count` rows are drawn after `extra` rows were revealed.
    public static func diffShownRows(_ count: Int, extra: Int) -> Int { min(count, diffFirstRows + max(0, extra)) }

    /// The words of a diff's "Show more" bar, nil when every row is drawn.
    public static func diffMoreLabel(_ count: Int, shown: Int) -> String? {
        guard shown < count else { return nil }
        let n = min(count - shown, diffMoreStep)
        return "Show \(n.formatted()) more \(n == 1 ? "line" : "lines")"
    }

    /// A read's rows: the numbers the output gives on every line ("  12\tcode", "12→code"), else numbered from the
    /// read's first line, else without numbers. `cap`: rows past it are one note.
    static func readView(path: String?, startLine: Int?, text: String, cap: Int = 2000) -> ToolView {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if lines.count > 1, lines.last?.isEmpty == true { lines.removeLast() }
        let numbered = lines.map(numberedLine)
        let fromText = !lines.isEmpty && numbered.allSatisfy { $0 != nil }
        var rows: [ToolViewRow] = []
        rows.reserveCapacity(min(lines.count, cap) + 1)
        for (i, line) in lines.prefix(cap).enumerated() {
            if fromText, let n = numbered[i] {
                rows.append(ToolViewRow(kind: .code, new: n.number, text: n.text))
            } else {
                rows.append(ToolViewRow(kind: .code, new: startLine.map { $0 + i }, text: line))
            }
        }
        if lines.count > cap {
            let rest = lines.count - cap
            rows.append(ToolViewRow(kind: .note, text: "\(rest.formatted()) more \(rest == 1 ? "line" : "lines")"))
        }
        let first = rows.first?.new ?? startLine
        return ToolView(kind: .read, path: path, line: first,
                        language: path.map { ZeroKitViewerLanguage.detect(path: $0).id },
                        copyText: path, copyLabel: "Copy path", rows: rows)
    }

    /// `"  12\tcode"` or `"12→code"`: its number and its text.
    private static func numberedLine(_ line: String) -> (number: Int, text: String)? {
        let u = Array(line.utf16)
        var i = 0
        while i < u.count, u[i] == 32 { i += 1 }
        let start = i
        while i < u.count, u[i] >= 48, u[i] <= 57 { i += 1 }
        guard i > start, i - start <= 9, i < u.count, u[i] == 9 || u[i] == 0x2192,
              let n = Int(String(utf16CodeUnits: Array(u[start..<i]), count: i - start)) else { return nil }
        return (n, String(utf16CodeUnits: Array(u[(i + 1)...]), count: u.count - i - 1))
    }

    /// A search's rows from its output: `path:line:text` hits grouped by file in the order the files first come, each
    /// file a header row; a files-only result a row per path; nil when the output is neither (it stays plain text).
    static func searchView(pattern: String?, mode: String?, matches: Int?, files: Int?, truncated: Bool,
                           text: String, cap: Int = 2000) -> ToolView? {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        while lines.last?.isEmpty == true { lines.removeLast() }
        guard !lines.isEmpty else { return nil }
        let marker = pattern.flatMap(matcher)

        var order: [String] = []
        var groups: [String: [ToolViewRow]] = [:]
        var hitCount = 0
        if mode != "files" && mode != "count" {
            for line in lines.prefix(cap) {
                guard let hit = searchHit(line) else { continue }
                if groups[hit.path] == nil { order.append(hit.path) }
                groups[hit.path, default: []].append(ToolViewRow(kind: .code, new: hit.line, text: hit.text,
                                                                 marks: marker?(hit.text) ?? []))
                hitCount += 1
            }
        }
        if hitCount > 0 {
            var rows: [ToolViewRow] = []
            for path in order {
                let hits = groups[path] ?? []
                rows.append(ToolViewRow(kind: .file, text: path, link: path, linkLine: hits.first?.new))
                rows.append(contentsOf: hits)
            }
            return ToolView(kind: .search, count: countLine(matches: matches ?? hitCount, files: files ?? order.count, truncated: truncated),
                            copyText: pattern, copyLabel: "Copy pattern", rows: rows)
        }

        // A list of paths: the files mode's output, or an output whose every line reads as a path.
        let paths = lines.prefix(cap).filter(looksLikePath)
        let isList = mode == "files" ? !paths.isEmpty : (mode != "count" && mode != "content" && paths.count == lines.prefix(cap).count)
        guard isList else { return nil }
        let rows = paths.map { ToolViewRow(kind: .file, text: $0, link: $0) }
        return ToolView(kind: .search, count: countLine(matches: nil, files: files ?? rows.count, truncated: truncated),
                        copyText: pattern, copyLabel: "Copy pattern", rows: rows)
    }

    /// `path:12:text`: the hit's file, line and text.
    private static func searchHit(_ line: String) -> (path: String, line: Int, text: String)? {
        var idx = line.startIndex
        while let c = line[idx...].firstIndex(of: ":") {
            let afterColon = line.index(after: c)
            let digitsEnd = line[afterColon...].firstIndex { !$0.isASCII || !$0.isNumber } ?? line.endIndex
            if c > line.startIndex, digitsEnd > afterColon, digitsEnd < line.endIndex, line[digitsEnd] == ":",
               let n = Int(line[afterColon..<digitsEnd]) {
                return (String(line[..<c]), n, String(line[line.index(after: digitsEnd)...]))
            }
            idx = afterColon
        }
        return nil
    }

    /// A line of a files-only result is a path; one with a space but neither a slash nor a dot is a sentence.
    private static func looksLikePath(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return false }
        return !(t.contains(" ") && !t.contains("/") && !t.contains("."))
    }

    /// Where `pattern` matches a line: as a regular expression, else (one that does not compile) as literal text.
    private static func matcher(_ pattern: String) -> ((String) -> [Range<Int>])? {
        guard !pattern.isEmpty else { return nil }
        let re = (try? NSRegularExpression(pattern: pattern))
            ?? (try? NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for: pattern)))
        guard let re else { return nil }
        return { text in
            let ns = text as NSString
            return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
                m.range.length > 0 ? m.range.location..<(m.range.location + m.range.length) : nil
            }
        }
    }

    /// "12 matches in 3 files", "3 files"; "· truncated" when the tool cut its result short.
    static func countLine(matches: Int?, files: Int?, truncated: Bool) -> String {
        func n(_ v: Int, _ one: String, _ many: String) -> String { "\(v.formatted()) \(v == 1 ? one : many)" }
        var s: String
        if let matches, let files { s = n(matches, "match", "matches") + " in " + n(files, "file", "files") }
        else if let matches { s = n(matches, "match", "matches") }
        else { s = n(files ?? 0, "file", "files") }
        if truncated { s += " · truncated" }
        return s
    }

    /// A web search's results: a row per result, numbered as cited.
    static func webView(results: [[String: Any]]) -> ToolView? {
        let rows = results.enumerated().compactMap { i, r -> ToolViewRow? in
            guard let url = r["url"] as? String, !url.isEmpty else { return nil }
            let title = (r["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return ToolViewRow(kind: .citation, new: i + 1, text: title ?? url, link: url, detail: title == nil ? nil : url)
        }
        guard !rows.isEmpty else { return nil }
        return ToolView(kind: .web, count: "\(rows.count) \(rows.count == 1 ? "result" : "results")", rows: rows)
    }

    /// A diff's rows from its unified text. Numbers come only from a hunk header that gives them: a header without
    /// them (`@@` alone or with its context) and lines before any header are drawn without numbers, never counted
    /// from 0. File headers (`---`, `+++`, `diff`, `index`) are the card's header, not rows; a created file opens
    /// with "New file".
    static func diffRows(_ text: String, op: String) -> [ToolViewRow] {
        var rows: [ToolViewRow] = []
        if op == "add" { rows.append(ToolViewRow(kind: .note, text: "New file")) }
        var o: Int?, n: Int?
        var any = false
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if line.hasPrefix("---") || line.hasPrefix("+++") || line.hasPrefix("diff ") || line.hasPrefix("index ") { continue }
            if line.hasPrefix("@@") {
                if let h = hunkStarts(line) {
                    (o, n) = (h.old, h.new)
                    rows.append(ToolViewRow(kind: .hunk, text: line))
                    any = true
                } else {
                    (o, n) = (nil, nil)
                    let at = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
                    if !at.isEmpty || any { rows.append(ToolViewRow(kind: .hunk, text: at.isEmpty ? "⋯" : at)); any = true }
                }
                continue
            }
            guard let c = line.first else { continue }
            let body = String(line.dropFirst())
            switch c {
            case "+": rows.append(ToolViewRow(kind: .add, new: n, text: body))
            case "-": rows.append(ToolViewRow(kind: .remove, old: o, text: body))
            case " ": rows.append(ToolViewRow(kind: .code, old: o, new: n, text: body))
            default: continue
            }
            any = true
            if c != "+", let v = o { o = v + 1 }
            if c != "-", let v = n { n = v + 1 }
        }
        return rows
    }

    /// `@@ -12,3 +14,5 @@ …`: where the hunk starts in the old and the new file.
    private static func hunkStarts(_ line: String) -> (old: Int, new: Int)? {
        let parts = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
        guard parts.count >= 4, parts[0] == "@@", parts[3] == "@@", parts[1].hasPrefix("-"), parts[2].hasPrefix("+"),
              let o = Int(parts[1].dropFirst().prefix { $0 != "," }),
              let n = Int(parts[2].dropFirst().prefix { $0 != "," }) else { return nil }
        return (o, n)
    }
}
