#if os(macOS)
import AppKit

/// The Mac app's light or dark appearance. The stored theme preference sets
/// `NSApp.appearance`, at launch and on every change: an explicit theme's
/// aqua or darkAqua; System nil, so AppKit follows the system as it changes.
/// Every window inherits it (the main window, Settings, sheets, the toast
/// panel, menus, the titlebar AppKit slides down in full screen); no window
/// or view root sets an appearance of its own. (A root's preferred color
/// scheme set its window's appearance and kept it when the preference went
/// back to System.)
@MainActor public enum AppAppearance {
    /// A check's stand-in for the system's appearance (the control channel's
    /// `appearance`): System resolves to it while set; an explicit theme stays
    /// as chosen, as it does when the system itself changes.
    public static var fakedSystem: ThemeAppearance? = nil {
        didSet {
            apply()
            NotificationCenter.default.post(name: systemDidChange, object: nil)
        }
    }

    /// Posted when the system's appearance may have changed while the app's
    /// did not (a theme sets it): the system's own notice, or a check faking
    /// it. While the app follows the system, `NSApp.effectiveAppearance`
    /// changes with it.
    public static let systemDidChange = Notification.Name("yahui.systemAppearanceDidChange")

    /// Where the preference is read (the app: the standard defaults, which `@AppStorage` writes).
    private static var defaults = UserDefaults.standard
    private static var observers: [NSObjectProtocol] = []

    /// Applies the preference stored in `defaults` and follows its changes.
    /// Once at launch, before any window shows.
    public static func start(_ defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if observers.isEmpty {
            observers = [
                // On the next turn, not inside the update that stored the preference (a theme
                // tile's click): set inside it, the segmented pickers beside the tiles collapsed.
                NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
                    DispatchQueue.main.async { MainActor.assumeIsolated { apply() } }
                },
                DistributedNotificationCenter.default().addObserver(
                    forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { NotificationCenter.default.post(name: systemDidChange, object: nil) }
                }
            ]
        }
        apply()
    }

    /// AppKit's appearance for a resolved theme appearance (nil: the system's).
    public nonisolated static func appKitName(for appearance: ThemeAppearance?) -> NSAppearance.Name? {
        appearance.map { $0 == .dark ? NSAppearance.Name.darkAqua : NSAppearance.Name.aqua }
    }

    /// Whether the system's appearance is dark (the Dock's: the app icon
    /// follows it). The faked one while a check sets it; AppKit's while the
    /// app follows the system; while a theme sets the app's appearance AppKit
    /// reports the theme, so then the system's own setting.
    public static var systemIsDark: Bool {
        if let fakedSystem { return fakedSystem == .dark }
        let app = NSApplication.shared
        if app.appearance == nil { return app.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
        return UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }

    private static func apply() {
        let preference = defaults.string(forKey: ThemePreference.storageKey) ?? ThemePreference.system
        let wanted = appKitName(for: ThemePreference.appearance(for: preference, system: fakedSystem))
        let app = NSApplication.shared
        guard app.appearance?.name != wanted else { return }
        app.appearance = wanted.flatMap { NSAppearance(named: $0) }
    }
}
#endif
