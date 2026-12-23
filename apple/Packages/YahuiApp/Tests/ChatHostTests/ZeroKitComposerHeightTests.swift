#if os(macOS)
import AppKit
import AppState
import Foundation
import Observation
import SwiftUI
import Testing
@testable import ChatHost

/// The Mac message box's height follows the text as laid out: typed text, text an input method holds uncommitted
/// (marked text), its commit or cancel, a programmatic change and a new width; up to the box's maximum, scrolling
/// beyond it.
@Suite("ZeroKit Mac composer height", .serialized)
@MainActor
struct ZeroKitComposerHeightTests {
    @MainActor @Observable final class BoxState {
        var text = ""
        var height: CGFloat = 22
        var width: CGFloat
        var recalled: [String] = []
        init(width: CGFloat) { self.width = width }
    }

    /// The text view as the pane builds it, its height applied to its frame as the pane applies it.
    struct Box: View {
        @Bindable var state: BoxState
        let controller: ZeroKitChatController

        var body: some View {
            ZeroKitComposerTextView(
                text: $state.text,
                measuredHeight: $state.height,
                cursorUTF16Offset: .constant(0),
                textColor: .labelColor,
                placeholderColor: .secondaryLabelColor,
                accentColor: .controlAccentColor,
                isDisabled: false,
                canAttach: false,
                hasPopup: false,
                hasMenu: false,
                hasActiveFind: false,
                controller: controller,
                onActivatePane: {},
                onMovePopupSelection: { _ in },
                onAcceptPopup: {},
                onCancelPopup: {},
                onAttachFileURLs: { _ in },
                onAttachImageData: { _, _, _ in },
                onRequestFindBar: {},
                onStepFindMatch: { _ in },
                onHistoryText: { state.recalled.append($0) },
                onSubmit: {}
            )
            .frame(width: state.width, height: state.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    @MainActor final class Host {
        /// Held here: the controller holds its model weakly.
        let model = AppModel(storage: MemoryStorage())
        let controller: ZeroKitChatController
        let state: BoxState
        let window: NSWindow
        let textView: NSTextView

        init(width: CGFloat = 240) throws {
            controller = ZeroKitChatController(machineId: "m1", paneId: "p1", model: model)
            state = BoxState(width: width)
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.borderless],
                              backing: .buffered, defer: false)
            window.contentView = NSHostingView(rootView: Box(state: state, controller: controller))
            window.contentView?.layoutSubtreeIfNeeded()
            Self.pump(0.1)
            textView = try #require(controller.composerTextView, "the text view is built")
        }

        static func pump(_ seconds: TimeInterval) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }

        /// Lets the run loop and the main actor turn until `cond` holds (at most about two seconds).
        @discardableResult
        func settle(_ cond: () -> Bool = { false }) async -> Bool {
            for _ in 0..<100 {
                if cond() { return true }
                Self.pump(0.01)
                try? await Task.sleep(for: .milliseconds(10))
            }
            return cond()
        }

        /// The settled height (no change for a few turns).
        func settledHeight() async -> CGFloat {
            var last = state.height, same = 0
            for _ in 0..<100 where same < 5 {
                Self.pump(0.01)
                try? await Task.sleep(for: .milliseconds(10))
                if state.height == last { same += 1 } else { same = 0; last = state.height }
            }
            return state.height
        }

        var lines: Int {
            guard let lm = textView.layoutManager, let tc = textView.textContainer else { return 0 }
            lm.ensureLayout(for: tc)
            var n = 0
            lm.enumerateLineFragments(forGlyphRange: lm.glyphRange(for: tc)) { _, _, _, _, _ in n += 1 }
            return n
        }

        /// Types `x` until a line is full: as many as fit on one line (counted with the layout settled after each).
        func fillOneLine() async throws {
            var wrapAt = 0
            for n in 1...400 {
                textView.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
                Self.pump(0.01)
                if lines > 1 { wrapAt = n; break }
            }
            textView.insertText("", replacementRange: NSRange(location: 0, length: (textView.string as NSString).length))
            for _ in 0..<max(0, wrapAt - 1) {
                textView.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            Self.pump(0.05)
            #expect(lines == 1 && textView.string.count > 10,
                    "one full line typed: \(textView.string.count) characters, \(lines) lines, wrapped at \(wrapAt)")
        }

        /// The input method's uncommitted text at the end, as an input method sets it.
        func mark(_ s: String) {
            textView.setMarkedText(s, selectedRange: NSRange(location: (s as NSString).length, length: 0),
                                   replacementRange: NSRange(location: NSNotFound, length: 0))
        }
    }

    /// Uncommitted text that wraps to a second line makes the box two lines tall before it is committed; committed,
    /// the box stays two lines.
    @Test func markedTextThatWrapsGrowsTheBoxBeforeItIsCommitted() async throws {
        let h = try Host()
        try await h.fillOneLine()
        let one = await h.settledHeight()
        #expect(one >= 22 && one < 30, "one line: \(one)")

        h.mark("nihao")
        #expect(h.textView.hasMarkedText())
        let grew = await h.settle { h.state.height > one + 8 }
        #expect(grew, "the box grows while the text is marked: \(h.state.height), one line \(one)")
        let marked = await h.settledHeight()
        #expect(h.textView.hasMarkedText(), "still uncommitted")
        #expect(h.lines == 2)

        h.textView.insertText("nihao", replacementRange: h.textView.markedRange())
        #expect(!h.textView.hasMarkedText())
        let committed = await h.settledHeight()
        #expect(h.lines == 2)
        #expect(committed == marked, "committed: \(committed), marked: \(marked)")
        #expect(h.state.text.hasSuffix("xnihao"), "the committed text reaches the draft")
    }

    /// Uncommitted text cancelled (cleared and unmarked): back to one line, the typed text unchanged.
    @Test func cancelledMarkedTextShrinksTheBoxBack() async throws {
        let h = try Host()
        try await h.fillOneLine()
        let typed = h.textView.string
        let one = await h.settledHeight()

        h.mark("nihao")
        let grew = await h.settle { h.state.height > one + 8 }
        #expect(grew, "the box grows while the text is marked: \(h.state.height), one line \(one)")

        h.mark("")
        h.textView.unmarkText()
        #expect(!h.textView.hasMarkedText())
        let back = await h.settle { h.state.height == one }
        #expect(back, "one line again: \(h.state.height), one line \(one)")
        #expect(h.textView.string == typed)
    }

    /// A change of the draft that no typing made (the pane setting it), and a new width, are followed too; the height stops at the box's
    /// maximum, which scrolls; an emptied box is one line.
    @Test func programmaticChangesAndWidthAreFollowed() async throws {
        let h = try Host()
        h.state.text = String(repeating: "word ", count: 12)
        let grew = await h.settle { h.state.height > 30 }
        #expect(grew, "a programmatic change that wraps grows the box: \(h.state.height)")
        let narrow = await h.settledHeight()
        let narrowLines = h.lines
        #expect(narrowLines >= 2)

        h.state.width = 560
        let shrank = await h.settle { h.state.height < narrow }
        #expect(shrank, "wider, fewer lines: \(h.state.height) against \(narrow)")
        #expect(h.lines < narrowLines)

        h.state.text = (1...20).map { "line \($0)" }.joined(separator: "\n")
        let full = await h.settle { h.state.height == 166 }
        #expect(full, "the maximum: \(h.state.height)")
        #expect(h.textView.enclosingScrollView?.hasVerticalScroller == true, "beyond the maximum the box scrolls")

        h.state.text = ""
        let empty = await h.settle { h.state.height == 22 }
        #expect(empty, "empty: one line, \(h.state.height)")
    }

    /// A prompt recalled with Up is the draft, the caret at its end, and the box grows to it; Esc brings back the
    /// empty box at one line.
    @Test func aRecalledPromptIsTheDraftAndSetsTheHeight() async throws {
        let h = try Host()
        let prompt = "first line\nsecond line\nthird line"
        let json = #"{"type":"text","body":{"text":"first line\nsecond line\nthird line"}}"#
        h.controller.timeline.apply(.apply(headerJSON: "{}", upserts: [
            #"{"id":"u1","position":"1","revision":"1","kind":"user_message","blocks":[\#(json)]}"#
        ], removed: []))
        let up = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0,
                                               windowNumber: 0, context: nil, characters: "\u{F700}", charactersIgnoringModifiers: "\u{F700}",
                                               isARepeat: false, keyCode: 126))
        h.textView.keyDown(with: up)
        #expect(h.textView.string == prompt)
        #expect(h.state.recalled == [prompt])
        let grew = await h.settle { h.state.text == prompt && h.state.height > 50 }
        #expect(grew, "the draft and the height follow: \(h.state.height)")
        #expect(h.textView.selectedRange() == NSRange(location: (prompt as NSString).length, length: 0))

        let esc = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
                                                isARepeat: false, keyCode: 53))
        h.textView.keyDown(with: esc)
        let empty = await h.settle { h.state.text.isEmpty && h.state.height == 22 }
        #expect(empty, "Esc: the empty box again, \(h.state.height)")
    }
}
#endif
