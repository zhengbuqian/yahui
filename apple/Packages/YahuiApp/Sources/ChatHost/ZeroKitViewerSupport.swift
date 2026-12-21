import Foundation

/// Viewer language detection mirroring `viewer.js` extension, filename, and label tables.
public enum ZeroKitViewerLanguage {
    public struct Result: Hashable, Sendable {
        public let id: String
        public let label: String
        public var isMarkdown: Bool { id == "markdown" }

        public init(id: String, label: String) {
            self.id = id
            self.label = label
        }
    }

    private static let extMap: [String: String] = [
        "js": "javascript", "mjs": "javascript", "cjs": "javascript",
        "jsx": "jsx", "ts": "typescript", "mts": "typescript", "cts": "typescript", "tsx": "tsx",
        "json": "json", "jsonc": "jsonc", "json5": "json", "jsonl": "json", "ndjson": "json", "geojson": "json",
        "py": "python", "pyi": "python", "pyw": "python",
        "rs": "rust", "go": "go",
        "c": "c", "h": "c", "cc": "cpp", "cpp": "cpp", "cxx": "cpp", "hh": "cpp", "hpp": "cpp", "hxx": "cpp",
        "metal": "metal", "msl": "metal",
        "m": "objectivec", "mm": "objectivec", "swift": "swift", "java": "java",
        "kt": "kotlin", "kts": "kotlin", "cs": "csharp", "scala": "scala", "rb": "ruby", "lua": "lua",
        "sh": "shell", "bash": "shell", "zsh": "shell", "fish": "shell",
        "css": "css", "scss": "css", "less": "css",
        "html": "html", "htm": "html", "xhtml": "html",
        "xml": "xml", "plist": "xml", "xcconfig": "properties", "svg": "xml",
        "md": "markdown", "mdx": "markdown", "markdown": "markdown",
        "yaml": "yaml", "yml": "yaml", "toml": "toml",
        "ini": "properties", "cfg": "properties", "conf": "properties", "env": "properties",
        "properties": "properties", "sql": "sql", "graphql": "sql", "proto": "protobuf",
        "diff": "diff", "patch": "diff", "cmake": "cmake",
    ]

    private static let exactNames: [String: String] = [
        "makefile": "shell", "gnumakefile": "shell", "dockerfile": "dockerfile", "containerfile": "dockerfile",
        "cmakelists.txt": "cmake", "package.json": "json", "tsconfig.json": "jsonc",
        "cargo.toml": "toml", "cargo.lock": "toml", "gemfile": "ruby", "podfile": "ruby", "rakefile": "ruby",
        ".gitignore": "properties", ".gitattributes": "properties", ".editorconfig": "properties",
        ".env": "properties", ".zshrc": "shell", ".bashrc": "shell", ".bash_profile": "shell", ".zprofile": "shell",
    ]

    private static let aliases: [String: String] = [
        "js": "javascript", "mjs": "javascript", "cjs": "javascript", "ts": "typescript",
        "py": "python", "rs": "rust", "sh": "shell", "bash": "shell", "zsh": "shell", "shellscript": "shell",
        "yml": "yaml", "md": "markdown", "rb": "ruby", "kt": "kotlin", "cs": "csharp",
        "objective-c": "objectivec", "objc": "objectivec", "c++": "cpp", "golang": "go",
        "protobuf": "protobuf", "proto": "protobuf", "svg": "xml", "plist": "xml",
        "plain": "text", "plaintext": "text", "txt": "text", "json5": "json",
    ]

    private static let labels: [String: String] = [
        "javascript": "JavaScript", "jsx": "JSX", "typescript": "TypeScript", "tsx": "TSX",
        "json": "JSON", "jsonc": "JSONC", "python": "Python", "rust": "Rust", "go": "Go",
        "c": "C", "cpp": "C++", "metal": "Metal", "objectivec": "Objective-C", "swift": "Swift",
        "java": "Java", "kotlin": "Kotlin", "csharp": "C#", "scala": "Scala", "ruby": "Ruby",
        "lua": "Lua", "shell": "Shell", "css": "CSS", "html": "HTML", "xml": "XML",
        "markdown": "Markdown", "yaml": "YAML", "toml": "TOML", "sql": "SQL",
        "dockerfile": "Dockerfile", "cmake": "CMake", "properties": "Config", "protobuf": "Protobuf",
        "diff": "Diff", "text": "Plain text",
    ]

    public static func detect(path: String, explicit: String? = nil) -> Result {
        if let explicit, !explicit.isEmpty {
            let low = explicit.lowercased()
            let norm = aliases[low] ?? low
            return Result(id: norm, label: labels[norm] ?? explicit)
        }
        let base = URL(fileURLWithPath: path).lastPathComponent.lowercased()
        if let exact = exactNames[base] {
            return Result(id: exact, label: labels[exact] ?? exact)
        }
        if base.hasPrefix(".env.") {
            return Result(id: "properties", label: labels["properties"] ?? "Config")
        }
        if base.hasPrefix("dockerfile.") {
            return Result(id: "dockerfile", label: labels["dockerfile"] ?? "Dockerfile")
        }
        let ext = (base as NSString).pathExtension
        if !ext.isEmpty, let id = extMap[ext] {
            return Result(id: id, label: labels[id] ?? id)
        }
        return Result(id: "text", label: labels["text"] ?? "Plain text")
    }
}

/// Pure Swift line + intra-line diff engine matching `viewer.js` semantics
/// (Patience unique-line anchors + bounded Myers per gap + UTF-16 common prefix/suffix narrowing + hunk folding).
public enum ZeroKitDiffEngine {
    public enum DiffLineKind: String, Hashable, Sendable {
        case context
        case added
        case removed
        case conflictStart
        case conflictMid
        case conflictEnd
    }

    public struct DiffSideCell: Hashable, Sendable {
        public let lineNumber: Int?
        public let text: String
        public let changedRanges: [NSRange]

        public init(lineNumber: Int?, text: String, changedRanges: [NSRange] = []) {
            self.lineNumber = lineNumber
            self.text = text
            self.changedRanges = changedRanges
        }
    }

    public enum UnifiedRow: Hashable, Sendable {
        case line(
            index: Int,
            kind: DiffLineKind,
            oldLine: Int?,
            newLine: Int?,
            text: String,
            changedRanges: [NSRange]
        )
        case fold(id: String, hiddenCount: Int, oldStart: Int, oldEnd: Int)
    }

    public enum SplitRow: Hashable, Sendable {
        case line(
            index: Int,
            left: DiffSideCell?,
            right: DiffSideCell?,
            leftKind: DiffLineKind?,
            rightKind: DiffLineKind?
        )
        case fold(id: String, hiddenCount: Int, oldStart: Int, oldEnd: Int)
    }

    /// Raw atomic edit op in old/new line space.
    private enum Op {
        case equal(oldIdx: Int, newIdx: Int)
        case delete(oldIdx: Int)
        case insert(newIdx: Int)
    }

    /// Grouped change hunk in raw line space before fold projection.
    fileprivate struct RawLine: Hashable, Sendable {
        let kind: DiffLineKind
        let oldLine: Int?
        let newLine: Int?
        let text: String
        let changedRanges: [NSRange]
    }

    fileprivate struct PairRow: Hashable, Sendable {
        let left: DiffSideCell?
        let right: DiffSideCell?
        let leftKind: DiffLineKind?
        let rightKind: DiffLineKind?
        let isChanged: Bool
    }

    public struct Projection: Hashable, Sendable {
        public let unifiedRows: [UnifiedRow]
        public let splitRows: [SplitRow]
        public let unifiedHunkRowIndices: [Int]
        public let splitHunkRowIndices: [Int]
    }

    public struct DiffDocument: Hashable, Sendable {
        public let oldLines: [String]
        public let newLines: [String]
        public let additions: Int
        public let deletions: Int
        public let hunkCount: Int
        public let languageId: String
        fileprivate let unifiedRaw: [RawLine]
        fileprivate let splitRaw: [PairRow]
        fileprivate let contextMargin: Int
        fileprivate let minCollapseCount: Int

        public func project(expandedFoldIds: Set<String>) -> Projection {
            let unified = projectUnified(expandedFoldIds: expandedFoldIds)
            let split = projectSplit(expandedFoldIds: expandedFoldIds)
            return Projection(
                unifiedRows: unified.rows,
                splitRows: split.rows,
                unifiedHunkRowIndices: unified.hunkIndices,
                splitHunkRowIndices: split.hunkIndices
            )
        }

        private func projectUnified(expandedFoldIds: Set<String>) -> (rows: [UnifiedRow], hunkIndices: [Int]) {
            if unifiedRaw.isEmpty { return ([], []) }
            let changedFlags = unifiedRaw.map { $0.kind != .context }
            let runs = computeVisibleRuns(changedFlags: changedFlags, margin: contextMargin, minCollapse: minCollapseCount)
            var out: [UnifiedRow] = []
            var hunks: [Int] = []
            var prevInHunk = false
            for run in runs {
                switch run {
                case let .slice(lo, hi):
                    for idx in lo..<hi {
                        let raw = unifiedRaw[idx]
                        let isChg = raw.kind != .context
                        if isChg && !prevInHunk { hunks.append(out.count) }
                        prevInHunk = isChg
                        out.append(.line(
                            index: out.count,
                            kind: raw.kind,
                            oldLine: raw.oldLine,
                            newLine: raw.newLine,
                            text: raw.text,
                            changedRanges: raw.changedRanges
                        ))
                    }
                case let .fold(lo, hi):
                    let fid = "u:\(lo)-\(hi)"
                    if expandedFoldIds.contains(fid) {
                        prevInHunk = false
                        for idx in lo..<hi {
                            let raw = unifiedRaw[idx]
                            out.append(.line(
                                index: out.count,
                                kind: raw.kind,
                                oldLine: raw.oldLine,
                                newLine: raw.newLine,
                                text: raw.text,
                                changedRanges: raw.changedRanges
                            ))
                        }
                    } else {
                        prevInHunk = false
                        out.append(.fold(id: fid, hiddenCount: hi - lo, oldStart: lo, oldEnd: hi))
                    }
                }
            }
            return (out, hunks)
        }

        private func projectSplit(expandedFoldIds: Set<String>) -> (rows: [SplitRow], hunkIndices: [Int]) {
            if splitRaw.isEmpty { return ([], []) }
            let changedFlags = splitRaw.map(\.isChanged)
            let runs = computeVisibleRuns(changedFlags: changedFlags, margin: contextMargin, minCollapse: minCollapseCount)
            var out: [SplitRow] = []
            var hunks: [Int] = []
            var prevInHunk = false
            for run in runs {
                switch run {
                case let .slice(lo, hi):
                    for idx in lo..<hi {
                        let pair = splitRaw[idx]
                        if pair.isChanged && !prevInHunk { hunks.append(out.count) }
                        prevInHunk = pair.isChanged
                        out.append(.line(
                            index: out.count,
                            left: pair.left,
                            right: pair.right,
                            leftKind: pair.leftKind,
                            rightKind: pair.rightKind
                        ))
                    }
                case let .fold(lo, hi):
                    let fid = "s:\(lo)-\(hi)"
                    if expandedFoldIds.contains(fid) {
                        prevInHunk = false
                        for idx in lo..<hi {
                            let pair = splitRaw[idx]
                            out.append(.line(
                                index: out.count,
                                left: pair.left,
                                right: pair.right,
                                leftKind: pair.leftKind,
                                rightKind: pair.rightKind
                            ))
                        }
                    } else {
                        prevInHunk = false
                        out.append(.fold(id: fid, hiddenCount: hi - lo, oldStart: lo, oldEnd: hi))
                    }
                }
            }
            return (out, hunks)
        }
    }

    private enum VisibleRun {
        case slice(Int, Int)
        case fold(Int, Int)
    }

    public static func splitLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines: [String] = []
        lines.reserveCapacity(max(8, text.count / 40))
        var start = text.startIndex
        var idx = text.startIndex
        while idx < text.endIndex {
            let ch = text[idx]
            if ch == "\n" {
                lines.append(String(text[start..<idx]))
                idx = text.index(after: idx)
                start = idx
            } else if ch == "\r\n" {
                lines.append(String(text[start..<idx]))
                idx = text.index(after: idx)
                start = idx
            } else {
                idx = text.index(after: idx)
            }
        }
        if start < text.endIndex {
            lines.append(String(text[start..<text.endIndex]))
        } else if text.hasSuffix("\n") || text.hasSuffix("\r") {
            // Preserve trailing newline awareness cleanly without inventing an extra phantom line when empty.
        }
        return lines
    }

    public static func compute(
        oldText: String,
        newText: String,
        languageId: String = "text",
        contextMargin: Int = 3,
        minCollapseCount: Int = 4
    ) -> DiffDocument {
        let oldLines = splitLines(oldText)
        let newLines = splitLines(newText)
        let ops = diffRange(oldLines: oldLines, oldLo: 0, oldHi: oldLines.count, newLines: newLines, newLo: 0, newHi: newLines.count)

        var unifiedRaw: [RawLine] = []
        var splitRaw: [PairRow] = []
        var additions = 0
        var deletions = 0
        var hunkCount = 0

        var idx = 0
        var prevWasChange = false
        while idx < ops.count {
            if case let .equal(o, n) = ops[idx] {
                let text = newLines[n]
                let kind = conflictKind(for: text) ?? .context
                let raw = RawLine(kind: kind, oldLine: o + 1, newLine: n + 1, text: text, changedRanges: [])
                unifiedRaw.append(raw)
                splitRaw.append(PairRow(
                    left: DiffSideCell(lineNumber: o + 1, text: oldLines[o]),
                    right: DiffSideCell(lineNumber: n + 1, text: text),
                    leftKind: kind,
                    rightKind: kind,
                    isChanged: kind != .context
                ))
                prevWasChange = false
                idx += 1
                continue
            }

            // Collect contiguous delete/insert run to pair for intra-line highlights & split rows.
            var deletedOps: [Int] = []
            var insertedOps: [Int] = []
            while idx < ops.count {
                switch ops[idx] {
                case .equal:
                    break
                case let .delete(o):
                    deletedOps.append(o)
                    idx += 1
                    continue
                case let .insert(n):
                    insertedOps.append(n)
                    idx += 1
                    continue
                }
                break
            }

            if !prevWasChange { hunkCount += 1 }
            prevWasChange = true
            deletions += deletedOps.count
            additions += insertedOps.count

            let pairCount = min(deletedOps.count, insertedOps.count)
            var delHighlights: [[NSRange]] = Array(repeating: [], count: deletedOps.count)
            var insHighlights: [[NSRange]] = Array(repeating: [], count: insertedOps.count)
            for p in 0..<pairCount {
                let (dr, ir) = inlineDiffRanges(oldLines[deletedOps[p]], newLines[insertedOps[p]])
                delHighlights[p] = dr
                insHighlights[p] = ir
            }

            for (i, o) in deletedOps.enumerated() {
                let txt = oldLines[o]
                unifiedRaw.append(RawLine(kind: .removed, oldLine: o + 1, newLine: nil, text: txt, changedRanges: delHighlights[i]))
            }
            for (i, n) in insertedOps.enumerated() {
                let txt = newLines[n]
                let kind = conflictKind(for: txt) ?? .added
                unifiedRaw.append(RawLine(kind: kind, oldLine: nil, newLine: n + 1, text: txt, changedRanges: insHighlights[i]))
            }

            let maxRows = max(deletedOps.count, insertedOps.count)
            for r in 0..<maxRows {
                let leftCell: DiffSideCell? = r < deletedOps.count
                    ? DiffSideCell(lineNumber: deletedOps[r] + 1, text: oldLines[deletedOps[r]], changedRanges: delHighlights[r])
                    : nil
                let rightCell: DiffSideCell? = r < insertedOps.count
                    ? DiffSideCell(lineNumber: insertedOps[r] + 1, text: newLines[insertedOps[r]], changedRanges: insHighlights[r])
                    : nil
                let rightKind: DiffLineKind? = rightCell.map { conflictKind(for: $0.text) ?? .added }
                splitRaw.append(PairRow(
                    left: leftCell,
                    right: rightCell,
                    leftKind: leftCell != nil ? .removed : nil,
                    rightKind: rightKind,
                    isChanged: true
                ))
            }
        }

        return DiffDocument(
            oldLines: oldLines,
            newLines: newLines,
            additions: additions,
            deletions: deletions,
            hunkCount: hunkCount,
            languageId: languageId,
            unifiedRaw: unifiedRaw,
            splitRaw: splitRaw,
            contextMargin: contextMargin,
            minCollapseCount: minCollapseCount
        )
    }

    private static func conflictKind(for line: String) -> DiffLineKind? {
        if line.hasPrefix("<<<<<<<") { return .conflictStart }
        if line.hasPrefix("=======") && line.trimmingCharacters(in: .whitespaces) == "=======" { return .conflictMid }
        if line.hasPrefix(">>>>>>>") { return .conflictEnd }
        return nil
    }

    private static func computeVisibleRuns(changedFlags: [Bool], margin: Int, minCollapse: Int) -> [VisibleRun] {
        let n = changedFlags.count
        guard n > 0 else { return [] }
        if !changedFlags.contains(true) {
            return [.slice(0, n)]
        }
        var keep = Array(repeating: false, count: n)
        for i in 0..<n where changedFlags[i] {
            let lo = max(0, i - margin)
            let hi = min(n - 1, i + margin)
            for k in lo...hi { keep[k] = true }
        }
        var runs: [VisibleRun] = []
        var i = 0
        while i < n {
            let val = keep[i]
            var j = i + 1
            while j < n && keep[j] == val { j += 1 }
            if val {
                runs.append(.slice(i, j))
            } else if j - i < minCollapse {
                runs.append(.slice(i, j))
            } else {
                runs.append(.fold(i, j))
            }
            i = j
        }
        // Coalesce adjacent slices created by tiny unfolded gaps.
        var merged: [VisibleRun] = []
        for r in runs {
            if case let .slice(lo, hi) = r, case let .slice(pLo, pHi)? = merged.last, pHi == lo {
                merged[merged.count - 1] = .slice(pLo, hi)
            } else {
                merged.append(r)
            }
        }
        return merged
    }

    // MARK: Patience + Bounded Myers

    private static func diffRange(
        oldLines: [String], oldLo: Int, oldHi: Int,
        newLines: [String], newLo: Int, newHi: Int
    ) -> [Op] {
        var oLo = oldLo
        var oHi = oldHi
        var nLo = newLo
        var nHi = newHi
        var head: [Op] = []
        var tail: [Op] = []

        while oLo < oHi && nLo < nHi && oldLines[oLo] == newLines[nLo] {
            head.append(.equal(oldIdx: oLo, newIdx: nLo))
            oLo += 1
            nLo += 1
        }
        while oLo < oHi && nLo < nHi && oldLines[oHi - 1] == newLines[nHi - 1] {
            oHi -= 1
            nHi -= 1
            tail.append(.equal(oldIdx: oHi, newIdx: nHi))
        }
        tail.reverse()

        if oLo == oHi {
            for n in nLo..<nHi { head.append(.insert(newIdx: n)) }
            return head + tail
        }
        if nLo == nHi {
            for o in oLo..<oHi { head.append(.delete(oldIdx: o)) }
            return head + tail
        }

        // Patience unique-line LIS anchors for medium/large slices.
        if (oHi - oLo) + (nHi - nLo) > 8 {
            let anchors = patienceAnchors(oldLines: oldLines, oLo: oLo, oHi: oHi, newLines: newLines, nLo: nLo, nHi: nHi)
            if !anchors.isEmpty {
                var middle: [Op] = []
                var curO = oLo
                var curN = nLo
                for (ao, an) in anchors {
                    if curO < ao || curN < an {
                        middle.append(contentsOf: diffRange(oldLines: oldLines, oldLo: curO, oldHi: ao, newLines: newLines, newLo: curN, newHi: an))
                    }
                    middle.append(.equal(oldIdx: ao, newIdx: an))
                    curO = ao + 1
                    curN = an + 1
                }
                if curO < oHi || curN < nHi {
                    middle.append(contentsOf: diffRange(oldLines: oldLines, oldLo: curO, oldHi: oHi, newLines: newLines, newLo: curN, newHi: nHi))
                }
                return head + middle + tail
            }
        }

        let mid = myersDiff(oldLines: oldLines, oLo: oLo, oHi: oHi, newLines: newLines, nLo: nLo, nHi: nHi, maxEdits: 2000)
        return head + mid + tail
    }

    private static func patienceAnchors(
        oldLines: [String], oLo: Int, oHi: Int,
        newLines: [String], nLo: Int, nHi: Int
    ) -> [(Int, Int)] {
        var oldCounts: [String: Int] = [:]
        var oldPos: [String: Int] = [:]
        for o in oLo..<oHi {
            let s = oldLines[o]
            let c = (oldCounts[s] ?? 0) + 1
            oldCounts[s] = c
            if c == 1 { oldPos[s] = o } else { oldPos.removeValue(forKey: s) }
        }
        var newCounts: [String: Int] = [:]
        var newPos: [String: Int] = [:]
        for n in nLo..<nHi {
            let s = newLines[n]
            let c = (newCounts[s] ?? 0) + 1
            newCounts[s] = c
            if c == 1 { newPos[s] = n } else { newPos.removeValue(forKey: s) }
        }
        var pairs: [(o: Int, n: Int)] = []
        for o in oLo..<oHi {
            let s = oldLines[o]
            if oldCounts[s] == 1, newCounts[s] == 1, let n = newPos[s] {
                pairs.append((o, n))
            }
        }
        guard !pairs.isEmpty else { return [] }

        // Longest increasing subsequence on pair.n.
        var tails: [Int] = []
        var prev = Array(repeating: -1, count: pairs.count)
        for i in 0..<pairs.count {
            let val = pairs[i].n
            var lo = 0
            var hi = tails.count
            while lo < hi {
                let mid = (lo + hi) >> 1
                if pairs[tails[mid]].n < val { lo = mid + 1 } else { hi = mid }
            }
            if lo > 0 { prev[i] = tails[lo - 1] }
            if lo == tails.count { tails.append(i) } else { tails[lo] = i }
        }
        var lis: [(Int, Int)] = []
        var k = tails.last ?? -1
        while k >= 0 {
            lis.append((pairs[k].o, pairs[k].n))
            k = prev[k]
        }
        lis.reverse()
        return lis
    }

    private static func myersDiff(
        oldLines: [String], oLo: Int, oHi: Int,
        newLines: [String], nLo: Int, nHi: Int,
        maxEdits: Int
    ) -> [Op] {
        let N = oHi - oLo
        let M = nHi - nLo
        if N == 0 { return (nLo..<nHi).map { .insert(newIdx: $0) } }
        if M == 0 { return (oLo..<oHi).map { .delete(oldIdx: $0) } }

        let maxD = min(N + M, maxEdits)
        let offset = maxD
        var v = Array(repeating: 0, count: 2 * maxD + 1)
        var trace: [[Int]] = []
        trace.reserveCapacity(min(maxD + 1, 256))

        var solvedD: Int?
        outer: for d in 0...maxD {
            trace.append(v)
            var k = -d
            while k <= d {
                let xStart: Int
                if k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]) {
                    xStart = v[offset + k + 1]
                } else {
                    xStart = v[offset + k - 1] + 1
                }
                var x = xStart
                var y = x - k
                while x < N && y < M && oldLines[oLo + x] == newLines[nLo + y] {
                    x += 1
                    y += 1
                }
                v[offset + k] = x
                if x >= N && y >= M {
                    solvedD = d
                    break outer
                }
                k += 2
            }
        }

        guard let finalD = solvedD else {
            // Bounded fallback for huge divergent blocks so rendering stays instant.
            var out: [Op] = []
            out.reserveCapacity(N + M)
            for o in oLo..<oHi { out.append(.delete(oldIdx: o)) }
            for n in nLo..<nHi { out.append(.insert(newIdx: n)) }
            return out
        }

        var revOps: [Op] = []
        var x = N
        var y = M
        for d in stride(from: finalD, through: 0, by: -1) {
            let vd = trace[d]
            let k = x - y
            let prevK: Int
            if k == -d || (k != d && vd[offset + k - 1] < vd[offset + k + 1]) {
                prevK = k + 1
            } else {
                prevK = k - 1
            }
            let prevX = vd[offset + prevK]
            let prevY = prevX - prevK
            while x > prevX && y > prevY {
                x -= 1
                y -= 1
                revOps.append(.equal(oldIdx: oLo + x, newIdx: nLo + y))
            }
            if d > 0 {
                if x == prevX {
                    y -= 1
                    revOps.append(.insert(newIdx: nLo + y))
                } else {
                    x -= 1
                    revOps.append(.delete(oldIdx: oLo + x))
                }
            }
        }
        return revOps.reversed()
    }

    /// UTF-16 common prefix + suffix narrowing matching `viewer.js` `inlineDiff` range semantics.
    public static func inlineDiffRanges(_ oldLine: String, _ newLine: String) -> (oldRanges: [NSRange], newRanges: [NSRange]) {
        let oldU = Array(oldLine.utf16)
        let newU = Array(newLine.utf16)
        var prefix = 0
        let minLen = min(oldU.count, newU.count)
        while prefix < minLen && oldU[prefix] == newU[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < (oldU.count - prefix) && suffix < (newU.count - prefix)
                && oldU[oldU.count - 1 - suffix] == newU[newU.count - 1 - suffix] {
            suffix += 1
        }
        let oldLen = oldU.count - prefix - suffix
        let newLen = newU.count - prefix - suffix
        // Skip full-line highlight noise if almost nothing matched and lines are completely distinct.
        if prefix == 0 && suffix == 0 && oldLen > 0 && newLen > 0 {
            return ([NSRange(location: 0, length: oldU.count)], [NSRange(location: 0, length: newU.count)])
        }
        let oRanges = oldLen > 0 ? [NSRange(location: prefix, length: oldLen)] : []
        let nRanges = newLen > 0 ? [NSRange(location: prefix, length: newLen)] : []
        return (oRanges, nRanges)
    }
}

/// Fast case-insensitive line/column search index for source and diff rows.
public struct ZeroKitSearchMatch: Hashable, Sendable {
    public let rowIndex: Int
    public let utf16Range: NSRange
    public let isRightSide: Bool

    public init(rowIndex: Int, utf16Range: NSRange, isRightSide: Bool = false) {
        self.rowIndex = rowIndex
        self.utf16Range = utf16Range
        self.isRightSide = isRightSide
    }
}

public enum ZeroKitSearchEngine {
    public static func findAll(query: String, inLines lines: [String]) -> [ZeroKitSearchMatch] {
        guard !query.isEmpty else { return [] }
        var out: [ZeroKitSearchMatch] = []
        for (idx, line) in lines.enumerated() {
            let ns = line as NSString
            var searchStart = 0
            while searchStart < ns.length {
                let r = ns.range(of: query, options: [.caseInsensitive], range: NSRange(location: searchStart, length: ns.length - searchStart))
                if r.location == NSNotFound || r.length == 0 { break }
                out.append(ZeroKitSearchMatch(rowIndex: idx, utf16Range: r))
                searchStart = r.location + r.length
            }
        }
        return out
    }

    public static func findAll(query: String, inUnified rows: [ZeroKitDiffEngine.UnifiedRow]) -> [ZeroKitSearchMatch] {
        guard !query.isEmpty else { return [] }
        var out: [ZeroKitSearchMatch] = []
        for (idx, row) in rows.enumerated() {
            guard case let .line(_, _, _, _, text, _) = row else { continue }
            let ns = text as NSString
            var searchStart = 0
            while searchStart < ns.length {
                let r = ns.range(of: query, options: [.caseInsensitive], range: NSRange(location: searchStart, length: ns.length - searchStart))
                if r.location == NSNotFound || r.length == 0 { break }
                out.append(ZeroKitSearchMatch(rowIndex: idx, utf16Range: r))
                searchStart = r.location + r.length
            }
        }
        return out
    }

    public static func findAll(query: String, inSplit rows: [ZeroKitDiffEngine.SplitRow]) -> [ZeroKitSearchMatch] {
        guard !query.isEmpty else { return [] }
        var out: [ZeroKitSearchMatch] = []
        for (idx, row) in rows.enumerated() {
            guard case let .line(_, left, right, _, _) = row else { continue }
            for (cell, isRight) in [(left, false), (right, true)] {
                guard let text = cell?.text else { continue }
                let ns = text as NSString
                var searchStart = 0
                while searchStart < ns.length {
                    let r = ns.range(of: query, options: [.caseInsensitive], range: NSRange(location: searchStart, length: ns.length - searchStart))
                    if r.location == NSNotFound || r.length == 0 { break }
                    out.append(ZeroKitSearchMatch(rowIndex: idx, utf16Range: r, isRightSide: isRight))
                    searchStart = r.location + r.length
                }
            }
        }
        return out
    }
}
