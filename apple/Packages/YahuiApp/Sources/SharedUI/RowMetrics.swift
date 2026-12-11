import AppState
import CoreGraphics
import DesignSystem

/// What a Row density step means for the rows drawn (iPhone and iPad): the Home lists (the
/// iPad's sidebar) and the inspector's Files and Changes rows on touch.
public struct RowMetrics: Equatable, Sendable {
    /// Home rows in inset grouped cards (Roomy); otherwise a plain sidebar list.
    public let cards: Bool
    /// A Home row's secondary text on a second line under the title; otherwise after the title
    /// on the same line, smaller and grey. The inspector's Changes rows on touch put their folder
    /// the same way.
    public let twoLines: Bool
    /// A Home row's top and bottom inset; nil: the list style's own.
    public let rowInset: CGFloat?
    /// Height of an inspector Files or Changes row on touch.
    public let inspectorRow: CGFloat
}

extension RowDensity {
    public var metrics: RowMetrics {
        switch self {
        case .compact:
            RowMetrics(cards: false, twoLines: false, rowInset: nil, inspectorRow: DesignTokens.Layout.touchRowCompact)
        case .standard:
            RowMetrics(cards: false, twoLines: true, rowInset: DesignTokens.Layout.touchRowInsetStandard,
                       inspectorRow: DesignTokens.Layout.touchRowStandard)
        case .roomy:
            RowMetrics(cards: true, twoLines: true, rowInset: nil, inspectorRow: DesignTokens.Layout.touchRow)
        }
    }
}
