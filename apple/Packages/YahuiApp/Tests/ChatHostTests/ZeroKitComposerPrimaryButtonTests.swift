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
}
