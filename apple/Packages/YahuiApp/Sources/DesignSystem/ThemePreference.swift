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

    /// The appearance the app takes for the preference: an explicit theme's;
    /// System: `system` when given (a check's stand-in for the system's
    /// appearance), else nil, which follows the system.
    public static func appearance(for preference: String, system: ThemeAppearance? = nil) -> ThemeAppearance? {
        Theme.named(preference)?.appearance ?? system
    }
}

/// Resolves the stored preferences and injects the theme, the glass
/// appearance level and the pane background. A change of any of them reaches
/// every window at once (each root observes the stored values). The theme's
/// light or dark appearance: on the Mac the app's own (`AppAppearance`, which
/// every window inherits); on iOS each root's color scheme.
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
            #if os(iOS)
            .preferredColorScheme(ThemePreference.appearance(for: preference)?.colorScheme)
            #endif
    }
}

extension View {
    /// Apply once at each window's root view.
    public func yahuiThemeRoot() -> some View { modifier(ThemeRoot()) }
}
