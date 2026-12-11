import AppState
import DesignSystem
import SwiftUI

/// The windows of one account, or of a session's own reading, on touch (the context popover, the iPad inspector's
/// Info tab): per window its name and percent, a thin bar filled by its level, and when it resets; then when the
/// reading was observed, when that is shown (`PaneAccountUsage.Windows.updated`).
public struct AccountUsageWindowsView: View {
    let windows: PaneAccountUsage.Windows
    @Environment(\.theme) private var theme

    public init(windows: PaneAccountUsage.Windows) { self.windows = windows }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(windows.rows, id: \.window) { row($0) }
            if let u = windows.updated {
                Text(u).font(.caption).foregroundStyle(.tertiary)
            }
        }
    }

    private func row(_ r: UsageRow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(r.name).lineLimit(1)
                Spacer(minLength: 8)
                Text(verbatim: r.percentText ?? "–").monospacedDigit()
                    .foregroundStyle(r.level == .normal ? Color.primary : theme.color(Self.fill(r.level)))
            }
            .font(.subheadline)
            Capsule()
                .fill(theme.color(.neutralHover))
                .overlay(alignment: .leading) {
                    GeometryReader { g in
                        Capsule().fill(theme.color(Self.fill(r.level))).frame(width: g.size.width * r.percent / 100)
                    }
                }
                .clipShape(Capsule())
                .frame(height: DesignTokens.Layout.meterHeight)
                .accessibilityHidden(true)
            if let d = r.detail {
                Text(d).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("usage.window.\(r.window)")
    }

    /// A bar's fill by its level, as the Mac's meter.
    static func fill(_ level: UsageLevel) -> ColorToken {
        switch level {
        case .normal: .neutralMuted
        case .attention: .attention
        case .danger: .danger
        }
    }
}
