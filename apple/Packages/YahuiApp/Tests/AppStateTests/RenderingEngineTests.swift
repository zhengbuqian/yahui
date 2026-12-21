import Foundation
import Testing
@testable import AppState

/// Settings › Appearance › Renderer: what draws chat panes and the file viewer.
@MainActor
@Suite("Rendering engine setting")
struct RenderingEngineTests {
    /// Nothing but the setting picks the renderer: without it, chat panes and the viewer are Web,
    /// whatever the build or its environment.
    @Test func defaultIsWebForChatAndViewer() {
        #expect(ChatStore(storage: MemoryStorage()).renderer(machineId: "m1", paneId: "p1") == .web)
        #expect(FilePanelStore(storage: MemoryStorage()).viewerRenderer == .web)
        let m = AppModel(storage: MemoryStorage())
        #expect(m.chatRenderer("m1", "p1") == .web)
        #expect(m.filePanel.viewerRenderer == .web)
        #expect(m.preferences.renderingEngine == .web)
    }

    /// ZeroKit chosen: a pane without its own choice and the viewer draw with ZeroKit, and so does a
    /// new model on the same storage.
    @Test func zeroKitAppliesToPanesAndViewerAndPersists() {
        let storage = MemoryStorage()
        let m = AppModel(storage: storage)
        m.preferences.renderingEngine = .zerokit
        #expect(m.chatRenderer("m1", "p1") == .zerokit)
        #expect(m.filePanel.viewerRenderer == .zerokit)

        let again = AppModel(storage: storage)
        #expect(again.preferences.renderingEngine == .zerokit)
        #expect(again.chatRenderer("m1", "p2") == .zerokit)
        #expect(again.filePanel.viewerRenderer == .zerokit)

        // A value this build does not know: Web.
        let later = MemoryStorage()
        later.set(Data(#""later""#.utf8), forKey: PreferenceKey.renderingEngine)
        #expect(AppPreferences(storage: later).renderingEngine == .web)
    }

    /// A pane's or the viewer's own choice wins until the setting changes; the change drops every
    /// pane's choice (side by side too) and sets the viewer. Own choices are never saved.
    @Test func ownChoicesLastUntilTheSettingChanges() {
        let storage = MemoryStorage()
        let m = AppModel(storage: storage)
        m.toggleChatRenderer("m1", "p1")
        m.toggleChatSplitRenderer("m1", "p2")
        m.filePanel.toggleViewerRenderer()
        #expect(m.chatRenderer("m1", "p1") == .zerokit)
        #expect(m.chatRenderer("m1", "p2") == .split)
        #expect(m.chatRenderer("m1", "p3") == .web)
        #expect(m.filePanel.viewerRenderer == .zerokit)
        #expect(AppModel(storage: storage).chatRenderer("m1", "p1") == .web, "a pane's own choice is not saved")
        #expect(AppModel(storage: storage).filePanel.viewerRenderer == .web, "nor the viewer's")

        m.preferences.renderingEngine = .zerokit
        #expect(m.chats.renderers.isEmpty)
        #expect(m.chatRenderer("m1", "p1") == .zerokit)
        #expect(m.chatRenderer("m1", "p2") == .zerokit, "side by side is dropped too")
        #expect(m.chatRenderer("m1", "p3") == .zerokit)
        #expect(m.filePanel.viewerRenderer == .zerokit)

        m.toggleChatRenderer("m1", "p1")
        m.filePanel.toggleViewerRenderer()
        #expect(m.chatRenderer("m1", "p1") == .web)
        #expect(m.chatRenderer("m1", "p2") == .zerokit)
        #expect(m.filePanel.viewerRenderer == .web)

        m.preferences.renderingEngine = .web
        #expect(m.chats.renderers.isEmpty)
        #expect(m.chatRenderer("m1", "p1") == .web)
        #expect(m.chatRenderer("m1", "p2") == .web)
        #expect(m.filePanel.viewerRenderer == .web)

        m.toggleChatRenderer("m1", "p2")
        #expect(m.chatRenderer("m1", "p2") == .zerokit, "the pane switches on its own again")
    }

    /// Show frame rate: off by default, kept under its own key, the rest of the appearance untouched.
    @Test func showFrameRateIsOffByDefaultAndPersists() {
        let storage = MemoryStorage()
        let p = AppPreferences(storage: storage)
        #expect(!p.showFrameRate)
        p.showFrameRate = true
        #expect(AppPreferences(storage: storage).showFrameRate)
        #expect(storage.data(forKey: PreferenceKey.appearance) == nil)
        AppPreferences(storage: storage).showFrameRate = false
        #expect(!AppPreferences(storage: storage).showFrameRate)
    }

    @Test func labels() {
        #expect(L10n.t("settings.renderer") == "Renderer")
        #expect(RenderingEngine.allCases.map(\.name) == ["Web", "ZeroKit (Beta)"])
        #expect(L10n.t("settings.showFrameRate") == "Show frame rate")
    }
}
