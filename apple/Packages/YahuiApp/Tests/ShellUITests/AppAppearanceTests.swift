#if os(macOS)
import AppKit
import DesignSystem
import SwiftUI
import Testing

/// Settings › Appearance › Theme on the Mac: the preference → the app's appearance
/// (`NSApp.appearance`, which every window inherits). System is nil, so AppKit follows the
/// system; a check's stand-in for the system's appearance takes System's place, never an
/// explicit theme's.
@Suite("App appearance")
struct AppAppearanceTests {
    private func name(_ preference: String, system: ThemeAppearance? = nil) -> NSAppearance.Name? {
        AppAppearance.appKitName(for: ThemePreference.appearance(for: preference, system: system))
    }

    @Test func thePreferenceSetsTheAppsAppearance() {
        #expect(name(ThemePreference.system) == nil, "System: the system's, as it changes")
        #expect(name(Theme.systemLightID) == .aqua)
        #expect(name(Theme.systemDarkID) == .darkAqua)
        #expect(name("a-removed-theme") == nil, "an unknown theme is System")
    }

    @Test func aFakedSystemAppearanceStandsInForSystemOnly() {
        #expect(name(ThemePreference.system, system: .dark) == .darkAqua)
        #expect(name(ThemePreference.system, system: .light) == .aqua)
        #expect(name(Theme.systemLightID, system: .dark) == .aqua, "an explicit theme stays")
        #expect(name(Theme.systemDarkID, system: .light) == .darkAqua)
    }
}

extension ShellWindowSuites {
/// A themed window root as the app hosts it, through an explicit theme and back to System: the
/// window shows the system's appearance again at once. A root that set its window's appearance
/// (SwiftUI's preferred color scheme) kept the explicit theme after the switch back. The explicit
/// theme is the one the system is not showing, so a window stuck at it is seen whatever this
/// Mac's appearance. The preference lives in the test's own defaults.
@Suite("App appearance in a window", .serialized) @MainActor
struct AppAppearanceWindowTests {
    private func pump(_ seconds: Double = 0.4) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private func dark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    @Test func systemAfterAnExplicitThemeShowsTheSystemsAppearance() async throws {
        let defaults = try #require(UserDefaults(suiteName: "yahui-tests-app-appearance"))
        defaults.set(ThemePreference.system, forKey: ThemePreference.storageKey)
        AppAppearance.fakedSystem = nil
        AppAppearance.start(defaults)
        let app = NSApplication.shared
        #expect(app.appearance == nil, "System: the app follows the system")
        let systemDark = dark(app.effectiveAppearance)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(
            rootView: Color.clear.frame(width: 240, height: 160).yahuiThemeRoot().defaultAppStorage(defaults))
        window.orderFront(nil)
        defer { window.close() }
        await pump()

        defaults.set(systemDark ? Theme.systemLightID : Theme.systemDarkID, forKey: ThemePreference.storageKey)
        await pump()
        #expect(app.appearance != nil)
        #expect(dark(window.effectiveAppearance) == !systemDark, "the explicit theme")

        defaults.set(ThemePreference.system, forKey: ThemePreference.storageKey)
        await pump()
        #expect(app.appearance == nil)
        #expect(dark(window.effectiveAppearance) == systemDark, "System again: the system's appearance")

        // A check's stand-in for the system: System shows it, then the system's own again.
        AppAppearance.fakedSystem = systemDark ? .light : .dark
        await pump()
        #expect(dark(window.effectiveAppearance) == !systemDark, "the faked system appearance")
        AppAppearance.fakedSystem = nil
        await pump()
        #expect(app.appearance == nil)
        #expect(dark(window.effectiveAppearance) == systemDark)
    }

    /// A theme tile's click stores the preference inside SwiftUI's update of the page; the app's
    /// appearance follows on the next turn of the main queue, not inside that update. Set inside
    /// it, the segmented pickers beside the tiles (Pane background, Glass appearance) collapsed
    /// to a single "…" segment until the page was drawn again.
    @Test func aStoredThemeTakesEffectAfterTheUpdateThatStoredIt() async throws {
        let defaults = try #require(UserDefaults(suiteName: "yahui-tests-app-appearance-later"))
        defaults.set(ThemePreference.system, forKey: ThemePreference.storageKey)
        AppAppearance.fakedSystem = nil
        AppAppearance.start(defaults)
        await pump()
        let app = NSApplication.shared
        #expect(app.appearance == nil)

        defaults.set(Theme.systemDarkID, forKey: ThemePreference.storageKey)
        #expect(app.appearance == nil, "not yet: inside the change's own update")
        await pump()
        #expect(app.appearance?.name == .darkAqua, "then the theme's")

        defaults.set(ThemePreference.system, forKey: ThemePreference.storageKey)
        #expect(app.appearance?.name == .darkAqua)
        await pump()
        #expect(app.appearance == nil)
    }
}
}
#endif
