import Foundation

/// Lightweight, single-pass multi-language syntax highlighter for ZeroKit Metal code blocks.
/// Tracks block comments (`/* ... */`) and triple-quoted strings across lines so scrolling
/// and syntax coloring stay deterministic and fast.
public enum ZeroKitCodeHighlighter {
    public enum TokenRole: Equatable, Sendable {
        case plain
        case keyword
        case type
        case string
        case number
        case comment
        case attribute
        case function
        case diffAdd
        case diffRemove
        case diffHunk
    }

    public struct Span: Equatable, Sendable {
        public let role: TokenRole
        public let text: String

        public init(role: TokenRole, text: String) {
            self.role = role
            self.text = text
        }
    }

    private struct Profile {
        let keywords: Set<String>
        let types: Set<String>
        let lineComments: [String]
        let supportsBlockComment: Bool
        let isDiff: Bool
        let isShell: Bool
        let isMarkup: Bool
    }

    public static func highlight(lines: [String], language: String?) -> [[Span]] {
        let lang = (language ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let profile = Self.profile(for: lang)
        var out: [[Span]] = []
        out.reserveCapacity(lines.count)
        var inBlockComment = false
        var inTripleQuote = false

        for line in lines {
            if profile.isDiff {
                out.append(highlightDiffLine(line))
            } else {
                out.append(highlightCodeLine(line, profile: profile, inBlockComment: &inBlockComment, inTripleQuote: &inTripleQuote))
            }
        }
        return out
    }

    private static func highlightDiffLine(_ line: String) -> [Span] {
        if line.hasPrefix("@@") {
            return [Span(role: .diffHunk, text: line)]
        }
        if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") || line.hasPrefix("index ") {
            return [Span(role: .comment, text: line)]
        }
        if line.hasPrefix("+") {
            return [Span(role: .diffAdd, text: line)]
        }
        if line.hasPrefix("-") {
            return [Span(role: .diffRemove, text: line)]
        }
        return [Span(role: .plain, text: line)]
    }

    private static func highlightCodeLine(
        _ line: String,
        profile: Profile,
        inBlockComment: inout Bool,
        inTripleQuote: inout Bool
    ) -> [Span] {
        guard !line.isEmpty else { return [] }
        var spans: [Span] = []
        var i = line.startIndex

        func append(_ role: TokenRole, _ text: String) {
            guard !text.isEmpty else { return }
            if let last = spans.last, last.role == role {
                spans[spans.count - 1] = Span(role: role, text: last.text + text)
            } else {
                spans.append(Span(role: role, text: text))
            }
        }

        while i < line.endIndex {
            if inBlockComment {
                if let close = line[i...].range(of: "*/") {
                    append(.comment, String(line[i..<close.upperBound]))
                    inBlockComment = false
                    i = close.upperBound
                    continue
                } else {
                    append(.comment, String(line[i...]))
                    break
                }
            }

            if inTripleQuote {
                if let close = line[i...].range(of: "\"\"\"") {
                    append(.string, String(line[i..<close.upperBound]))
                    inTripleQuote = false
                    i = close.upperBound
                    continue
                } else {
                    append(.string, String(line[i...]))
                    break
                }
            }

            let rest = line[i...]

            // Line comments
            var matchedLineComment = false
            for lc in profile.lineComments {
                if rest.hasPrefix(lc) {
                    append(.comment, String(rest))
                    i = line.endIndex
                    matchedLineComment = true
                    break
                }
            }
            if matchedLineComment { break }

            // Block comment /* ... */
            if profile.supportsBlockComment && rest.hasPrefix("/*") {
                let after = line.index(i, offsetBy: 2)
                if let close = line[after...].range(of: "*/") {
                    append(.comment, String(line[i..<close.upperBound]))
                    i = close.upperBound
                } else {
                    append(.comment, String(rest))
                    inBlockComment = true
                    break
                }
                continue
            }

            // Triple quote string """..."""
            if rest.hasPrefix("\"\"\"") {
                let after = line.index(i, offsetBy: 3)
                if let close = line[after...].range(of: "\"\"\"") {
                    append(.string, String(line[i..<close.upperBound]))
                    i = close.upperBound
                } else {
                    append(.string, String(rest))
                    inTripleQuote = true
                    break
                }
                continue
            }

            let ch = line[i]

            // Quoted strings
            if ch == "\"" || ch == "'" || (profile.isShell && ch == "`") {
                let quote = ch
                var j = line.index(after: i)
                while j < line.endIndex {
                    let cur = line[j]
                    if cur == "\\" {
                        let next = line.index(after: j)
                        if next < line.endIndex { j = line.index(after: next); continue }
                    }
                    if cur == quote {
                        j = line.index(after: j)
                        break
                    }
                    j = line.index(after: j)
                }
                append(.string, String(line[i..<j]))
                i = j
                continue
            }

            // Attributes / Macros / Directives (@main, #if, #[derive])
            if ch == "@" || (ch == "#" && !profile.lineComments.contains("#")) {
                var j = line.index(after: i)
                while j < line.endIndex && (line[j].isLetter || line[j].isNumber || line[j] == "_") {
                    j = line.index(after: j)
                }
                append(.attribute, String(line[i..<j]))
                i = j
                continue
            }

            // Markup tag (<div, </div)
            if profile.isMarkup && ch == "<" {
                var j = line.index(after: i)
                if j < line.endIndex && line[j] == "/" { j = line.index(after: j) }
                while j < line.endIndex && (line[j].isLetter || line[j].isNumber || line[j] == "-" || line[j] == "_") {
                    j = line.index(after: j)
                }
                if j > line.index(after: i) {
                    append(.keyword, String(line[i..<j]))
                    i = j
                    continue
                }
            }

            // Numbers
            if ch.isNumber && (i == line.startIndex || !isIdentChar(line[line.index(before: i)])) {
                var j = line.index(after: i)
                while j < line.endIndex && (line[j].isHexDigit || line[j] == "." || line[j] == "_" || line[j] == "x" || line[j] == "X" || line[j] == "b" || line[j] == "o") {
                    j = line.index(after: j)
                }
                append(.number, String(line[i..<j]))
                i = j
                continue
            }

            // Identifiers / Keywords / Types / Function calls
            if isIdentStart(ch) {
                var j = line.index(after: i)
                while j < line.endIndex && isIdentChar(line[j]) {
                    j = line.index(after: j)
                }
                let word = String(line[i..<j])
                if profile.keywords.contains(word) {
                    append(.keyword, word)
                } else if profile.types.contains(word) || (word.first?.isUppercase == true && word.contains { $0.isLowercase }) {
                    append(.type, word)
                } else if j < line.endIndex && line[j] == "(" {
                    append(.function, word)
                } else {
                    append(.plain, word)
                }
                i = j
                continue
            }

            append(.plain, String(ch))
            i = line.index(after: i)
        }

        return spans
    }

    private static func isIdentStart(_ ch: Character) -> Bool {
        ch.isLetter || ch == "_"
    }

    private static func isIdentChar(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "_"
    }

    private static func profile(for lang: String) -> Profile {
        switch lang {
        case "diff", "patch":
            return Profile(keywords: [], types: [], lineComments: [], supportsBlockComment: false, isDiff: true, isShell: false, isMarkup: false)
        case "swift":
            return Profile(
                keywords: ["import", "struct", "class", "enum", "protocol", "extension", "func", "init", "deinit",
                           "let", "var", "if", "else", "guard", "switch", "case", "default", "for", "while", "repeat",
                           "return", "throw", "throws", "try", "catch", "await", "async", "public", "private",
                           "internal", "fileprivate", "open", "static", "final", "weak", "unowned", "mutating",
                           "self", "Self", "super", "true", "false", "nil", "in", "where", "as", "is", "do", "defer"],
                types: ["String", "Int", "UInt", "UInt64", "Float", "Double", "Bool", "Data", "URL", "UUID", "Date",
                        "CGFloat", "CGPoint", "CGSize", "CGRect", "CGImage", "NSView", "NSWindow", "NSColor", "View", "Task"],
                lineComments: ["//"], supportsBlockComment: true, isDiff: false, isShell: false, isMarkup: false
            )
        case "rust", "rs":
            return Profile(
                keywords: ["use", "mod", "pub", "crate", "super", "self", "Self", "fn", "struct", "enum", "trait",
                           "impl", "for", "in", "let", "mut", "const", "static", "if", "else", "match", "loop",
                           "while", "return", "break", "continue", "async", "await", "move", "ref", "type", "where",
                           "true", "false", "unsafe", "dyn", "as"],
                types: ["String", "str", "Vec", "Option", "Result", "Box", "Arc", "Rc", "HashMap", "BTreeMap",
                        "usize", "isize", "u8", "u16", "u32", "u64", "i32", "i64", "f32", "f64", "bool"],
                lineComments: ["//"], supportsBlockComment: true, isDiff: false, isShell: false, isMarkup: false
            )
        case "python", "py":
            return Profile(
                keywords: ["import", "from", "as", "def", "class", "return", "yield", "if", "elif", "else", "for",
                           "while", "break", "continue", "pass", "try", "except", "finally", "raise", "with",
                           "lambda", "async", "await", "and", "or", "not", "in", "is", "True", "False", "None", "self"],
                types: ["int", "float", "str", "bool", "list", "dict", "set", "tuple", "bytes", "Path", "Any", "Optional"],
                lineComments: ["#"], supportsBlockComment: false, isDiff: false, isShell: false, isMarkup: false
            )
        case "js", "javascript", "ts", "typescript", "jsx", "tsx":
            return Profile(
                keywords: ["import", "export", "from", "default", "function", "const", "let", "var", "class",
                           "extends", "implements", "interface", "type", "enum", "if", "else", "switch", "case",
                           "for", "while", "do", "return", "throw", "try", "catch", "finally", "async", "await",
                           "new", "this", "super", "true", "false", "null", "undefined", "typeof", "in", "of"],
                types: ["string", "number", "boolean", "void", "any", "unknown", "never", "Promise", "Array", "Map", "Set", "Record"],
                lineComments: ["//"], supportsBlockComment: true, isDiff: false, isShell: false, isMarkup: lang == "jsx" || lang == "tsx"
            )
        case "go", "golang":
            return Profile(
                keywords: ["package", "import", "func", "type", "struct", "interface", "map", "chan", "var", "const",
                           "if", "else", "switch", "case", "default", "for", "range", "return", "go", "defer",
                           "select", "break", "continue", "fallthrough", "true", "false", "nil"],
                types: ["string", "int", "int64", "uint64", "float64", "bool", "byte", "rune", "error", "any", "Context"],
                lineComments: ["//"], supportsBlockComment: true, isDiff: false, isShell: false, isMarkup: false
            )
        case "c", "cpp", "c++", "cc", "h", "hpp", "objc", "metal", "msl":
            return Profile(
                keywords: ["include", "define", "struct", "class", "enum", "namespace", "using", "template", "typename",
                           "const", "constexpr", "static", "inline", "virtual", "override", "if", "else", "switch",
                           "case", "for", "while", "return", "break", "continue", "true", "false", "nullptr", "NULL",
                           "kernel", "vertex", "fragment", "device", "constant", "thread", "threadgroup"],
                types: ["void", "int", "unsigned", "size_t", "uint32_t", "uint64_t", "float", "double", "bool", "half",
                        "float2", "float3", "float4", "half4", "texture2d", "sampler"],
                lineComments: ["//"], supportsBlockComment: true, isDiff: false, isShell: false, isMarkup: false
            )
        case "sh", "bash", "zsh", "shell":
            return Profile(
                keywords: ["if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "case", "esac",
                           "function", "return", "exit", "export", "local", "set", "unset", "source", "true", "false"],
                types: ["echo", "cd", "git", "cargo", "swift", "python3", "node", "npm", "ssh", "rsync", "grep", "rg"],
                lineComments: ["#"], supportsBlockComment: false, isDiff: false, isShell: true, isMarkup: false
            )
        case "json", "jsonc":
            return Profile(
                keywords: ["true", "false", "null"], types: [],
                lineComments: lang == "jsonc" ? ["//"] : [], supportsBlockComment: false, isDiff: false, isShell: false, isMarkup: false
            )
        case "yaml", "yml", "toml":
            return Profile(
                keywords: ["true", "false", "null", "yes", "no"], types: [],
                lineComments: ["#"], supportsBlockComment: false, isDiff: false, isShell: false, isMarkup: false
            )
        case "sql":
            return Profile(
                keywords: ["SELECT", "FROM", "WHERE", "JOIN", "LEFT", "RIGHT", "INNER", "ON", "GROUP", "BY", "ORDER",
                           "LIMIT", "INSERT", "INTO", "VALUES", "UPDATE", "SET", "DELETE", "CREATE", "TABLE", "AS",
                           "AND", "OR", "NOT", "NULL", "TRUE", "FALSE",
                           "select", "from", "where", "join", "on", "group", "by", "order", "limit", "as", "and", "or"],
                types: ["INT", "BIGINT", "TEXT", "VARCHAR", "BOOLEAN", "TIMESTAMP", "JSONB"],
                lineComments: ["--"], supportsBlockComment: true, isDiff: false, isShell: false, isMarkup: false
            )
        case "html", "xml", "svg":
            return Profile(
                keywords: [], types: [], lineComments: [], supportsBlockComment: false, isDiff: false, isShell: false, isMarkup: true
            )
        case "mermaid":
            return Profile(
                keywords: ["flowchart", "graph", "sequenceDiagram", "classDiagram", "stateDiagram", "erDiagram",
                           "gantt", "pie", "subgraph", "end", "participant", "actor", "note", "loop", "alt", "else",
                           "LR", "TD", "TB", "RL", "BT", "style", "classDef", "click"],
                types: [], lineComments: ["%%"], supportsBlockComment: false, isDiff: false, isShell: false, isMarkup: false
            )
        default:
            return Profile(
                keywords: ["func", "fn", "def", "function", "class", "struct", "enum", "let", "const", "var",
                           "if", "else", "for", "while", "return", "import", "export", "true", "false", "null", "nil"],
                types: [], lineComments: ["//", "#"], supportsBlockComment: true, isDiff: false, isShell: false, isMarkup: false
            )
        }
    }
}
