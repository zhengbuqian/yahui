import AppState
import ChatHost
import DesignSystem
import PaneLayout
import SwiftUI

/// The status slot's usage (design usagemeter and sidebar-footer):
/// while all is well one meter per shown provider (one per account), its
/// mark and one bar per window (the short one on top); while a machine
/// reconnects one ring for the worst window after the pill; offline nothing
/// (it can't be current). No text until a window reaches 80 %. Hovering
/// anywhere on the meters or the ring (`UsageHover`) shows at once one card
/// above the slot with every shown provider (`UsageCard`, not the system
/// tooltip), kept inside the window (`UsageCardPlacement`). It redraws only
/// where its words change: each minute before a reset (each second in the
/// last one) and at the reset, when the window reads empty and the meter
/// flashes once.
///
/// The slot takes the footer's free room, then `lead` (the footer's pills, at
/// their own width), then the meters. The meters show their numbers only
/// while the room left of them and their own width hold every number
/// (`UsageNumbers`); otherwise no meter shows one, and the bars narrow with
/// the room down to `UsageNumbers.barMinWidth`.
struct UsageSlotView<Lead: View>: View {
    /// `UsageStore.shown`.
    let shown: [ProviderUsageInfo]
    let slot: UsageSlot
    /// A machine's name (`AppModel.machineName`; a meter names its machines when the same agent shows twice).
    let machineName: (String) -> String
    @ViewBuilder let lead: Lead
    /// The meter or the ring the pointer is on (`UsageHover`).
    @State private var hover = UsageHover()
    /// The slot's frame in the window, and the shown card's height (`UsageCardPlacement`).
    @State private var slotFrame: CGRect = .zero
    @State private var cardHeight: CGFloat = 0
    /// The free room left of the pills, the meters' width and the width of the widest number ("100%").
    @State private var spare: CGFloat = 0
    @State private var metersWidth: CGFloat = 0
    @State private var numberWidth: CGFloat = 0
    /// Whether the numbers are shown (`UsageNumbers.shown`; nil: not decided yet), laid out, and drawn.
    @State private var numbers: Bool?
    @State private var numbersLaidOut = false
    @State private var numbersDrawn = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private typealias Layout = DesignTokens.Layout

    var body: some View {
        HStack(spacing: Layout.macStatusPillSpacing) {
            Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { spare = $0 }
            lead.fixedSize()
            if slot != .hidden, !shown.isEmpty {
                usage.layoutPriority(1)
            }
        }
        .onChange(of: room) { _, _ in decideNumbers() }
        .onChange(of: shown.count) { _, _ in decideNumbers() }
    }

    private var usage: some View {
        TimelineView(UsageTicks(providers: shown)) { context in
            let now = context.date
            Group {
                if slot == .ring {
                    if let bar = UsageMeters.ring(shown, now: now) {
                        UsageRing(bar: bar, label: shown.map { title($0) }.joined(separator: ", "))
                            .usageHoverTarget(UsageHover.ring)
                    }
                } else {
                    HStack(spacing: Layout.macStatusSlotSpacing) {
                        ForEach(shown) { p in
                            UsageMeter(provider: p, now: now, title: title(p), machineName: machineName,
                                       numbers: numbersLaidOut, numbersDrawn: numbersDrawn)
                                .usageHoverTarget(p.id)
                        }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { metersWidth = $0 }
                    .background {
                        // The widest number, measured as the meters draw it.
                        UsageMeter.numberText(UsageMeters.percentText(100)).hidden().fixedSize()
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { numberWidth = $0 }
                    }
                }
            }
            // One hover region: the meters (or the ring) and the gaps between them.
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .global) { phase in
                switch phase {
                case .active(let at): hover.pointer(at)
                case .ended: hover.pointer(nil)
                }
            }
            .onPreferenceChange(UsageHoverTargets.self) { hover.drawn($0) }
            .onDisappear { hover.pointer(nil) }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { slotFrame = $0 }
            .overlay(alignment: .topTrailing) {
                let card = hover.card(shown)
                if !card.isEmpty {
                    let place = UsageCardPlacement(cardHeight: cardHeight, slotTop: slotFrame.minY, slotBottom: slotFrame.maxY)
                    UsageCard(providers: card, now: now, title: title, machineName: machineName, maxHeight: place.maxHeight)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
                        .offset(y: place.offset)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: DesignTokens.Motion.durFast), value: hover.isOn)
        }
        .debugFrame("usage-slot")
    }

    /// The meters' room: the free room and their own width, with the widest number's width.
    private struct Room: Equatable {
        var width: CGFloat
        var numberWidth: CGFloat
    }

    private var room: Room { Room(width: spare + metersWidth, numberWidth: numberWidth) }

    /// Lays the numbers out or takes them away (`UsageNumbers.shown`). The first decision is drawn at once. A
    /// change moves the meters while the numbers are not drawn, and fades the numbers where they stay: shown, the
    /// meters make room, then the numbers fade in; hidden, the numbers fade out, then the meters close up.
    private func decideNumbers() {
        guard numberWidth > 0, metersWidth > 0 else { return }
        let next = UsageNumbers.shown(width: room.width, providers: shown.count, numberWidth: numberWidth, shownNow: numbers)
        guard next != numbers else { return }
        let first = numbers == nil
        numbers = next
        if first || reduceMotion {
            numbersLaidOut = next
            numbersDrawn = next
            return
        }
        let fade = Animation.easeOut(duration: DesignTokens.Motion.durFast)
        if next {
            withAnimation(fade) { numbersLaidOut = true } completion: {
                if numbers == true { withAnimation(fade) { numbersDrawn = true } }
            }
        } else {
            withAnimation(fade) { numbersDrawn = false } completion: {
                if numbers == false { withAnimation(fade) { numbersLaidOut = false } }
            }
        }
    }

    private func title(_ p: ProviderUsageInfo) -> String {
        UsageMeters.title(p, among: shown, machineName: machineName)
    }
}

/// Whether the footer's meters show their numbers. Decided from the room and the number of meters only, never
/// from the values: every meter is counted at its full bar width with the widest number ("100%"), so a value that
/// changes or a new reading never shows or hides them. Shown, they hide below that width; hidden, they come back
/// only `margin` above it, so a width that moves back and forth around it (the sidebar's edge being dragged) does
/// not toggle them.
enum UsageNumbers {
    /// The room above the width needed before hidden numbers come back.
    static let margin: CGFloat = 10
    /// The narrowest a bar gets while the room is short.
    static let barMinWidth: CGFloat = DesignTokens.Layout.meterWidth / 2
    /// A meter's padding on each side, and the gap between its mark, its bars and its number.
    static let meterPadding: CGFloat = 5
    static let meterGap: CGFloat = 5

    /// The width `providers` meters take at full bar width, each with a number `numberWidth` wide.
    static func needed(providers: Int, numberWidth: CGFloat) -> CGFloat {
        guard providers > 0 else { return 0 }
        let L = DesignTokens.Layout.self
        let meter = 2 * meterPadding + L.macUsageMark + meterGap + L.meterWidth + meterGap + numberWidth
        return CGFloat(providers) * meter + CGFloat(providers - 1) * L.macStatusSlotSpacing
    }

    /// Whether the numbers are shown in `width`, given whether they are now (nil: not yet decided).
    static func shown(width: CGFloat, providers: Int, numberWidth: CGFloat, shownNow: Bool?) -> Bool {
        let need = needed(providers: providers, numberWidth: numberWidth)
        return width >= (shownNow == false ? need + margin : need)
    }
}

/// The slot's hover: the meters (or the ring) and the gaps between them are one hover region, and its card is
/// every shown provider's; moving from one meter to another keeps it. A view that goes away while the pointer
/// rests on it reports no leave (the slot switches between the ring and the meters, a provider leaves the shown
/// list, the ring's last window resets, the slot hides): when the pointer is no longer on what is drawn, the card
/// goes, and it does not come back until the pointer moves onto the slot again.
struct UsageHover {
    /// The ring's id (a meter's is its provider's).
    static let ring = "\u{1F}ring"
    /// Whether the card shows.
    private(set) var isOn = false
    /// The meters and the ring drawn now, by id, with their frames in the pointer's space.
    private var frames: [String: CGRect] = [:]
    /// Where the pointer is in the slot; nil: not in it.
    private var at: CGPoint?

    /// The region the pointer is on the slot in: what is drawn, and the gaps between.
    private var region: CGRect { frames.values.reduce(CGRect.null) { $0.union($1) } }

    /// The pointer moved in the slot (nil: it left the slot, or the slot went away).
    mutating func pointer(_ at: CGPoint?) {
        self.at = at
        isOn = at.map { region.contains($0) } ?? false
    }

    /// The views drawn now: a pointer no longer on them takes the card along.
    mutating func drawn(_ frames: [String: CGRect]) {
        self.frames = frames
        if isOn, !(at.map { region.contains($0) } ?? false) { isOn = false }
    }

    /// The card's providers: every shown provider while the pointer is on the slot.
    func card(_ shown: [ProviderUsageInfo]) -> [ProviderUsageInfo] {
        isOn ? shown : []
    }
}

/// The meters and the ring drawn now, by id, with their frames in the window (`UsageHover.drawn`).
private struct UsageHoverTargets: SwiftUI.PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) { value.merge(nextValue()) { $1 } }
}

extension View {
    /// A meter or the ring: where it is, for the slot's hover.
    fileprivate func usageHoverTarget(_ id: String) -> some View {
        background {
            GeometryReader { g in Color.clear.preference(key: UsageHoverTargets.self, value: [id: g.frame(in: .global)]) }
        }
    }
}

/// Where the usage card goes, in the window's coordinates (y down): above the slot, its bottom
/// `gap` above the slot's top. A card taller than the room above moves down just enough to keep
/// its top `margin` below the window's top, over the slot if need be, never below the slot's
/// bottom plus `gap` (the window's bottom edge is just under it); a card taller than that whole
/// room is cut to it (`maxHeight`). A short window still shows the card's top: the account and
/// its windows.
struct UsageCardPlacement: Equatable {
    static let gap: CGFloat = 6
    static let margin: CGFloat = 8
    /// The card's top, from the slot's top (negative: above it).
    let offset: CGFloat
    /// The tallest the card may be: the room from the window's top margin to below the slot.
    let maxHeight: CGFloat

    init(cardHeight: CGFloat, slotTop: CGFloat, slotBottom: CGFloat) {
        let visibleTop = Self.margin, visibleBottom = slotBottom + Self.gap
        maxHeight = max(0, visibleBottom - visibleTop)
        let height = min(cardHeight, maxHeight)
        let top = min(max(slotTop - Self.gap - height, visibleTop), visibleBottom - height)
        offset = top - slotTop
    }
}

/// The moments the meters change (`UsageMeters.nextTick`), the last reset
/// included (`UsageMeters.timeline`); none after it.
private struct UsageTicks: TimelineSchedule {
    let providers: [ProviderUsageInfo]

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> UnfoldSequence<Date, Date?> {
        let providers = providers
        return UsageMeters.timeline(from: startDate) { UsageMeters.nextTick(after: $0, providers) }
    }
}

/// One provider: its mark, its bars, the worst percent from 80 % while the slot lays its numbers out (`numbers`;
/// `numbersDrawn`: drawn, else transparent while the meters move). The number keeps to one line.
private struct UsageMeter: View {
    let provider: ProviderUsageInfo
    let now: Date
    let title: String
    let machineName: (String) -> String
    let numbers: Bool
    let numbersDrawn: Bool
    @State private var flashing = false
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private typealias Layout = DesignTokens.Layout

    var body: some View {
        let state = UsageMeters.state(provider, now: now)
        let lines = UsageMeters.lines(provider, now: now, machineName: machineName) { UsageMeters.clockText($0, now: now) }
        HStack(spacing: UsageNumbers.meterGap) {   // `.um`: gap 5, padding 3 × 5
            AgentMark(kind: provider.agentKind, size: Layout.macUsageMark, tint: .nativeText)
            VStack(spacing: 3) {
                ForEach(state.bars, id: \.window) { UsageBarView(bar: $0).debugFrame("usage-bar:\(provider.id):\($0.window)") }
            }
            if numbers, let label = state.label {
                Self.numberText(label)
                    .foregroundStyle(theme.color(UsageBarTrack.fill(state.level)))
                    .opacity(numbersDrawn ? 1 : 0)
                    .transition(.opacity)
                    .debugFrame("usage-number:\(provider.id)")
            }
        }
        .padding(.horizontal, UsageNumbers.meterPadding)
        .padding(.vertical, 3)
        .background {
            RoundedRectangle(cornerRadius: 7).fill(theme.color(.flashFill)).opacity(flashing ? 1 : 0)
        }
        .animation(reduceMotion ? nil : .timingCurve(DesignTokens.Easing.easeStandard, duration: DesignTokens.Motion.durFast),
                   value: state.label)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(lines.joined(separator: ", "))
        // A window's reset passed: the bar has dropped; the meter flashes once.
        .onChange(of: state.resetWindows) { old, new in
            guard !new.subtracting(old).isEmpty else { return }
            flashing = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(DesignTokens.Motion.flash))
                withAnimation(reduceMotion ? nil : .easeOut(duration: DesignTokens.Motion.durFast)) { flashing = false }
            }
        }
        .debugFrame("usage-meter")
        .debugFrame("usage-meter:\(provider.id)")
    }

    /// A number as the meter draws it: on one line, at its own width.
    static func numberText(_ text: String) -> some View {
        Text(text)
            .font(.yahui(.macCaption)).fontWeight(.semibold).monospacedDigit()
            .lineLimit(1)
            .fixedSize()
    }
}

/// One window: a meter-width (narrower while the room is short) × meter-height track, filled to its percent, with the period mark.
private struct UsageBarView: View {
    let bar: UsageBar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private typealias Layout = DesignTokens.Layout

    var body: some View {
        UsageBarTrack(percent: bar.percent, level: bar.level, elapsed: bar.elapsed)
            .frame(minWidth: UsageNumbers.barMinWidth, idealWidth: Layout.meterWidth, maxWidth: Layout.meterWidth)
            .frame(height: Layout.meterHeight)
            .animation(reduceMotion ? nil : .timingCurve(DesignTokens.Easing.easeStandard, duration: DesignTokens.Motion.durBase),
                       value: bar.percent)
    }
}

/// The worst window while a machine reconnects (`.sf-ring`: 16 across, 3 thick).
private struct UsageRing: View {
    let bar: UsageBar
    let label: String
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack {
            Circle().strokeBorder(theme.color(.neutralHover), lineWidth: 3)
            Circle().inset(by: 1.5)
                .trim(from: 0, to: bar.percent / 100)
                .stroke(theme.color(UsageBarTrack.fill(bar.level)), lineWidth: 3)
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 16, height: 16)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(UsageMeters.percentText(bar.percent))
        .debugFrame("usage-ring")
    }
}

/// A meter's hover card (the ring's: every shown provider): the agent,
/// what the bars are (an assigned agent's: its plan and account, the
/// machine that reads it, the reading's state), the machines when the
/// account was read on several,
/// then per window its name, a bar, the percent and its reset, and when it
/// was read. It takes no clicks and no hover of its own.
struct UsageCard: View {
    let providers: [ProviderUsageInfo]
    let now: Date
    let title: (ProviderUsageInfo) -> String
    let machineName: (String) -> String
    /// The room the window leaves it (`UsageCardPlacement.maxHeight`): what does not fit is cut at the bottom.
    let maxHeight: CGFloat
    @Environment(\.theme) private var theme

    private typealias Layout = DesignTokens.Layout
    /// Fits the narrowest sidebar.
    private static let width: CGFloat = 200

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DesignTokens.Radius.toast)
        VStack(alignment: .leading, spacing: 12) {
            ForEach(providers) { section($0) }
        }
        .padding(10)
        .frame(width: Self.width, alignment: .leading)
        .frame(maxHeight: maxHeight, alignment: .top)
        .clipped()
        .yahuiSurface(.toast, in: shape)
        .overlay(shape.strokeBorder(theme.color(.nativeToastBorder), lineWidth: Layout.macToastBorder))
        .clipShape(shape)
        .yahuiShadow(.toast)
        .debugFrame("usage-card")
    }

    private func section(_ p: ProviderUsageInfo) -> some View {
        let clock: (Date) -> String = { UsageMeters.clockText($0, now: now) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                AgentMark(kind: p.agentKind, size: Layout.macUsageMark, tint: .nativeText)
                Text(title(p)).font(.yahui(.macCaption)).fontWeight(.semibold).foregroundStyle(theme.color(.nativeText))
            }
            if p.detail != nil {
                // An assigned agent's tokscale reading: the plan and account, the machine, its state.
                ForEach(UsageMeters.detailLines(p, machineName: machineName, clock: clock), id: \.self) {
                    Text($0).font(.yahui(.macCaption)).foregroundStyle(theme.color(.nativeSecondary))
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(L10n.t("usage.card.about", L10n.agentName(p.agentKind)))
                    .font(.yahui(.macCaption)).foregroundStyle(theme.color(.nativeSecondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if p.detail == nil, p.machineIds.count > 1 {
                Text(L10n.t("usage.card.machines", UsageMeters.machinesText(p, machineName: machineName)))
                    .font(.yahui(.macCaption)).foregroundStyle(theme.color(.nativeSecondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(UsageMeters.rows(p, now: now, clock: clock), id: \.window) { r in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(r.name).foregroundStyle(theme.color(.nativeText))
                        Spacer(minLength: 4)
                        Text(r.percentText ?? "–").monospacedDigit()
                            .foregroundStyle(theme.color(r.level == .normal ? .nativeText : UsageBarTrack.fill(r.level)))
                    }
                    .font(.yahui(.macCaption))
                    UsageBarTrack(percent: r.percent, level: r.level, elapsed: r.elapsed)
                        .frame(height: Layout.meterHeight)
                        .debugFrame("usage-card-bar:\(p.id):\(r.window)")
                    if let d = r.detail {
                        Text(d).font(.yahui(.macCaption)).foregroundStyle(theme.color(.nativeSecondary))
                    }
                }
            }
            if let at = p.observedAt {
                Text(L10n.t("usage.updated", clock(at))).font(.yahui(.macCaption)).foregroundStyle(theme.color(.nativeTertiary))
            }
        }
    }
}
