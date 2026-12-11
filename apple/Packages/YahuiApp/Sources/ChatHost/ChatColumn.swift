import AppState
import CoreGraphics
import DesignSystem

/// The chat page's transcript column (chat.css `.col`, and `.pdock-col` for the tray under it): at
/// most the Message width's measure, gutters included, centred in the pane. The page's numbers are
/// these tokens, so the native message box on touch can take the same width.
public enum ChatColumn {
    /// The column's maximum width for a Message width setting, gutters included; nil for Full.
    public static func maxWidth(_ width: MessageWidth) -> CGFloat? {
        typealias S = DesignTokens.Spacing
        switch width {
        case .narrow: return S.chatContentMaxWidthNarrow
        case .standard: return S.chatContentMaxWidth
        case .wide: return S.chatContentMaxWidthWide
        case .full: return nil
        }
    }

    /// The native message box's maximum width in points: the column's text width (the tray's), at the
    /// page's zoom (`zoom`, Dynamic Type). In a plate narrower than that the box keeps its inset; nil
    /// for Full.
    public static func boxMaxWidth(_ width: MessageWidth, zoom: CGFloat) -> CGFloat? {
        maxWidth(width).map { ($0 - 2 * DesignTokens.Spacing.chatContentGutter) * zoom }
    }
}
