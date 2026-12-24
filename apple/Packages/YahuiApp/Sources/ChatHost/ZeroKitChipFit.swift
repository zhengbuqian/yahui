import CoreGraphics
import Foundation

/// Which of the row's items under the Mac message box are shown, and how wide, for the width the row has: an item is
/// shown whole or not at all, and the items give up room in a fixed order as the row gets narrower:
/// 1. the read-only labels leave whole, the rightmost first, into one quiet "…" item that lists them;
/// 2. the "…" item leaves;
/// 3. the items that shorten (the model) shorten with a tail ellipsis, by what is missing, down to their minimum;
/// 4. the context reading's percentage leaves, its ring stays;
/// 5. the ring leaves;
/// 6. the items that shorten leave whole;
/// 7. the fixed items (the effort) leave, the rightmost first; the row then holds nothing.
/// So the model is whole while anything before it can still leave, and no item grows while the row narrows. The
/// result depends only on the widths passed in, so a pane dragged narrower and wider passes through the same states
/// in both directions.
public enum ZeroKitChipFit {
    public enum Role: Equatable, Sendable {
        /// Shortens with a tail ellipsis, never below `minimum` (its width at eight characters and the ellipsis).
        case shortens(minimum: CGFloat)
        /// Never shortens; leaves only when nothing else is left to give.
        case fixed
        /// A read-only label: leaves whole, first.
        case label
    }

    public struct Item: Equatable, Sendable {
        public let id: String
        /// Its width shown whole.
        public let width: CGFloat
        public let role: Role
        public init(id: String, width: CGFloat, role: Role) {
            self.id = id
            self.width = width
            self.role = role
        }
    }

    /// The context reading after the items: its width with the percentage, its width as the ring alone, and the gap
    /// before it.
    public struct Reading: Equatable, Sendable {
        public let full: CGFloat
        public let ring: CGFloat
        public let gap: CGFloat
        public init(full: CGFloat, ring: CGFloat, gap: CGFloat) {
            self.full = full
            self.ring = ring
            self.gap = gap
        }
    }

    /// How much of the context reading is shown.
    public enum ReadingShown: Int, Equatable, Sendable { case full, ring, none }

    public struct Fit: Equatable, Sendable {
        /// The items shown, in row order, with the width each is given (its own width unless it shortens).
        public var shown: [(id: String, width: CGFloat)]
        /// The labels that left, in row order.
        public var left: [String]
        /// The "…" item is shown.
        public var more: Bool
        public var reading: ReadingShown

        public static func == (a: Fit, b: Fit) -> Bool {
            a.left == b.left && a.more == b.more && a.reading == b.reading && a.shown.map(\.id) == b.shown.map(\.id)
                && a.shown.map(\.width) == b.shown.map(\.width)
        }

        public func width(of id: String) -> CGFloat? { shown.first { $0.id == id }?.width }
    }

    /// - Parameters:
    ///   - items: the row's items in order.
    ///   - available: the width the items and the reading share.
    ///   - spacing: the gap between two items (the "…" item included).
    ///   - moreWidth: the "…" item's width.
    ///   - reading: the context reading after the items, nil if there is none.
    public static func fit(_ items: [Item], available: CGFloat, spacing: CGFloat, moreWidth: CGFloat,
                           reading: Reading? = nil) -> Fit {
        var fit = Fit(shown: items.map { ($0.id, $0.width) }, left: [], more: false, reading: reading == nil ? .none : .full)
        func used(_ f: Fit) -> CGFloat {
            let widths = f.shown.map(\.width) + (f.more ? [moreWidth] : [])
            let chips = widths.reduce(0, +) + spacing * CGFloat(max(0, widths.count - 1))
            let tail: CGFloat = switch (f.reading, reading) {
            case (.full, let r?): r.gap + r.full
            case (.ring, let r?): r.gap + r.ring
            default: 0
            }
            return chips + tail
        }
        func role(_ id: String) -> Role { items.first { $0.id == id }!.role }
        if used(fit) <= available { return fit }

        // 1. Labels leave, the rightmost first.
        for item in items.reversed() where item.role == .label {
            fit.shown.removeAll { $0.id == item.id }
            fit.left.insert(item.id, at: 0)
            fit.more = true
            if used(fit) <= available { return fit }
        }

        // 2. The "…" item leaves.
        if fit.more {
            fit.more = false
            if used(fit) <= available { return fit }
        }

        // 3. The shortening items give up what is missing, in row order, down to their minimum.
        var excess = used(fit) - available
        for i in fit.shown.indices where excess > 0 {
            guard case .shortens(let minimum) = role(fit.shown[i].id) else { continue }
            let give = max(0, min(excess, fit.shown[i].width - minimum))
            fit.shown[i].width -= give
            excess -= give
        }
        if excess <= 0 { return fit }

        // 4. The reading's percentage leaves; 5. its ring leaves.
        for shown in [ReadingShown.ring, .none] where fit.reading.rawValue < shown.rawValue {
            fit.reading = shown
            if used(fit) <= available { return fit }
        }

        // 6. The shortening items leave whole.
        for item in fit.shown.reversed() where role(item.id) != .fixed {
            fit.shown.removeAll { $0.id == item.id }
            if used(fit) <= available { return fit }
        }
        // 7. The fixed items leave, the rightmost first.
        for item in fit.shown.reversed() {
            fit.shown.removeAll { $0.id == item.id }
            if used(fit) <= available { return fit }
        }
        return fit
    }

    /// The text a shortening item is measured with at its minimum: its first eight characters and the ellipsis; nil
    /// when the text is that short already.
    public static func minimumText(_ text: String) -> String? {
        text.count > 8 ? String(text.prefix(8)) + "…" : nil
    }
}
