import AppState
import Testing
@testable import ChatHost

/// The message box's one primary button (Mac and touch): Stop while the box is empty and Stop can be sent, also while
/// its own send waits for its receipt (the box cleared at the click), otherwise Send, off while there is nothing it
/// can send or its own send waits.
@Suite("ZeroKit composer primary button")
struct ZeroKitComposerPrimaryButtonTests {
    struct Input: CustomStringConvertible {
        var mode = "send", canSend = true, interruptAvailable = false, hasText = false, hasFiles = false
        var failedFile = false, ownSend = false, dialogOpen = false

        var description: String {
            "mode \(mode) canSend \(canSend) interrupt \(interruptAvailable) text \(hasText) files \(hasFiles) "
                + "failed \(failedFile) own \(ownSend) dialog \(dialogOpen)"
        }

        func button() -> ComposerPrimaryButton {
            ComposerPrimaryButton.of(mode: mode, canSend: canSend, canInterrupt: mode == "send" && interruptAvailable,
                                     hasText: hasText, hasFiles: hasFiles, failedFile: failedFile, ownSend: ownSend,
                                     dialogOpen: dialogOpen)
        }
    }

    /// The rule written out on its own: `canInterrupt` (the capabilities list `agent.interrupt` and the composer
    /// sends), Stop with no text and no attachment whatever its own send does, and Send's kind and disabled.
    static func rule(_ i: Input) -> ComposerPrimaryButton {
        let canInterrupt = i.mode == "send" && i.interruptAvailable
        let stopping = !i.hasText && !i.hasFiles && canInterrupt
        let disabled: Bool
        if i.mode != "send" { disabled = true }
        else if stopping { disabled = false }
        else if i.ownSend { disabled = true }
        else if i.dialogOpen { disabled = true }
        else { disabled = !i.canSend || (!i.hasText && !i.hasFiles) || i.ownSend || i.failedFile }
        return ComposerPrimaryButton(kind: stopping ? .stop : .send, enabled: !disabled)
    }

    @Test func everyCombinationFollowsTheRule() {
        var n = 0
        for mode in ["send", "readonly"] {
            for bits in 0..<(1 << 7) {
                let b = { (k: Int) in bits & (1 << k) != 0 }
                let i = Input(mode: mode, canSend: b(0), interruptAvailable: b(1), hasText: b(2), hasFiles: b(3),
                              failedFile: b(4), ownSend: b(5), dialogOpen: b(6))
                #expect(i.button() == Self.rule(i), "\(i)")
                n += 1
            }
        }
        #expect(n == 256)
    }

    /// The cases by name: the agent running gives Stop (the capabilities list `agent.interrupt`); idle it does not.
    @Test func namedCases() {
        let stop = ComposerPrimaryButton(kind: .stop, enabled: true)
        let send = ComposerPrimaryButton(kind: .send, enabled: true)
        let off = ComposerPrimaryButton(kind: .send, enabled: false)
        let cases: [(String, Input, ComposerPrimaryButton)] = [
            ("idle, empty", Input(), off),
            ("idle, text", Input(hasText: true), send),
            ("idle, attachment only", Input(hasFiles: true), send),
            ("idle, failed attachment", Input(hasText: true, hasFiles: true, failedFile: true), off),
            ("running, empty", Input(interruptAvailable: true), stop),
            ("running, empty, the composer not taking a message", Input(canSend: false, interruptAvailable: true), stop),
            ("running, text", Input(interruptAvailable: true, hasText: true), send),
            ("running, text, the composer not taking a message", Input(canSend: false, interruptAvailable: true, hasText: true), off),
            ("running, attachment only", Input(interruptAvailable: true, hasFiles: true), send),
            ("running, failed attachment only", Input(interruptAvailable: true, hasFiles: true, failedFile: true), off),
            ("running, Stop not offered, empty", Input(interruptAvailable: false), off),
            ("running, Stop not offered, text", Input(interruptAvailable: false, hasText: true), send),
            ("its own send on its way", Input(interruptAvailable: true, hasText: true, ownSend: true), off),
            ("its own send on its way, empty, running", Input(interruptAvailable: true, ownSend: true), stop),
            ("its own send on its way, empty, idle", Input(ownSend: true), off),
            ("a dialog open, text", Input(hasText: true, dialogOpen: true), off),
            ("a dialog open, empty, running", Input(interruptAvailable: true, dialogOpen: true), stop),
            ("read only", Input(mode: "readonly", interruptAvailable: true), off),
        ]
        for (name, input, want) in cases {
            #expect(input.button() == want, "\(name)")
        }
    }

    /// The Mac's box draws its button from `of(_:caps:failedFile:own:)` with what it holds: the capabilities as the
    /// conversation's header gives them, the composer state they make, its draft, its own send. With the agent working
    /// and the box empty the button is Stop from the click on: while its own send holds the terminal's write gate
    /// (`agent.interrupt` off for `input_busy`), before the receipt and after it while `gate_command` names that send,
    /// and once the gate is let go. Not for another device's write, nor when Stop could not be sent at the click.
    /// Constructed protocol data. Before: the Mac's box read `agent.interrupt` alone and drew Send, off, while the
    /// gate was held.
    @MainActor @Test func theMacBoxKeepsStopWhileItsOwnSendHoldsTheGate() {
        let working = #"{"available":["prompt.submit","agent.interrupt"]}"#
        let idle = #"{"available":["prompt.submit"],"unavailable":{"agent.interrupt":"not_working"}}"#
        func gated(_ command: String?) -> String {
            #"{"unavailable":{"prompt.submit":"input_busy","agent.interrupt":"input_busy"}"#
                + (command.map { #","gate_command":"\#($0)""# } ?? "") + "}"
        }
        func button(_ caps: String, draft: String = "", sending: Bool, own: ComposerPrimaryButton.OwnSend?) -> ComposerPrimaryButton {
            let tl = ZeroKitChatTimeline()
            tl.apply(.apply(headerJSON: #"{"conversation":{"id":"c1","agent":{"kind":"claude"},"generation":"g1"},"capabilities":"# + caps + "}",
                            upserts: [], removed: []))
            let c = tl.header.capabilities
            let composer = ComposerState.from(capabilitiesJSON: caps, viewOnly: false, child: false, agentName: "Claude")
            let box = ZeroKitSend.Box(text: draft, hasFiles: false, busy: sending, readOnly: false,
                                      dialogOpen: c.unavailable["prompt.submit"] == "request_pending", launch: nil,
                                      composer: composer, hasSession: true, agentName: "Claude")
            return ComposerPrimaryButton.of(box, caps: c, failedFile: false, own: own)
        }
        let stop = ComposerPrimaryButton(kind: .stop, enabled: true)
        let off = ComposerPrimaryButton(kind: .send, enabled: false)

        // At the click (text in the box): Send; Stop could be sent then.
        #expect(button(working, draft: "kiwi", sending: false, own: nil) == ComposerPrimaryButton(kind: .send, enabled: true))
        #expect(ComposerPrimaryButton.canInterrupt(
            ZeroKitSend.Box(text: "kiwi", hasFiles: false, busy: false, readOnly: false, dialogOpen: false, launch: nil,
                            composer: ComposerState(mode: "send", canSend: true), hasSession: true, agentName: "Claude"),
            caps: ZeroKitChatTimeline.CapabilitiesState(available: ["prompt.submit", "agent.interrupt"]), own: nil))
        let mine = ComposerPrimaryButton.OwnSend(stop: true)
        let cases: [(String, String, Bool, ComposerPrimaryButton.OwnSend?, ComposerPrimaryButton)] = [
            ("its send on its way, before the gate", working, true, mine, stop),
            ("its send holding the gate, no receipt yet", gated(nil), true, mine, stop),
            ("its send holding the gate, its id known", gated("c1"), true, mine, stop),
            ("its receipt in, the gate still naming it", gated("c1"), false, ComposerPrimaryButton.OwnSend(stop: true, command: "c1"), stop),
            ("the gate let go, the agent working", working, false, ComposerPrimaryButton.OwnSend(stop: true, command: "c1"), stop),
            ("another device's send holding the gate", gated("c9"), false, ComposerPrimaryButton.OwnSend(stop: true, command: "c1"), off),
            ("another device's send, none of its own", gated("c9"), false, nil, off),
            ("sent to an idle agent: no Stop at the click", gated(nil), true, ComposerPrimaryButton.OwnSend(stop: false), off),
            ("the gate let go, the agent idle", idle, false, ComposerPrimaryButton.OwnSend(stop: true, command: "c1"), off),
        ]
        for (name, caps, sending, own, want) in cases {
            #expect(button(caps, sending: sending, own: own) == want, "\(name)")
        }
    }
}
