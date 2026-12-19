import AppState
import Foundation
import Testing
@testable import ChatHost

/// The Mac's sub-agent panel: every push of its session goes to the page with the page's number for the panel's
/// opening (the page drops one of another opening), the record read anew (a reset) included.
@Suite("Sub-agent panel") @MainActor
struct SubagentPanelTests {
    @Test func everyPushOfThePanelNamesItsOpeningAndAResetGoesToo() {
        #expect(ChatWebController.childCall(.reset, open: 3) == "yahuiChat.child.reset(3)")
        #expect(ChatWebController.childCall(.apply(headerJSON: "{}", upserts: ["{\"id\":\"c1\"}"], removed: ["c0"]), open: 3)
            == "yahuiChat.child.apply({\"header\":{},\"upserts\":[{\"id\":\"c1\"}],\"removed\":[\"c0\"]}, 3)")
        #expect(ChatWebController.childCall(.closed("runtime_offline"), open: 3) == "yahuiChat.child.failed(\"runtime_offline\", 3)")
        #expect(ChatWebController.childCall(.loading(true, error: nil), open: 3) == nil)
    }
}
