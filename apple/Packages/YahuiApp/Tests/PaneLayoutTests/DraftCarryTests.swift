import Testing
@testable import ChatHost

/// A pane's draft goes with its terminal's chat binding: when the same terminal is bound to another
/// conversation (a session resumed or started in the terminal, a session check that followed it), the page
/// is reset for that conversation with `carry` and the draft's chips go along (chat.js `reset`).
@Suite("Draft carry") @MainActor
struct DraftCarryTests {
    @Test func theSameTerminalBoundToAnotherConversationCarriesTheDraft() {
        #expect(ChatWebController.carriesDraft(from: ("t1", "conv-s"), to: ("t1", "conv-r")))
    }

    @Test func nothingElseCarriesIt() {
        // The same conversation again (the page read again).
        #expect(!ChatWebController.carriesDraft(from: ("t1", "conv-s"), to: ("t1", "conv-s")))
        // No session before (a pane just made, a launch handed over) or after (the agent ended).
        #expect(!ChatWebController.carriesDraft(from: (nil, nil), to: ("t1", "conv-r")))
        #expect(!ChatWebController.carriesDraft(from: ("t1", nil), to: ("t1", "conv-r")))
        #expect(!ChatWebController.carriesDraft(from: ("t1", "conv-s"), to: ("t1", nil)))
        // Another terminal.
        #expect(!ChatWebController.carriesDraft(from: ("t1", "conv-s"), to: ("t2", "conv-r")))
        #expect(!ChatWebController.carriesDraft(from: ("t1", "conv-s"), to: (nil, "conv-r")))
    }
}
