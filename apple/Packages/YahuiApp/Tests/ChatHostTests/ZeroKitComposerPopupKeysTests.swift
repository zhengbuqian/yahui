#if os(macOS)
import AppKit
import Testing
@testable import ChatHost

/// While the `/` or `@` popup offers rows, the message box's Up and Down move its highlight, Return and Tab accept
/// it and Esc closes it, whatever flags the key event carries besides the modifiers a person holds (the arrow keys
/// carry the numeric-pad and function flags; Caps Lock its own).
@Suite("ZeroKit Mac composer popup keys")
@MainActor
struct ZeroKitComposerPopupKeysTests {
    private func key(_ code: UInt16, _ chars: String, flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                      context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
                                      keyCode: code))
    }

    private static let down = String(UnicodeScalar(UInt16(NSDownArrowFunctionKey))!)
    private static let up = String(UnicodeScalar(UInt16(NSUpArrowFunctionKey))!)

    @Test func theArrowKeysMoveThePopupsHighlight() throws {
        let tv = ZeroKitComposerTextView.ZeroKitInputTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        tv.hasPopup = true
        var moves: [Int] = []
        tv.onMovePopupSelection = { moves.append($0) }
        tv.keyDown(with: try key(125, Self.down, flags: [.numericPad, .function]))
        tv.keyDown(with: try key(126, Self.up, flags: [.numericPad, .function]))
        tv.keyDown(with: try key(125, Self.down, flags: [.numericPad, .function, .capsLock]))
        #expect(moves == [1, -1, 1])
    }

    @Test func returnTabAndEscWithCapsLock() throws {
        let tv = ZeroKitComposerTextView.ZeroKitInputTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        tv.hasPopup = true
        var accepted = 0, cancelled = 0, submitted = 0
        tv.onAcceptPopup = { accepted += 1 }
        tv.onCancelPopup = { cancelled += 1 }
        tv.onSubmit = { submitted += 1 }
        tv.keyDown(with: try key(36, "\r", flags: [.capsLock]))
        tv.keyDown(with: try key(48, "\t", flags: [.capsLock]))
        tv.keyDown(with: try key(53, "\u{1B}", flags: [.capsLock]))
        #expect((accepted, cancelled, submitted) == (2, 1, 0))
    }

    @Test func shiftedArrowsAreTheTextsOwn() throws {
        let tv = ZeroKitComposerTextView.ZeroKitInputTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        tv.hasPopup = true
        var moves: [Int] = []
        tv.onMovePopupSelection = { moves.append($0) }
        tv.keyDown(with: try key(125, Self.down, flags: [.numericPad, .function, .shift]))
        #expect(moves.isEmpty)
    }
}
#endif
