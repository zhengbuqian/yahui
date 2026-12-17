#if os(iOS)
import AppState
import DesignSystem
import PhoneState
import SwiftUI
import UIKit

/// A tab's column (docs/01-overview/01.08 › Phone): one Liquid Glass capsule per choice, risen
/// above the tab bar at the tab's item; the shown choice highlighted. The Groups tab's lists the
/// groups in the projection's order (an offline store's marked); the Needs you tab's, Needs you and
/// Recent. A capsule shows its choice; a tap beside the column (the tab bar aside) takes it down.
/// Reduce Motion: it fades (HomeTabs, `popupTransition`).
struct TabColumn: View {
    struct Item: Identifiable {
        var id: String
        var name: String
        /// The accessibility identifier's last part (the group's name; the list's raw value).
        var key: String
        var offline = false
    }

    let items: [Item]
    let current: String?
    /// The accessibility identifiers' first part: `groups` (`groups.picker`, `groups.pick.<name>`,
    /// `groups.outside`), `needs`.
    let prefix: String
    /// The status slot rides above the tab bar: the column rises above it too.
    let lifted: Bool
    /// The tab's item centre in window coordinates, read from the tab bar (`TabItemCenter`).
    let anchor: CGFloat?
    /// Until the tab bar is read: the item's centre as a part of the bar's capsule (`tabCenter`).
    let slot: CGFloat
    /// The bar under the column: iOS 26's floating tab bar; 0 in the iPad's sidebar, where the
    /// column stands on the list's foot, above the sidebar's own bar.
    var barHeight: CGFloat = TabColumn.bar
    let pick: (String) -> Void
    let close: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// iOS 26's floating tab bar over the bottom safe area, and the status slot above it.
    static let bar: CGFloat = 62
    static let accessory: CGFloat = 56
    static let capsule: CGFloat = 48
    static let spacing: CGFloat = 8
    /// The Groups item: the fourth of four equal slots; Needs you: the first.
    static let groupsSlot: CGFloat = 3.5 / 4
    static let needsSlot: CGFloat = 0.5 / 4

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                // Beside the column, not over the tab bar: a tap on another tab goes to the bar.
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { animate(close) }
                    .padding(.bottom, barHeight)
                    .accessibilityHidden(true)
                    .accessibilityIdentifier("\(prefix).outside")
                column
                    .offset(x: (anchor.map { $0 - geo.frame(in: .global).minX } ?? Self.tabCenter(width: geo.size.width, slot: slot)) - geo.size.width / 2)
                    .padding(.bottom, barHeight + Self.spacing + (lifted ? Self.accessory : 0))
            }
        }
    }

    /// Until the tab bar is read: the item's centre in iOS 26's bar, `slot` of the capsule from the
    /// leading margin to the detached Settings circle.
    static func tabCenter(width: CGFloat, slot: CGFloat) -> CGFloat {
        let margin: CGFloat = 21, circle: CGFloat = 62, gap: CGFloat = 12
        return margin + (width - margin * 2 - circle - gap) * slot
    }

    private var column: some View {
        let n = CGFloat(items.count)
        return ScrollView {
            GlassEffectContainer(spacing: Self.spacing) {
                VStack(spacing: Self.spacing) {
                    ForEach(items) { item in
                        Button { animate { pick(item.id) } } label: { face(item) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("\(prefix).pick.\(item.key)")
                            .accessibilityValue(item.id == current ? "current" : "")
                            .accessibilityAddTraits(item.id == current ? .isSelected : [])
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .frame(height: min(n * Self.capsule + (n - 1) * Self.spacing + 4, 420))
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(prefix).picker")
    }

    private func face(_ item: Item) -> some View {
        let on = item.id == current
        return HStack(spacing: 8) {
            Text(item.name)
                .font(.body.weight(on ? .semibold : .regular))
                .foregroundStyle(on ? theme.color(.link) : theme.color(.text))
                .lineLimit(1)
                .frame(maxWidth: 200)
            if item.offline {
                Image(systemName: "wifi.slash")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(PL10n.t("home.groupOffline"))
            }
        }
        .padding(.horizontal, 20)
        .frame(minWidth: 120, minHeight: Self.capsule)
        .contentShape(Capsule())
        .glassEffect(on ? .regular.tint(theme.color(.link).opacity(0.25)).interactive() : .regular.interactive(), in: Capsule())
    }

    private func animate(_ change: () -> Void) {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.3), change)
    }
}

extension TabColumn {
    /// The Groups tab's column: the groups, the shown one `current`.
    static func groups(env: PhoneEnvironment, groups: [SidebarGroupRow], current: String?, lifted: Bool, anchor: CGFloat?,
                       barHeight: CGFloat = TabColumn.bar) -> TabColumn {
        TabColumn(items: groups.map { Item(id: $0.id, name: $0.name, key: $0.name, offline: $0.offline) }, current: current,
                  prefix: "groups", lifted: lifted, anchor: anchor, slot: groupsSlot, barHeight: barHeight,
                  pick: { env.nav.chooseGroup($0) }, close: { env.nav.groupPickerOpen = false })
    }

    /// The Needs you tab's column: Needs you and Recent, the listed one current.
    static func needs(env: PhoneEnvironment, lifted: Bool, anchor: CGFloat?, barHeight: CGFloat = TabColumn.bar) -> TabColumn {
        TabColumn(items: NeedsList.allCases.map { Item(id: $0.rawValue, name: $0.title, key: $0.rawValue) },
                  current: env.nav.needs.rawValue, prefix: "needs", lifted: lifted, anchor: anchor, slot: needsSlot,
                  barHeight: barHeight,
                  pick: { NeedsList(rawValue: $0).map(env.nav.chooseNeeds) }, close: { env.nav.needsPickerOpen = false })
    }
}

/// The centre of the tab bar item titled `item`, in window coordinates, from the UIKit tab bar
/// controller the TabView runs on (reached as `TabBarAlongsideBack` reaches it): the item's own
/// view, found by its accessibility label; nil when the bar has none (GroupPicker's estimate).
/// Placed in the Groups and Needs you tabs, so each column stands over its real item.
struct TabItemCenter: UIViewControllerRepresentable {
    let item: String
    let report: (CGFloat?) -> Void

    func makeUIViewController(context: Context) -> Probe { Probe() }
    func updateUIViewController(_ probe: Probe, context: Context) {
        probe.item = item
        probe.report = report
        probe.measure()
    }

    /// The first visible view under `v` (depth first) that reads as `label`.
    static func view(labelled label: String, in v: UIView) -> UIView? {
        for s in v.subviews where !s.isHidden && s.alpha > 0 {
            if s.accessibilityLabel == label, s.bounds.width > 0 { return s }
            if let found = view(labelled: label, in: s) { return found }
        }
        return nil
    }

    private static func tabBar(in vc: UIViewController?) -> UITabBar? {
        guard let vc else { return nil }
        if let t = vc as? UITabBarController { return t.tabBar }
        for c in vc.children { if let b = tabBar(in: c) { return b } }
        return nil
    }

    final class Probe: UIViewController {
        var item = ""
        var report: (CGFloat?) -> Void = { _ in }
        private var last: CGFloat??

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            measure()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            measure()
        }

        func measure() {
            guard let window = view.window,
                  let bar = tabBarController?.tabBar ?? TabItemCenter.tabBar(in: window.rootViewController)
            else { return }
            let x = TabItemCenter.view(labelled: item, in: bar).map { $0.convert(CGPoint(x: $0.bounds.midX, y: 0), to: window).x }
            guard last != .some(x) else { return }
            last = .some(x)
            // Not inside SwiftUI's update: the picker reads it on the next one.
            DispatchQueue.main.async { [report] in report(x) }
        }
    }
}
#endif
