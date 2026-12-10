import SwiftUI

/// The user's theme choice: `system` or a theme id, stored under one
/// `@AppStorage` key.
public enum ThemePreference {
    public static let storageKey = "appearanceTheme"
    public static let system = "system"

    /// System follows the color scheme through tokens.json `defaults`; an
    /// unknown id (a removed theme) also falls back to System.
    public static func theme(for preference: String, colorScheme: ColorScheme) -> Theme {
        Theme.named(preference) ?? Theme.system(for: colorScheme)
    }

    /// The scheme a window must adopt for the preference; nil follows the system.
    public static func preferredColorScheme(for preference: String) -> ColorScheme? {
        Theme.named(preference)?.appearance.colorScheme
    }
}

/// Resolves the stored preferences, injects the theme, the glass appearance
/// level and the pane background, and pins the window's color scheme to an
/// explicit theme's appearance. A change of any of them reaches every window
/// at once (each root observes the stored values).
struct ThemeRoot: ViewModifier {
    @AppStorage(ThemePreference.storageKey) private var preference = ThemePreference.system
    @AppStorage(GlassAppearance.storageKey) private var glassAppearance = GlassAppearance.default
    @AppStorage(PaneBackground.storageKey) private var paneBackground = PaneBackground.Option.default
    @AppStorage(PaneBackground.opacityStorageKey) private var paneOpacity = PaneBackground.defaultOpacity
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .environment(\.theme, ThemePreference.theme(for: preference, colorScheme: colorScheme))
            .environment(\.glassAppearance, glassAppearance)
            .environment(\.paneBackground, PaneBackground(paneBackground, opacity: paneOpacity))
            .preferredColorScheme(ThemePreference.preferredColorScheme(for: preference))
    }
}

extension View {
    /// Apply once at each window's root view.
    public func yahuiThemeRoot() -> some View { modifier(ThemeRoot()) }
}
