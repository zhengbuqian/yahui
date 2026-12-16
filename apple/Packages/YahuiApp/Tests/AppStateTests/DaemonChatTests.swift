import Foundation
import Testing
@testable import AppState

@Suite("Unbound session verification") @MainActor
struct DaemonChatTests {
    @Test func verificationFailuresExplainRecovery() {
        #expect(ChatUnavailableText.verificationFailure(#"{"reason":"session_unreadable"}"#).contains("Widen"))
        #expect(ChatUnavailableText.verificationFailure(#"{"reason":"panel_not_seen"}"#).contains("input box"))
        #expect(ChatUnavailableText.verificationFailure(#"{"reason":"no_match"}"#).contains("record"))
        #expect(ChatUnavailableText.verificationFailure(nil) == L10n.t("chat.check.failed"))
    }

    @Test func chatToggleUsesRemedyAndSubmitsToTheSelectedTerminal() async {
        let c = managedClient {
            $0.terminals[0].agentKind = "example-agent"
            // As the source offers it: beside the first prompt and the integration.
            $0.terminals[0].chatBinding = .unavailable(reason: "awaiting_first_prompt", remedies: [
                ChatRemedy(kind: "first_prompt"), ChatRemedy(kind: "verify_session"),
                ChatRemedy(kind: "install_integration", command: "herdr integration install example-agent"),
            ])
        }
        c.submitResult = { _ in SubmitOutcome(commandId: "verify-1", status: .accepted, resultJSON: #"{"outcome":"verified"}"#) }
        let m = await zoomModel(c)
        #expect(m.canToggleChat("m1", "p1") == .enabled)
        // The enabled toggle says what its click does: the check, and the integration beside it.
        let hint = m.chatToggleCheckHint("m1", "p1")
        #expect(hint?.contains("chat button") == true && hint?.contains("herdr integration install example-agent") == true)
        #expect(m.paneMode("m1", "p1") == .terminal)
        await m.identifyChatSession("m1", "p1")
        #expect(c.submits.count == 1)
        #expect(c.submits.first?.kind == "agent.verify_session")
        #expect(c.submits.first?.input == #"{"terminal_id":"x1"}"#)
        #expect(c.submits.first?.runtime == "r1")
    }

    @Test func missingRemedyAndAnInFlightCheckDoNotEnableTheToggle() async {
        let c = managedClient {
            $0.terminals[0].agentKind = "codex"
            $0.terminals[0].chatBinding = .unavailable(reason: "awaiting_first_prompt")
        }
        let m = await zoomModel(c)
        #expect(!m.canToggleChat("m1", "p1").isEnabled)
        m.checkingChatSessions.insert("m1:p1")
        await m.identifyChatSession("m1", "p1")
        #expect(c.submits.isEmpty)
    }

    /// A pane whose agent is being started has the launch for its chat side: the toggle switches between the
    /// launch and its terminal, and the session check waits for the launch to end. Before: with the check
    /// among the remedies the toggle ran the check, and the pane could not go back from the terminal to the
    /// launch's question.
    @Test func aPaneBeingStartedTogglesBetweenTheLaunchAndItsTerminal() async {
        let c = managedClient {
            $0.terminals[0].agentKind = "example-agent"
            $0.terminals[0].chatBinding = .unavailable(reason: "awaiting_first_prompt", remedies: [
                ChatRemedy(kind: "first_prompt"), ChatRemedy(kind: "verify_session"),
            ])
            $0.terminals[0].launch = TerminalLaunchInfo(id: "l1", agent: "example-agent", name: "Example Agent", state: .asking,
                                                        json: #"{"id":"l1"}"#)
        }
        let m = await zoomModel(c)
        #expect(m.canToggleChat("m1", "p1") == .enabled && m.chatToggleCheckHint("m1", "p1") == nil)
        #expect(m.paneMode("m1", "p1") == .chat)
        m.togglePaneMode("m1", "p1")
        #expect(m.paneMode("m1", "p1") == .terminal)
        m.togglePaneMode("m1", "p1")
        #expect(m.paneMode("m1", "p1") == .chat)
        for _ in 0..<5 { await Task.yield() }
        #expect(c.submits.isEmpty)
    }

    /// A machine this app may not type on: no check to run, so the toggle is disabled and its text does not
    /// tell the user to click it.
    @Test func aReadOnlyMachineIsNotToldToClick() async {
        let c = managedClient {
            $0.terminals[0].agentKind = "example-agent"
            $0.terminals[0].chatBinding = .unavailable(reason: "awaiting_first_prompt", remedies: [
                ChatRemedy(kind: "first_prompt"), ChatRemedy(kind: "verify_session"),
            ])
        }
        c.machineList = [MachineInfo(id: "m1", label: "mac", reachable: true, readOnly: true)]
        let m = await zoomModel(c)
        #expect(m.chatToggleCheckHint("m1", "p1") == nil)
        let a = m.canToggleChat("m1", "p1")
        #expect(!a.isEnabled && !a.isHidden)
        #expect(a.reason?.contains("chat button") == false && a.reason?.contains("verify_session") == false)
    }
}
