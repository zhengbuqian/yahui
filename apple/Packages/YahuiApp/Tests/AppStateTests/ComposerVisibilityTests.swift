import Foundation
import Testing
@testable import AppState

@MainActor @Suite("Composer visibility")
struct ComposerVisibilityTests {
    @Test func appearancePreferencesPersistAndDefaultToOff() {
        let storage = MemoryStorage()
        storage.set(Data(#"{"showHooks":true}"#.utf8), forKey: PreferenceKey.appearance)
        let preferences = AppPreferences(storage: storage)
        #expect(!preferences.hideInputOfMutedPanes)
        #expect(!preferences.showInputOnlyInFocusedPane)
        preferences.hideInputOfMutedPanes = true
        preferences.showInputOnlyInFocusedPane = true
        let restored = AppPreferences(storage: storage)
        #expect(restored.hideInputOfMutedPanes)
        #expect(restored.showInputOnlyInFocusedPane)
        #expect(restored.showHooks)
    }

    @Test func muteAndFocusRulesComposeIndependently() {
        let preferences = AppPreferences(storage: MemoryStorage())
        func hidden(pane: Bool = false, tab: Bool = false, touch: Bool = false, focused: Bool = true) -> Bool {
            preferences.automaticallyHidesInput(paneMuted: pane, tabMuted: tab, multiPaneOnTouch: touch, focused: focused)
        }
        #expect(!hidden(pane: true, tab: true, touch: true, focused: false))
        preferences.hideInputOfMutedPanes = true
        #expect(hidden(pane: true))
        #expect(hidden(tab: true))
        #expect(!hidden(touch: true, focused: false))
        preferences.showInputOnlyInFocusedPane = true
        #expect(hidden(touch: true, focused: false))
        #expect(!hidden(touch: true, focused: true))
        #expect(hidden(tab: true, touch: true, focused: true))
        #expect(!hidden(touch: false, focused: false))
        preferences.hideInputOfMutedPanes = false
        #expect(!hidden(pane: true, tab: true, touch: true, focused: true))
    }
}
