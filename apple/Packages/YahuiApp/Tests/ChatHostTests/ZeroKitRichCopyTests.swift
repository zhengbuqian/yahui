#if os(macOS)
import AppKit
import AppState
import Foundation
import Testing
@testable import ChatHost
import ZeroKitCore

/// Copy puts the copied Markdown as HTML beside the text (`ZeroKitRichCopy`): editors that keep formatting get
/// headings, lists, code and links; plain targets get the text as before; Copy as Plain Text stays plain.
@Suite("ZeroKit rich copy", .serialized)
@MainActor
struct ZeroKitRichCopyTests {
    static let markdown = "## Steps\n\n1. Build the **app**\n2. Run `make test`\n   - then *look*\n\n```swift\nlet a = 1 < 2\n```\n\nSee [the docs](https://example.com/docs)."

    @Test func theHTMLKeepsTheFormOfEachBlock() {
        let html = ZeroKitRichCopy.html(fromMarkdown: Self.markdown)
        #expect(html == #"<meta charset="utf-8"><h2>Steps</h2><ol><li>Build the <strong>app</strong></li><li>Run <code>make test</code></li><ul><li>then <em>look</em></li></ul></ol>"#
                + #"<pre><code class="language-swift">let a = 1 &lt; 2</code></pre><p>See <a href="https://example.com/docs">the docs</a>.</p>"#)
    }

    @Test func tablesQuotesRulesAndSourcesOfMathAndDiagrams() {
        let html = ZeroKitRichCopy.html(fromMarkdown: "| a | b |\n|:--|--:|\n| 1 | **2** |\n\n> said\n\n---\n\n$$\nx^2\n$$\n\n```mermaid\ngraph TD\n```\n\n- [x] done")
        #expect(html.contains(#"<table><thead><tr><th>a</th><th style="text-align:right">b</th></tr></thead><tbody><tr><td>1</td><td style="text-align:right"><strong>2</strong></td></tr></tbody></table>"#), "\(html)")
        #expect(html.contains("<blockquote><p>said</p></blockquote><hr>"), "\(html)")
        #expect(html.contains(#"<pre><code class="language-math">x^2</code></pre>"#), "\(html)")
        #expect(html.contains(#"<pre><code class="language-mermaid">graph TD</code></pre>"#), "\(html)")
        #expect(html.hasSuffix("<ul><li>☑ done</li></ul>"), "\(html)")
    }

    static let answer = (
        "a1",
        ###"{"id":"a1","position":"1","revision":"2","turn_id":"t1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"## Steps\n\n1. Build the **app**\n2. Run `make test`\n\n```swift\nlet a = 1\n```\n\nSee [the docs](https://example.com/docs)."}}]}"###
    )

    /// The pasteboard's items after `copy`: the types in order and their strings.
    private func copied(_ copy: () -> Void) -> (types: [NSPasteboard.PasteboardType], text: String?, html: String?) {
        let name = "local.yahui.test.zerokit-rich-copy.\(ProcessInfo.processInfo.processIdentifier)"
        defer { NSPasteboard(name: NSPasteboard.Name(name)).releaseGlobally() }
        return YahuiPasteboard.$scoped.withValue(name) {
            let board = NSPasteboard(name: NSPasteboard.Name(name))
            board.clearContents()
            copy()
            return (board.types ?? [], board.string(forType: .string), board.string(forType: .html))
        }
    }

    @Test func aSelectionAcrossHeadingListCodeAndLinkIsCopiedWithItsHTML() throws {
        let f = try ZeroKitLinkMenuTests.Fixture(items: [Self.answer])
        f.controller.textSelection.anchor = TextSelectionAnchor(blockIndex: 0, utf16Offset: 0)
        f.controller.textSelection.head = TextSelectionAnchor(blockIndex: 0, utf16Offset: 999)
        #expect(f.controller.textSelection.hasSelection)

        let rich = copied { #expect(f.controller.copyReadOnlySelection()) }
        #expect(rich.types.first == .string, "plain targets read the text first")
        #expect(rich.types.contains(.html))
        let text = try #require(rich.text)
        #expect(text.contains("## Steps") && text.contains("```swift") && text.contains("[the docs](https://example.com/docs)"), "\(text)")
        let html = try #require(rich.html)
        #expect(html.contains("<h2>Steps</h2>"), "\(html)")
        #expect(html.contains("<ol><li>Build the <strong>app</strong></li><li>Run <code>make test</code></li></ol>"), "\(html)")
        #expect(html.contains(#"<pre><code class="language-swift">let a = 1</code></pre>"#), "\(html)")
        #expect(html.contains(#"<a href="https://example.com/docs">the docs</a>"#), "\(html)")
        #expect(html == ZeroKitRichCopy.html(fromMarkdown: text), "the HTML holds what the text holds")

        // Copy of a new selection with Markdown off: the text is plain, the HTML the same.
        f.model.preferences.copyMarkdown = false
        f.controller.textSelectionDidChange()
        let plainPref = copied { #expect(f.controller.copyReadOnlySelection()) }
        #expect(plainPref.text?.contains("## ") == false && plainPref.text?.contains("Steps") == true)
        #expect(plainPref.html == html)

        // Copy as Plain Text: the text only.
        let plain = copied { #expect(f.controller.copySelectionAsPlainText()) }
        #expect(plain.html == nil && !plain.types.contains(.html) && plain.types.first == .string)
    }

    @Test func copyMessageCarriesTheHTMLAndItsPlainTextItemDoesNot() throws {
        let f = try ZeroKitLinkMenuTests.Fixture(items: [Self.answer])
        let msg = try #require(f.hits.first { $0.id == "msg:a1" })
        let menu = try #require(f.controller.contextMenu(at: CGPoint(x: msg.rectPt.minX + 2, y: msg.rectPt.minY + 2), hit: msg, defaultMenu: nil))
        func run(_ title: String) {
            guard let item = menu.items.first(where: { $0.title == title }), let action = item.action else {
                Issue.record("no \(title): \(menu.items.map(\.title))"); return
            }
            NSApplication.shared.sendAction(action, to: item.target, from: item)
        }
        let rich = copied { run("Copy") }
        #expect(rich.text?.hasPrefix("## Steps") == true)
        #expect(rich.html?.contains("<h2>Steps</h2>") == true)
        let plain = copied { run("Copy Message as Plain Text") }
        #expect(plain.html == nil && plain.text?.contains("## ") == false)
    }

    /// An answer whose text is `markdown`, as a timeline item.
    private static func answer(_ markdown: String) throws -> (String, String) {
        let item: [String: Any] = ["id": "a1", "position": "1", "revision": "2", "turn_id": "t1", "kind": "assistant_message",
                                   "blocks": [["type": "text", "body": ["text": markdown]]]]
        return ("a1", try #require(String(data: JSONSerialization.data(withJSONObject: item), encoding: .utf8)))
    }

    /// Copy as Markdown of the answer `markdown` selected from the first `from` in its selectable text through the
    /// end of the first `through` after that.
    private func markdownCopy(_ markdown: String, from: String, through: String) throws -> String {
        let f = try ZeroKitLinkMenuTests.Fixture(items: [try Self.answer(markdown)])
        let text = try #require(f.controller.rowSelectionText(at: 0)).text as NSString
        let start = text.range(of: from)
        try #require(start.location != NSNotFound, "\(from) in \(text)")
        let end = text.range(of: through, range: NSRange(location: start.location, length: text.length - start.location))
        try #require(end.location != NSNotFound, "\(through) in \(text)")
        f.controller.textSelection.anchor = TextSelectionAnchor(blockIndex: 0, utf16Offset: start.location)
        f.controller.textSelection.head = TextSelectionAnchor(blockIndex: 0, utf16Offset: NSMaxRange(end))
        return try #require(copied { #expect(f.controller.copySelection(markdown: true)) }.text)
    }

    static let shapes = "Pick a **teal** shape:\n\n- circle\n- square\n\nThen draw it."

    @Test func listItemsSelectedAloneGetTheirMarkdownBullet() throws {
        #expect(try markdownCopy(Self.shapes, from: "circle", through: "square") == "- circle\n- square")
    }

    @Test func aSelectionEndingAtTheListsEndGivesBulletsAndMarks() throws {
        #expect(try markdownCopy(Self.shapes, from: "teal", through: "square") == "**teal** shape:\n\n- circle\n- square")
    }

    @Test func aSelectionRunningPastTheListGivesBullets() throws {
        #expect(try markdownCopy(Self.shapes, from: "teal", through: "Then") == "**teal** shape:\n\n- circle\n- square\n\nThen")
    }

    @Test func anItemTheSelectionStartsInsideKeepsItsMarker() throws {
        #expect(try markdownCopy(Self.shapes, from: "rcle", through: "square") == "- rcle\n- square")
        // Inside one item the part is a word, not an item.
        #expect(try markdownCopy(Self.shapes, from: "squ", through: "squ") == "squ")
    }

    @Test func anOrderedListFromItsSecondItemKeepsTheNumbers() throws {
        let list = "1. one\n2. two\n3. three"
        #expect(try markdownCopy(list, from: "two", through: "three") == "2. two\n3. three")
        #expect(try markdownCopy(list, from: "wo", through: "three") == "2. wo\n3. three")
    }

    @Test func nestedItemsStayNestedUnderTheirParent() throws {
        let list = "1. top\n   - inner\n   - [x] done\n2. next\n\nAfter"
        #expect(try markdownCopy(list, from: "op", through: "next") == "1. op\n   - inner\n   - [x] done\n2. next")
        #expect(try markdownCopy("- a\n  - b\n\nAfter", from: "a", through: "b") == "- a\n  - b")
    }

    @Test func headingsQuotesAndCodeTheSelectionReachesPastKeepTheirForm() throws {
        let doc = "## Plan\n\n> keep it short\n\n```sh\nmake app\nmake test\n```\n\nDone."
        #expect(try markdownCopy(doc, from: "lan", through: "keep") == "## lan\n\n> keep")
        #expect(try markdownCopy(doc, from: "short", through: "make app") == "> short\n\n```sh\nmake app\n```")
        #expect(try markdownCopy(doc, from: "test", through: "Done") == "```sh\ntest\n```\n\nDone")
        // Inside one block: its text only.
        #expect(try markdownCopy(doc, from: "la", through: "la") == "la")
        #expect(try markdownCopy(doc, from: "app", through: "make") == "app\nmake")
    }

    @Test func aSelectionGoingOnIntoAnotherRowKeepsTheFormOfItsEdgeBlock() {
        let list = ZeroKitMarkdown.SelectionText(blocks: ZeroKitMarkdown.parse("- circle\n- square"))
        #expect(list.markdown(in: NSRange(location: 0, length: 3), beyondText: true) == "- cir")
        #expect(list.markdown(in: NSRange(location: 0, length: 3), beyondText: false) == "cir")
    }
}
#endif
