#if os(macOS)
import AppKit
import CoreText
import Foundation
import Testing
@testable import ChatHost
import ZeroKitCore
import ZeroKitMac

/// A piece of a text line is drawn on the line's baseline by offsetting it by its shaped ascent. Text whose glyphs all
/// come from the role's own font has that font's ascent, so laying out and drawing Latin text shapes nothing for it;
/// only text that may fall back to another font (CJK, emoji, symbols) is shaped.
@Suite("ZeroKit text line ascent", .serialized)
@MainActor
struct ZeroKitTextLineAscentTests {
    static let printableASCII = String((0x20...0x7E).map { Character(UnicodeScalar(UInt8($0))) })

    static func lineAscent(_ text: String, font: CTFont) -> Float {
        let attr = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        var ascent: CGFloat = 0
        _ = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attr), &ascent, nil, nil)
        return Float(ascent)
    }

    /// Every printable ASCII character, shaped alone or in one line, has its role font's ascent in every role.
    @Test func printableASCIIHasItsRoleFontAscent() throws {
        let canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: CGSize(width: 200, height: 100)))
        let atlas = canvas.compositor.atlas
        for role in FontRole.allCases {
            for size: CGFloat in [10, 11.5, 13, 15, 22] {
                let font = atlas.font(role: role, sizePt: size)
                let own = try #require(atlas.ownFontAscentPt(Self.printableASCII, role: role, sizePt: size))
                #expect(own == Float(CTFontGetAscent(font)))
                #expect(Self.lineAscent(Self.printableASCII, font: font) == own, "\(role) \(size)")
                for ch in Self.printableASCII where Self.lineAscent(String(ch), font: font) != own {
                    Issue.record("\(role) \(size): \"\(ch)\" is shaped with ascent \(Self.lineAscent(String(ch), font: font)), its font has \(own)")
                }
            }
        }
        // Text beyond ASCII may fall back to another font.
        #expect(atlas.ownFontAscentPt("HH 中文", role: .mono, sizePt: 14) == nil)
    }

    static let latinMessage = """
    Plain words, **bold words**, *italic words*, `inline_code` and [a link](https://example.com/a).

    # A heading with `code`

    1. A numbered item with **bold** text

    > A quote with `code`

    | Column | `Code` |
    |---|---|
    | cell text | **bold** |

    ```swift
    let total = values.reduce(0, +) // a comment
    ```
    """

    /// A chat of Latin text (message styles, a table, a code block, a tool row) laid out, drawn twice and streamed
    /// into shapes no text for its ascent.
    @Test func latinChatShapesNothingForAscents() throws {
        let before = GlyphAtlas.ascentShapings
        let (canvas, controller) = try ZeroKitTextBaselineTests.chat(light: true, items: [
            ["id": "u1", "position": "100", "revision": "1", "kind": "user_message",
             "blocks": [["type": "text", "body": ["text": "Read the notes, then `summarize` them"]]]],
            ["id": "t1", "position": "200", "revision": "1", "kind": "tool_call", "call_id": "call-t1", "name": "Read",
             "tool_kind": "read", "state": "succeeded", "summary": "/Users/example/project/notes.md",
             "display": ["type": "read", "path": "/Users/example/project/notes.md"]],
            ["id": "a1", "position": "300", "revision": "1", "kind": "assistant_message",
             "blocks": [["type": "text", "body": ["text": Self.latinMessage]]]],
            ["id": "tail", "position": "400", "revision": "1", "kind": "assistant_message", "streaming": true,
             "blocks": [["type": "text", "body": ["text": "Streaming"]]]]
        ])
        controller.snapToLatest()
        _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        for s in 2...4 {
            let text = String(repeating: "Streaming batch \(s) with `inline_code` and **bold**. ", count: 3)
            let upsert = try JSONSerialization.data(withJSONObject: [
                "id": "tail", "position": "400", "revision": "\(s)", "kind": "assistant_message", "streaming": true,
                "blocks": [["type": "text", "body": ["text": text]]]
            ] as [String: Any])
            controller.applyPush(.apply(headerJSON: "{}", upserts: [String(decoding: upsert, as: UTF8.self)], removed: []))
            _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        }
        #expect(controller.textSelection.lines.contains { $0.text.contains("Streaming batch 4") })
        #expect(controller.textSelection.lines.contains { $0.text.contains("let total") })
        #expect(GlyphAtlas.ascentShapings - before == 0, "\(GlyphAtlas.ascentShapings - before) texts shaped for their ascent")
    }
}
#endif
