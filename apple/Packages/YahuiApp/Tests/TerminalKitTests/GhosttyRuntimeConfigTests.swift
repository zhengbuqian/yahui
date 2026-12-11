import Testing
@testable import TerminalKit

/// The iPhone's screens and the iPad's window share the app's one runtime, and each applies the
/// theme when it shows: the config text in use already makes no new config (a size-class change
/// back and forth adds nothing).
@MainActor @Suite("Ghostty runtime config")
struct GhosttyRuntimeConfigTests {
    @Test func theTextInUseMakesNoNewConfig() throws {
        let r = try GhosttyRuntime()
        let text = GhosttyRuntime.configText(foreground: "#d0d0d0", background: "#101010", cursor: nil, palette: [])
        r.updateConfig(text)
        let applied = r.config
        r.updateConfig(text)
        #expect(r.config == applied, "the same text again keeps the config")
        r.updateConfig(GhosttyRuntime.configText(foreground: "#d0d0d0", background: "#101010", cursor: nil, palette: [], fontSize: 15))
        #expect(r.config != applied, "another text makes a new one")
    }
}
