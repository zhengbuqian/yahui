import Foundation

/// A machine named with one of its runtimes, as every list on iPhone and iPad writes it ("machine-a ·
/// herdr-core · main"; Reorder's "machine-a · herdr-core · main · Home"). The runtime (backend and session)
/// is kept whole: never cut, never broken inside a word or at a hyphen. When the line is too long the
/// machine's name gives way first, cut at its end, then what follows the runtime. Without a runtime (the
/// machine runs one) the machine's name alone.
public struct RuntimeLabel: Equatable, Sendable {
    /// How a piece of the line gives way when the line is too long.
    public enum Fit: Int, Equatable, Sendable {
        /// Cut at its end first (the machine's name).
        case givesFirst = 0
        /// Cut at its end once the first has given all it can (what follows the runtime).
        case givesNext = 1
        /// Kept whole (the runtime, a template's own words).
        case whole = 2
    }

    public struct Piece: Equatable, Sendable {
        public var text: String
        public var fit: Fit

        public init(text: String, fit: Fit) {
            self.text = text
            self.fit = fit
        }
    }

    public static let separator = " · "

    /// The machine's name (on Projects after the project's).
    public var machine: String
    /// The runtime's backend and session; nil: the machine runs one runtime.
    public var runtime: String?
    /// After the runtime (Reorder: a group under the machine).
    public var after: String?
    /// A template's own words before and after the label (`within`), kept whole.
    public var lead = ""
    public var end = ""

    public init(machine: String, runtime: String? = nil, after: String? = nil) {
        self.machine = machine
        self.runtime = runtime
        self.after = after
    }

    /// The pieces of the one-line form, in order; each separator goes with the piece it introduces.
    public var pieces: [Piece] {
        var out: [Piece] = []
        if !lead.isEmpty { out.append(Piece(text: lead, fit: .whole)) }
        out.append(Piece(text: machine, fit: .givesFirst))
        if let runtime { out.append(Piece(text: Self.separator + runtime, fit: .whole)) }
        if let after { out.append(Piece(text: Self.separator + after, fit: .givesNext)) }
        if !end.isEmpty { out.append(Piece(text: end, fit: .whole)) }
        return out
    }

    /// The whole line, as one string (accessibility, identifiers, search).
    public var text: String { pieces.map(\.text).joined() }

    /// The label inside the app's string `key` with one `%@` ("%@ (offline)"): the string's own words
    /// are kept whole.
    public func within(_ key: String) -> RuntimeLabel {
        let marker = "\u{FFFC}"
        let s = L10n.t(key, marker)
        guard let r = s.range(of: marker) else { return self }
        var out = self
        out.lead = String(s[..<r.lowerBound]) + lead
        out.end = end + String(s[r.upperBound...])
        return out
    }
}

extension AppPreferences {
    /// A machine's runtime as iPhone and iPad write it after the machine's name (`RuntimeLabel.runtime`), by
    /// "Show backends" (`showBackends`): itself while on; nil while off, the machine's name alone. Off changes only
    /// the words: a machine's runtimes keep their own sections and rows, also when two then read the same.
    public func shownRuntime(_ runtime: String?) -> String? { showBackends ? runtime : nil }
}
