#if os(macOS)
import DesignSystem
import SwiftUI

/// One chip of the strip: its id, its full text and how it gives up room.
struct ZeroKitChipEntry: Equatable {
    enum Kind: Equatable { case shortens, fixed, label }
    let id: String
    let text: String
    let kind: Kind

    /// The setting chips of the Mac row (`ZeroKitBoxChips`), in their order, those `ZeroKitBoxChips.drawn` keeps: the
    /// model shortens; in a conversation the effort and every chip that opens something keep their width and a chip
    /// that opens nothing is a read-only label; a launch's chips open nothing, so all but the model are labels.
    /// `busy`: the category whose change is on its way; `interactive`: the chip opens something.
    static func settings(header: ZeroKitChatTimeline.HeaderState, launch: ZeroKitLaunch?, catalog: ZeroKitCommandCatalog?,
                         busy: String? = nil, interactive: (String) -> Bool) -> [ZeroKitChipEntry] {
        let launched = ZeroKitBoxChips.fromLaunch(header, launch)
        return ZeroKitBoxChips.categories(header: header, launch: launch, catalog: catalog).compactMap { cat in
            guard let chip = ZeroKitBoxChips.chip(cat, header: header, launch: launch, catalog: catalog),
                  ZeroKitBoxChips.drawn(chip, opens: interactive(cat), busy: busy == cat) else { return nil }
            let kind: Kind = cat == "model" ? .shortens : (!launched && (cat == "effort" || interactive(cat)) ? .fixed : .label)
            return ZeroKitChipEntry(id: cat, text: chip.label, kind: kind)
        }
    }
}

/// The setting chips and the context reading under the Mac message box, fitted to the width they get by
/// `ZeroKitChipFit`: each chip is shown whole or not at all, the read-only labels that left are listed by one quiet
/// "…" item. Every chip's look and the reading's two looks are measured hidden, so what is shown depends only on the
/// widths, never on what was shown before. The strip takes exactly the width offered (never its content's) and clips
/// to it, so nothing it draws reaches the controls beside it.
struct ZeroKitChipStrip<Chip: View, Look: View, Trailing: View, TrailingLook: View>: View {
    typealias Entry = ZeroKitChipEntry

    let entries: [Entry]
    /// The chip as the row draws it (its menu or popover included).
    @ViewBuilder let chip: (Entry) -> Chip
    /// The chip's look alone with the given text, for measuring.
    @ViewBuilder let look: (Entry, String) -> Look
    /// There is a context reading after the chips.
    let hasTrailing: Bool
    /// The context reading as the row draws it, with its percentage (true) or as the ring alone (false).
    @ViewBuilder let trailing: (Bool) -> Trailing
    /// Its look alone, for measuring.
    @ViewBuilder let trailingLook: (Bool) -> TrailingLook
    /// Tells what was fitted (for tests).
    var onFit: ((ZeroKitChipFit.Fit) -> Void)? = nil

    static var spacing: CGFloat { 6 }
    static var trailingGap: CGFloat { 8 }

    @Environment(\.theme) private var theme
    @State private var widths: [String: CGFloat] = [:]
    @State private var minimums: [String: CGFloat] = [:]
    @State private var moreWidth: CGFloat = 0
    @State private var readingWidths: [Bool: CGFloat] = [:]
    @State private var available: CGFloat = 0

    private var fit: ZeroKitChipFit.Fit {
        let items = entries.map { e -> ZeroKitChipFit.Item in
            let w = widths[e.id] ?? 0
            let role: ZeroKitChipFit.Role = switch e.kind {
            case .shortens: .shortens(minimum: min(w, ZeroKitChipFit.minimumText(e.text) == nil ? w : (minimums[e.id] ?? w)))
            case .fixed: .fixed
            case .label: .label
            }
            return ZeroKitChipFit.Item(id: e.id, width: w, role: role)
        }
        let reading = hasTrailing
            ? ZeroKitChipFit.Reading(full: readingWidths[true] ?? 0, ring: readingWidths[false] ?? 0, gap: Self.trailingGap)
            : nil
        return ZeroKitChipFit.fit(items, available: available, spacing: Self.spacing, moreWidth: moreWidth, reading: reading)
    }

    var body: some View {
        let fit = fit
        ZeroKitOfferedWidth {
            HStack(spacing: Self.trailingGap) {
                HStack(spacing: Self.spacing) {
                    ForEach(fit.shown.map(\.id), id: \.self) { id in
                        if let e = entries.first(where: { $0.id == id }) {
                            let w = fit.width(of: id) ?? 0
                            if w < (widths[id] ?? 0) {
                                chip(e).frame(width: w, alignment: .leading)
                            } else {
                                chip(e).fixedSize()
                            }
                        }
                    }
                    if fit.more {
                        moreItem(fit.left.compactMap { id in entries.first { $0.id == id }?.text })
                    }
                }
                if hasTrailing && fit.reading != .none {
                    trailing(fit.reading == .full).fixedSize()
                }
            }
        }
        .clipped()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { available = $0 }
        .background(alignment: .leading) { measuring.hidden() }
        .onChange(of: fit, initial: true) { _, new in onFit?(new) }
    }

    /// The labels that left, one per line in its tooltip; not interactive, as the labels are not.
    private func moreItem(_ texts: [String]) -> some View {
        moreLook
            .help(texts.joined(separator: "\n"))
            .accessibilityLabel(texts.joined(separator: ", "))
    }

    private var moreLook: some View {
        Text("…")
            .font(.caption)
            .foregroundStyle(theme.color(.secondary))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
    }

    private var measuring: some View {
        ZStack {
            ForEach(entries, id: \.id) { e in
                look(e, e.text)
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.width) } action: { widths[e.id] = $0 }
                if e.kind == .shortens, let short = ZeroKitChipFit.minimumText(e.text) {
                    look(e, short)
                        .fixedSize()
                        .onGeometryChange(for: CGFloat.self) { ceil($0.size.width) } action: { minimums[e.id] = $0 }
                }
            }
            moreLook
                .fixedSize()
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.width) } action: { moreWidth = $0 }
            if hasTrailing {
                ForEach([true, false], id: \.self) { withText in
                    trailingLook(withText)
                        .fixedSize()
                        .onGeometryChange(for: CGFloat.self) { ceil($0.size.width) } action: { readingWidths[withText] = $0 }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Exactly the width offered, whatever its content's width (a flexible frame reports its content's width once the
/// content is wider than the offer, which pushes the controls beside it); as tall as the content; content at the
/// leading edge, centred vertically. An infinite offer is taken whole, as a spacer does, so in a row the strip is
/// always the most flexible child and gets exactly what the fixed controls leave (answering its content's width
/// there made an empty strip as rigid as the controls, and the row then split its width evenly among them).
private struct ZeroKitOfferedWidth: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let content = subviews.first?.sizeThatFits(.unspecified) ?? .zero
        let width = proposal.width ?? content.width
        return CGSize(width: width, height: content.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for s in subviews {
            s.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .unspecified)
        }
    }
}

/// The attach control at the start of the Mac row (`ZeroKitBoxChips.attach`): live, off in its place, or not drawn.
struct ZeroKitAttachControl: View {
    let state: ZeroKitBoxChips.Attach
    let pick: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        switch state {
        case .live:
            Button(action: pick) { mark(theme.color(.secondary)) }
                .buttonStyle(.plain)
                .help("Attach Files…")
        case .waiting:
            // Drawn as a disabled control and not one (a disabled button shows no tooltip).
            mark(theme.color(.nativeTertiary))
                .contentShape(Rectangle())
                .help("Attachments can be added after the first message")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Attach Files")
                .accessibilityHint("Attachments can be added after the first message")
                .accessibilityAddTraits(.isButton)
        case .none:
            EmptyView()
        }
    }

    private func mark(_ color: Color) -> some View {
        Image(systemName: "plus.circle")
            .font(.system(size: 16))
            .foregroundStyle(color)
    }
}

/// A setting chip's look: its text, the up-down mark when it opens a menu, a spinner while a change is on its way.
struct ZeroKitSettingChipLabel: View {
    let text: String
    let interactive: Bool
    let busy: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 3) {
            if busy {
                ProgressView().controlSize(.mini)
            }
            Text(text)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.tail)
            if interactive && !busy {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
            }
        }
        .foregroundStyle(interactive ? theme.color(.text) : theme.color(.secondary))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            interactive ? theme.color(.code).opacity(0.65) : Color.clear,
            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
        )
    }
}

/// The context reading: a ring filled to the share of the window used, and the percentage unless `showsText` is off.
struct ZeroKitContextRingLabel: View {
    let used: Int
    let window: Int
    let estimated: Bool
    var showsText = true
    @Environment(\.theme) private var theme

    var body: some View {
        let share = Double(used) / Double(window)
        let pct = Int((share * 100.0).rounded())
        HStack(spacing: 4) {
            ZStack {
                Circle()
                    .stroke(theme.color(.line), lineWidth: 1.5)
                Circle()
                    .trim(from: 0, to: min(1.0, max(0.0, share)))
                    .stroke(pct >= 85 ? theme.color(.danger) : theme.color(.link),
                            style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 11, height: 11)
            if showsText {
                Text("\(estimated ? "~" : "")\(pct)%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.color(.secondary))
            }
        }
    }
}
#endif
