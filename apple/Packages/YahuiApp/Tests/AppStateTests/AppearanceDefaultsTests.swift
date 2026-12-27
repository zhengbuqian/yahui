import Foundation
import Testing
@testable import AppState

/// Settings › Appearance: "Group matching projects across machines" and "Hide input of muted panes" are on
/// where nothing says otherwise; what was saved stays.
@MainActor @Suite("Appearance defaults")
struct AppearanceDefaultsTests {
    /// Appearance saved without these keys (by a build before them) takes their defaults; the saved keys stay.
    @Test func aMissingKeyIsOn() throws {
        let json = Data(#"{"showHooks":true}"#.utf8)
        let saved = try JSONDecoder().decode(AppPreferences.Saved.self, from: json)
        #expect(saved.groupProjects)
        #expect(saved.hideInputOfMutedPanes)
        #expect(saved.showHooks)
        #expect(AppPreferences.Saved().groupProjects && AppPreferences.Saved().hideInputOfMutedPanes)

        let storage = MemoryStorage()
        storage.set(json, forKey: PreferenceKey.appearance)
        let p = AppPreferences(storage: storage)
        #expect(p.groupProjects)
        #expect(p.hideInputOfMutedPanes)
        #expect(p.showHooks)
    }

    /// A saved off stays off. The toggles are saved as one value with every key, so a device that changed any
    /// appearance toggle while these were off has them saved off and keeps them off.
    @Test func aSavedOffStaysOff() throws {
        let json = Data(#"{"groupProjects":false,"hideInputOfMutedPanes":false,"showHooks":false}"#.utf8)
        let saved = try JSONDecoder().decode(AppPreferences.Saved.self, from: json)
        #expect(!saved.groupProjects)
        #expect(!saved.hideInputOfMutedPanes)

        let storage = MemoryStorage()
        storage.set(json, forKey: PreferenceKey.appearance)
        let p = AppPreferences(storage: storage)
        #expect(!p.groupProjects)
        #expect(!p.hideInputOfMutedPanes)
        p.showHooks = true
        let again = AppPreferences(storage: storage)
        #expect(!again.groupProjects && !again.hideInputOfMutedPanes && again.showHooks)
    }
}
