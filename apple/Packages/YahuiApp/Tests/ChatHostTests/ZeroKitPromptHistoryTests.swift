#if os(macOS)
import AppKit
#endif
import Foundation
import Testing
@testable import ChatHost

/// Up and Down in the message box walk the conversation's prompts (`ZeroKitPromptHistory`), and the prompts are the
/// user messages sent whole (`ZeroKitChatTimeline.promptHistory`).
@Suite("ZeroKit prompt history")
@MainActor
struct ZeroKitPromptHistoryTests {
    /// The box: its text and caret (or selection), and what the rule is asked with.
    struct Box {
        var history = ZeroKitPromptHistory()
        var text = ""
        var selection = NSRange(location: 0, length: 0)
        var isMultiline = false
        var prompts = ["newest", "middle", "oldest"]
        var promptReads = 0

        /// Presses `key` and applies the outcome as the box does.
        @discardableResult
        mutating func press(_ key: ZeroKitPromptHistory.Key, modified: Bool = false, blocked: Bool = false) -> ZeroKitPromptHistory.Outcome {
            let list = prompts
            var reads = 0
            let outcome = history.key(key, text: text, selection: selection, isMultiline: isMultiline, modified: modified,
                                      blocked: blocked, prompts: { reads += 1; return list })
            promptReads += reads
            if case .show(let t) = outcome {
                text = t
                selection = NSRange(location: (t as NSString).length, length: 0)
            }
            return outcome
        }

        mutating func type(_ t: String) {
            text = t
            selection = NSRange(location: (t as NSString).length, length: 0)
            history.edited()
        }
    }

    @Test func upInAnEmptyBoxStartsWithTheNewestAndWalksOlder() {
        var box = Box()
        #expect(box.press(.up) == .show("newest"))
        #expect(box.press(.up) == .show("middle"))
        #expect(box.press(.up) == .show("oldest"))
        #expect(box.press(.up) == .consumed, "Up at the oldest stays there")
        #expect(box.text == "oldest")
        #expect(box.press(.down) == .show("middle"))
        #expect(box.press(.down) == .show("newest"))
        #expect(box.press(.down) == .show(""), "Down past the newest brings back the box's own text")
        #expect(!box.history.isBrowsing)
        #expect(box.press(.down) == .pass)
        #expect(box.promptReads == 1, "the prompts are read once, when browsing starts")
    }

    @Test func browsingStartsOnlyWithUpInAnEmptyBoxWithoutSelection() {
        var box = Box()
        #expect(box.press(.down) == .pass)
        box.type("draft")
        #expect(box.press(.up) == .pass)
        box.text = ""
        box.selection = NSRange(location: 0, length: 0)
        box.prompts = []
        #expect(box.press(.up) == .pass, "no prompts: nothing to browse")
        #expect(!box.history.isBrowsing)
        box.prompts = ["one"]
        box.text = "ab"
        box.selection = NSRange(location: 0, length: 2)
        #expect(box.press(.up) == .pass, "a selection is the text's")
        #expect(box.promptReads == 1, "read only for Up in the empty box (the empty list)")
    }

    @Test func escRestoresTheOriginalAndEndsBrowsing() {
        var box = Box()
        #expect(box.press(.escape) == .pass, "Esc outside browsing is not history's")
        box.press(.up)
        box.press(.up)
        #expect(box.press(.escape) == .show(""))
        #expect(!box.history.isBrowsing)
        #expect(box.press(.escape) == .pass)
    }

    @Test func severalLinesMoveThroughHistoryOnlyFromTheEdges() {
        var box = Box()
        box.prompts = ["first line\nsecond line", "one line"]
        #expect(box.press(.up) == .show("first line\nsecond line"))
        box.selection = NSRange(location: 3, length: 0)
        #expect(box.press(.up) == .pass, "inside a text of two lines Up moves the caret")
        #expect(box.press(.down) == .pass)
        box.selection = NSRange(location: 0, length: 0)
        #expect(box.press(.up) == .show("one line"))
        #expect(box.press(.down) == .show("first line\nsecond line"), "from the end Down goes newer")
        box.selection = NSRange(location: 0, length: 0)
        #expect(box.press(.down) == .pass, "Down from the start of several lines moves the caret")
    }

    @Test func aWrappedLineCountsAsSeveralLines() {
        var box = Box()
        box.prompts = ["a long prompt that wraps", "older"]
        box.press(.up)
        box.isMultiline = true
        box.selection = NSRange(location: 5, length: 0)
        #expect(box.press(.up) == .pass)
        box.selection = NSRange(location: 0, length: 0)
        #expect(box.press(.up) == .show("older"))
    }

    @Test func anEditEndsBrowsingAndKeepsTheText() {
        var box = Box()
        box.press(.up)
        box.type("newest!")
        #expect(!box.history.isBrowsing)
        #expect(box.press(.up) == .pass)
        #expect(box.press(.escape) == .pass)
        #expect(box.text == "newest!")

        // A change the rule did not see (the box's text set from elsewhere) ends it too.
        var other = Box()
        other.press(.up)
        other.text = "changed"
        #expect(other.press(.down) == .pass)
        #expect(!other.history.isBrowsing)
    }

    @Test func modifiedKeysNeverBrowse() {
        var box = Box()
        #expect(box.press(.up, modified: true) == .pass)
        box.press(.up)
        #expect(box.press(.up, modified: true) == .pass)
        #expect(box.press(.down, modified: true) == .pass)
        #expect(box.press(.escape, modified: true) == .pass)
        #expect(box.text == "newest")
    }

    @Test func nothingWhileBlocked() {
        var box = Box()
        #expect(box.press(.up, blocked: true) == .pass)
        #expect(box.promptReads == 0)
        box.press(.up)
        #expect(box.press(.up, blocked: true) == .pass)
        #expect(box.press(.escape, blocked: true) == .pass)
        #expect(box.history.isBrowsing)
        #expect(box.text == "newest")
    }

    // MARK: The prompts

    static func user(_ id: String, _ pos: Int, blocks: String) -> String {
        #"{"id":"\#(id)","position":"\#(pos)","revision":"1","kind":"user_message","blocks":[\#(blocks)]}"#
    }

    @Test func thePromptsAreTheWholeTextMessagesNewestFirst() {
        let t = ZeroKitChatTimeline()
        let items = [
            Self.user("u1", 1, blocks: #"{"type":"text","body":{"text":"first"}}"#),
            #"{"id":"a1","position":"2","revision":"1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"an answer"}}]}"#,
            Self.user("u2", 3, blocks: #"{"type":"text","body":{"text":"look at this"}},{"type":"paste","body":{"text":"pasted\nlines"}}"#),
            Self.user("u3", 4, blocks: #"{"type":"text","body":{"text":"cut","truncated":true}}"#),
            Self.user("u4", 5, blocks: #"{"type":"text","body":{"preview":"held","content":{"id":"c1","version":"1","size":9000}}}"#),
            Self.user("u5", 6, blocks: #"{"type":"text","body":{"text":"with a file"}},{"type":"file","path":"/Users/example/a.txt"}"#),
            Self.user("u6", 7, blocks: #"{"type":"text","body":{"text":"  \n "}}"#),
            Self.user("u7", 8, blocks: ""),
            Self.user("u8", 9, blocks: #"{"type":"text","body":{"text":"/review now","content":null}}"#),
        ]
        t.apply(.apply(headerJSON: "{}", upserts: items, removed: []))
        #expect(t.promptHistory() == ["/review now", "look at this\n\npasted\nlines", "first"])
    }
}

#if os(macOS)
/// The Mac message box turns Up, Down and Esc into the history's outcomes.
@Suite("ZeroKit Mac composer prompt history")
@MainActor
struct ZeroKitComposerPromptHistoryKeysTests {
    private func key(_ code: UInt16, _ chars: String, flags: NSEvent.ModifierFlags = [.numericPad, .function]) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                      context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
                                      keyCode: code))
    }

    private static let down = String(UnicodeScalar(UInt16(NSDownArrowFunctionKey))!)
    private static let up = String(UnicodeScalar(UInt16(NSUpArrowFunctionKey))!)

    private func box() -> ZeroKitComposerTextView.ZeroKitInputTextView {
        let tv = ZeroKitComposerTextView.ZeroKitInputTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 22))
        tv.promptHistory = { ["newest prompt", "older prompt"] }
        return tv
    }

    @Test func upInAnEmptyBoxShowsTheNewestAndEscRestores() throws {
        let tv = box()
        var shown: [String] = []
        tv.onHistoryText = { shown.append($0) }
        var cancels = 0
        tv.onCancelPopup = { cancels += 1 }
        tv.keyDown(with: try key(126, Self.up))
        #expect(tv.string == "newest prompt")
        #expect(tv.selectedRange() == NSRange(location: 13, length: 0), "the caret at the end")
        tv.keyDown(with: try key(126, Self.up))
        #expect(tv.string == "older prompt")
        tv.keyDown(with: try key(53, "\u{1B}", flags: []))
        #expect(tv.string == "")
        #expect(shown == ["newest prompt", "older prompt", ""])
        #expect(cancels == 0, "Esc while browsing is history's")
        tv.keyDown(with: try key(53, "\u{1B}", flags: []))
        #expect(cancels == 1)
    }

    @Test func typingEndsBrowsing() throws {
        let tv = box()
        tv.keyDown(with: try key(126, Self.up))
        tv.insertText("!", replacementRange: tv.selectedRange())
        #expect(tv.string == "newest prompt!")
        tv.keyDown(with: try key(53, "\u{1B}", flags: []))
        #expect(tv.string == "newest prompt!", "after an edit Esc does not bring back the old text")
    }

    @Test func anOpenListOrALockedBoxKeepsTheArrowKeys() throws {
        let tv = box()
        tv.hasMenu = true
        tv.keyDown(with: try key(126, Self.up))
        #expect(tv.string == "")
        tv.hasMenu = false
        tv.isEditable = false
        tv.keyDown(with: try key(126, Self.up))
        #expect(tv.string == "")
        tv.isEditable = true
        tv.keyDown(with: try key(126, Self.up, flags: [.numericPad, .function, .option]))
        #expect(tv.string == "")
        tv.keyDown(with: try key(126, Self.up, flags: [.numericPad, .function, .capsLock]))
        #expect(tv.string == "newest prompt", "Caps Lock is not a modifier a person holds")
    }
}
#endif
