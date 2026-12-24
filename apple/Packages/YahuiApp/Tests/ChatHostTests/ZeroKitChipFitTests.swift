import CoreGraphics
import Testing
@testable import ChatHost

/// The rule fitting the row under the Mac message box: read-only labels leave whole (the rightmost first) into the
/// "…" item, then the "…" item leaves, then the model shortens by what is missing down to eight characters and the
/// ellipsis, then the reading's percentage leaves, then its ring, then the model whole, then the effort.
@Suite("ZeroKit chip fit")
struct ZeroKitChipFitTests {
    // Widths of a row of chips as drawn: model "GPT-6-Luna", effort "low", three read-only labels, the "…" item and
    // the context reading "4%" (its ring alone 11) after a gap of 8.
    static let modelMinimum: CGFloat = 70
    static let items: [ZeroKitChipFit.Item] = [
        .init(id: "model", width: 79, role: .shortens(minimum: modelMinimum)),
        .init(id: "effort", width: 33, role: .fixed),
        .init(id: "approval", width: 58, role: .label),
        .init(id: "sandbox", width: 86, role: .label),
        .init(id: "profile", width: 40, role: .label),
    ]
    static let more: CGFloat = 16
    static let reading = ZeroKitChipFit.Reading(full: 33, ring: 11, gap: 8)

    /// The width the chips get in a pane `pane` wide: the box's gutters (24 each side), the bar's insets (12 each
    /// side), the attach button (16) and the send button (24) with their gaps (8 each).
    static func row(pane: CGFloat) -> CGFloat { pane - 48 - 24 - 16 - 8 - 24 - 8 }

    static func fit(available: CGFloat, items: [ZeroKitChipFit.Item] = items) -> ZeroKitChipFit.Fit {
        ZeroKitChipFit.fit(items, available: available, spacing: 6, moreWidth: more, reading: reading)
    }

    static func fit(pane: CGFloat) -> ZeroKitChipFit.Fit { fit(available: row(pane: pane)) }

    static func used(_ f: ZeroKitChipFit.Fit) -> CGFloat {
        let n = f.shown.count + (f.more ? 1 : 0)
        let tail: CGFloat = switch f.reading {
        case .full: reading.gap + reading.full
        case .ring: reading.gap + reading.ring
        case .none: 0
        }
        return f.shown.map(\.width).reduce(0, +) + (f.more ? more : 0) + 6 * CGFloat(max(0, n - 1)) + tail
    }

    @Test func wideShowsEverythingWhole() {
        let f = Self.fit(pane: 720)
        #expect(f.shown.map(\.id) == ["model", "effort", "approval", "sandbox", "profile"])
        #expect(f.left.isEmpty && !f.more && f.reading == .full)
        #expect(f.width(of: "model") == 79)
    }

    /// The labels leave the rightmost first; the "…" item lists them in row order.
    @Test func labelsLeaveRightmostFirst() {
        let all = Self.used(Self.fit(pane: 720))
        let oneLeft = Self.fit(available: all - 1)
        #expect(oneLeft.left == ["profile"] && oneLeft.more)
        #expect(oneLeft.width(of: "model") == 79, "the model is whole while a label can still leave")
        let twoLeft = Self.fit(available: Self.used(oneLeft) - 1)
        #expect(twoLeft.left == ["sandbox", "profile"])
        #expect(twoLeft.shown.map(\.id) == ["model", "effort", "approval"])
    }

    /// At the narrow pane of the report (366 pt) the model reads at least eight characters and the effort is whole.
    @Test func narrowPaneKeepsModelAndEffortReadable() {
        let f = Self.fit(pane: 366)
        #expect((f.width(of: "model") ?? 0) >= Self.modelMinimum)
        #expect(f.width(of: "effort") == 33)
        #expect(f.more && f.reading == .full, "the labels that left are listed")
        #expect(Self.used(f) <= Self.row(pane: 366))
        for id in ["approval", "sandbox", "profile"] {
            #expect(f.left.contains(id) || f.width(of: id) == Self.items.first { $0.id == id }!.width, "\(id) whole or gone")
        }
    }

    /// The "…" item leaves once every label has left; only then the model shortens, by exactly what is missing,
    /// never below its minimum.
    @Test func moreLeavesThenModelShortens() {
        let labelsGone = 79 + 6 + 33 + 6 + Self.more + 8 + 33
        let moreGone = Self.fit(available: labelsGone - 5)
        #expect(moreGone.left == ["approval", "sandbox", "profile"] && !moreGone.more)
        #expect(moreGone.width(of: "model") == 79, "the model is whole while the \"…\" item can still leave")
        let bare = Self.used(moreGone)
        let shorter = Self.fit(available: bare - 4)
        #expect(!shorter.more && shorter.shown.map(\.id) == ["model", "effort"] && shorter.reading == .full)
        #expect(shorter.width(of: "model") == 75)
    }

    /// Past the model's minimum: the percentage leaves (the ring stays), then the ring, then the model whole, then
    /// the effort; the row then holds nothing.
    @Test func afterTheModelsMinimumWholeItemsLeave() {
        let atMinimum = 70 + 6 + 33 + 8 + 33  // 150
        let f1 = Self.fit(available: CGFloat(atMinimum))
        #expect(f1.width(of: "model") == Self.modelMinimum && f1.reading == .full)
        let f2 = Self.fit(available: CGFloat(atMinimum - 1))
        #expect(f2.reading == .ring && f2.width(of: "model") == Self.modelMinimum, "the percentage leaves, the ring stays")
        let f3 = Self.fit(available: 70 + 6 + 33 + 8 + 11 - 1)
        #expect(f3.reading == .none && f3.shown.map(\.id) == ["model", "effort"], "the ring leaves")
        let f4 = Self.fit(available: 70 + 6 + 33 - 1)
        #expect(f4.shown.map(\.id) == ["effort"] && f4.width(of: "effort") == 33, "the model leaves whole")
        let f5 = Self.fit(available: 32)
        #expect(f5.shown.isEmpty && !f5.more && f5.reading == .none, "the effort leaves too")
    }

    /// Without read-only labels there is no "…" item; the model shortens first.
    @Test func noLabelsNoMoreItem() {
        let f = Self.fit(available: 79 + 6 + 33 + 8 + 33 - 4, items: Array(Self.items.prefix(2)))
        #expect(!f.more && f.left.isEmpty)
        #expect(f.width(of: "model") == 75)
    }

    /// A sweep from 720 pt to 160 pt and back: the same state at the same width in both directions, every step
    /// gives up room or keeps it (no item grows, nothing comes back), every state fits, and no item is drawn shorter
    /// than its rule allows.
    @Test func sweepIsMonotonicAndTheSameBothWays() {
        let down = stride(from: CGFloat(720), through: 160, by: -1).map { ($0, Self.fit(pane: $0)) }
        let up = stride(from: CGFloat(160), through: 720, by: 1).map { ($0, Self.fit(pane: $0)) }
        #expect(down.map(\.1) == up.reversed().map(\.1))

        for (a, b) in zip(down, down.dropFirst()) {
            #expect(Set(b.1.shown.map(\.id)).isSubset(of: Set(a.1.shown.map(\.id))), "\(b.0): nothing comes back")
            #expect(b.1.left.count >= a.1.left.count)
            #expect(!(b.1.more && !a.1.more && b.1.left.count == a.1.left.count), "\(b.0): the \"…\" item never comes back")
            #expect(b.1.reading.rawValue >= a.1.reading.rawValue, "\(b.0): the reading never comes back")
            for s in b.1.shown {
                #expect(s.width <= a.1.width(of: s.id)!, "\(b.0): \(s.id) never grows while the row narrows")
            }
        }
        for (pane, f) in down {
            #expect(Self.used(f) <= Self.row(pane: pane), "\(pane): fits")
            for s in f.shown {
                let item = Self.items.first { $0.id == s.id }!
                switch item.role {
                case .shortens(let minimum): #expect(s.width >= minimum && s.width <= item.width, "\(pane): \(s.id) \(s.width)")
                case .fixed, .label: #expect(s.width == item.width, "\(pane): \(s.id) whole")
                }
            }
            let model = f.width(of: "model")
            if let model, model < 79 {
                #expect(!f.more && f.left.count == 3, "\(pane): the model shortens only with no label and no \"…\" item shown")
            }
            if f.reading != .full { #expect(model == nil || model == Self.modelMinimum, "\(pane): the reading gives up after the model") }
            if model == nil { #expect(f.reading == .none, "\(pane): the model leaves after the ring") }
            if f.width(of: "effort") == nil { #expect(f.shown.isEmpty, "\(pane): the effort leaves last") }
        }
        #expect(down.first { $0.0 == 300 }!.1.left.count == 3, "at 300 pt every label has left")
        #expect(down.last!.1.shown.isEmpty, "at 160 pt the row holds attach and send only")
        for reading in [ZeroKitChipFit.ReadingShown.ring, .none] {
            #expect(down.contains { $0.1.reading == reading }, "the sweep passes \(reading)")
        }
        #expect(down.contains { $0.1.shown.map(\.id) == ["effort"] }, "the sweep passes the effort alone")
    }

    @Test func minimumTextIsEightCharactersAndTheEllipsis() {
        #expect(ZeroKitChipFit.minimumText("GPT-6-Luna") == "GPT-6-Lu…")
        #expect(ZeroKitChipFit.minimumText("GPT-6-Lu") == nil)
    }
}
