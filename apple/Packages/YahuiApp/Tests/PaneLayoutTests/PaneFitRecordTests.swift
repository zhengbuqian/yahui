#if os(macOS)
import AppKit
import AppState
import SwiftUI
import TerminalKit
import Testing
@testable import PaneLayout

/// The window's record of a tab's fit (`WindowState.paneFits`): the pane grid writes the fit of the tab it
/// shows, also when it shows another tab whose fit equals the one drawn before. The shell's sizing of the
/// tab's session, pane navigation, the next fit's hysteresis and a held gap's badges read it.
@Suite("Pane fit record") @MainActor
struct PaneFitRecordTests {
    /// A left/right split whose first side gets 3%: too narrow, so it is drawn stacked.
    static func narrow(_ id: String) -> TabInfo {
        TabInfo(id: id, workspaceId: "w1", runtimeId: "r1", label: id, paneIds: [id + "a", id + "b"],
                layout: .split(.horizontal, ratio: 0.03, first: .pane(id + "a"), second: .pane(id + "b")))
    }

    private func until(_ host: NSView, _ done: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !done(), ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func theShownTabsFitIsRecordedWhenItEqualsTheTabShownBefore() async throws {
        let model = AppModel(storage: MemoryStorage())
        let surfaces = SurfaceRegistry(runtime: try GhosttyRuntime(configText: GhosttyRuntime.defaultConfig))
        let ratioDrag = RatioDrag { _ in nil }
        func grid(_ tab: TabInfo) -> PaneGrid { PaneGrid(model: model, tab: tab, session: nil, surfaces: surfaces, ratioDrag: ratioDrag) }
        let host = NSHostingView(rootView: grid(Self.narrow("t1")))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        let stacked = PaneFit(stacked: [[]])

        await until(host) { model.window.paneFit(in: "t1") != nil }
        try #require(model.window.paneFit(in: "t1") == stacked, "the first tab is drawn stacked")
        // The same grid shows the second tab, drawn stacked too: an equal fit.
        host.rootView = grid(Self.narrow("t2"))
        await until(host) { model.window.paneFit(in: "t2") != nil }
        #expect(model.window.paneFit(in: "t2") == stacked, "the shown tab's fit is recorded")
    }
}
#endif
