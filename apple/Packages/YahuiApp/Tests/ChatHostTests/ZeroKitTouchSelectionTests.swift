#if os(macOS)
import AppKit
import AppState
import CoreGraphics
import Foundation
import Testing
import ZeroKitCore
import ZeroKitMac
@testable import ChatHost

/// The conversation's text as the touch host's text interaction reads it (`ZeroKitChatController+TextRanges`), on
/// the controller drawn here in the Mac canvas: places by row identity, their order and distances, text and geometry
/// from the lines the frame registered, and the touch selection through content changes.
@MainActor
@Suite("ZeroKit touch selection", .serialized)
struct ZeroKitTouchSelectionTests {
    private static let body = """
    Intro with **bold words** and `code span` here.

    Second paragraph, then 中文的句子也可以选择 at the end.

    - first item
    - second item

    | Name | Value |
    | --- | --- |
    | alpha | one |
    """

    private static func json(_ s: String) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: [s]), as: UTF8.self).dropFirst().dropLast().description
    }

    private static func message(_ id: String, _ position: Int, _ text: String, kind: String = "assistant_message", revision: Int = 1) -> String {
        #"{"id":"\#(id)","position":"\#(position)","revision":"\#(revision)","kind":"\#(kind)","blocks":[{"type":"text","body":{"text":\#(json(text))}}]}"#
    }

    /// A user message, an assistant message with `body`, and `more` short assistant messages after them.
    private func pane(more: Int = 0, size: CGSize = CGSize(width: 390, height: 900), body: String = Self.body) throws -> (ZeroKitChatController, ZeroKitCanvasView) {
        let c = ZeroKitChatController(machineId: "m1", paneId: "p1", model: nil)
        var upserts = [Self.message("u0", 100, "First prompt line", kind: "user_message"), Self.message("a1", 200, body)]
        for i in 0..<more { upserts.append(Self.message("m\(i)", 300 + i * 100, "Message \(i) line 1\n\nMessage \(i) line 2")) }
        c.applyPush(.apply(headerJSON: #"{"info":{"title":"Touch"}}"#, upserts: upserts, removed: []))
        let v = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: size))
        v.controller = c
        c.canvasView = v
        v.layoutSubtreeIfNeeded()
        c.isAutoFollow = false
        c.scroll.snapTo(0)
        try draw(v)
        return (c, v)
    }

    private func draw(_ v: ZeroKitCanvasView) throws { _ = try v.captureHeadlessSnapshot(scaleOverride: 2.0) }

    private func line(_ c: ZeroKitChatController, _ text: String) throws -> SelectableLine {
        try #require(c.textSelection.lines.first { $0.text == text }, "the line \(text)")
    }

    /// The point just right of character boundary `idx` of a drawn line.
    private func point(_ l: SelectableLine, _ idx: Int, atlas: GlyphAtlas) -> CGPoint {
        var remaining = idx
        for run in l.runs {
            let ns = run.text as NSString
            if remaining <= ns.length {
                let w = atlas.measureWidth(text: ns.substring(to: remaining), role: run.role, sizePt: run.sizePt)
                return CGPoint(x: l.rectPt.minX + run.xOffsetPt + run.textInsetPt + w + 0.3, y: l.rectPt.midY)
            }
            remaining -= ns.length
        }
        let w = atlas.measureWidth(text: (l.text as NSString).substring(to: min(idx, (l.text as NSString).length)), role: l.role, sizePt: l.sizePt)
        return CGPoint(x: l.rectPt.minX + w + 0.3, y: l.rectPt.midY)
    }

    private func at(_ l: SelectableLine, _ idx: Int) -> ZeroKitTextLocation {
        ZeroKitTextLocation(row: l.blockID, offset: (l.blockUTF16Start ?? 0) + idx)
    }

    /// What `copy` puts on a pasteboard of this suite's own (nil: it copied nothing).
    private func copied(_ copy: () -> Bool) -> String? {
        YahuiPasteboard.$scoped.withValue("yahui-test-touch-selection") {
            copy() ? NSPasteboard.yahui.string(forType: .string) : nil
        }
    }

    @Test func placesAreOrderedByRowAndMoveAcrossRowsWithOneLineFeed() throws {
        let (c, _) = try pane(more: 3)
        func length(_ row: String) throws -> Int {
            let index = try #require(c.rowIndex(ofRow: row))
            return try #require(c.selectableText(atRow: index)).length
        }
        let u0 = try length("u0"), a1 = try length("a1")
        #expect(c.textStart == ZeroKitTextLocation(row: "u0", offset: 0))
        #expect(c.textEnd == ZeroKitTextLocation(row: "m2", offset: try length("m2")))

        let start = try #require(c.textStart)
        let endOfU0 = ZeroKitTextLocation(row: "u0", offset: u0)
        let startOfA1 = ZeroKitTextLocation(row: "a1", offset: 0)
        #expect(c.textLocation(start, movedBy: u0) == endOfU0)
        #expect(c.textLocation(start, movedBy: u0 + 1) == startOfA1)
        #expect(c.textLocation(startOfA1, movedBy: -1) == endOfU0)
        #expect(c.textLocation(startOfA1, movedBy: a1 + 1 + 2) == ZeroKitTextLocation(row: "m0", offset: 2))
        #expect(c.textLocation(start, movedBy: -1) == nil)
        #expect(c.textLocation(try #require(c.textEnd), movedBy: 1) == nil)
        #expect(c.textDistance(from: start, to: startOfA1) == u0 + 1)
        #expect(c.textDistance(from: ZeroKitTextLocation(row: "m0", offset: 2), to: endOfU0) == -(1 + a1 + 1 + 2))
        #expect(c.compareText(endOfU0, startOfA1) == .orderedAscending)
        #expect(c.compareText(ZeroKitTextLocation(row: "m1", offset: 0), ZeroKitTextLocation(row: "a1", offset: 9)) == .orderedDescending)
        #expect(c.compareText(startOfA1, startOfA1) == .orderedSame)

        // The document's text has as many units as the distance counts, a line feed between rows.
        let from = ZeroKitTextLocation(row: "u0", offset: u0 - 4), to = ZeroKitTextLocation(row: "m0", offset: 7)
        let text = c.documentText(from: from, to: to)
        #expect((text as NSString).length == c.textDistance(from: from, to: to))
        #expect(text.hasPrefix("line\n") && text.hasSuffix("\nMessage"))
        #expect(c.documentText(from: to, to: from) == text)
    }

    @Test func rangeTextAndCopyEqualTheMacSelectionOfTheSameRange() throws {
        let (c, v) = try pane()
        let atlas = v.compositor.atlas
        // Every drawn line belongs to the row it was drawn in.
        for l in c.textSelection.lines { #expect(c.rowIndex(ofLine: l) == l.blockIndex, "\(l.text)") }
        let intro = try line(c, "Intro with bold words and code span here.")
        let cjk = try #require(c.textSelection.lines.first { $0.text.contains("中文") })
        let pairs: [(SelectableLine, Int, SelectableLine, Int)] = [
            (intro, 12, intro, 29),
            (intro, 40, cjk, (cjk.text as NSString).range(of: "中文").location + 2),
            (try line(c, "first item"), 2, try line(c, "alpha"), 3),
            (try line(c, "First prompt line"), 6, intro, 5),
        ]
        for (la, ia, lb, ib) in pairs {
            // The Mac's pointer selects the range: what it copies, plain and as Markdown.
            #expect(c.handlePointerDown(pointPt: point(la, ia, atlas: atlas), clickCount: 1, modifiers: []))
            c.handlePointerDrag(pointPt: point(lb, ib, atlas: atlas))
            c.handlePointerUp(pointPt: point(lb, ib, atlas: atlas))
            try draw(v)
            let anchor = try #require(c.textSelection.anchor), head = try #require(c.textSelection.head)
            let macPlain = try #require(copied { c.copySelectionAsPlainText() })
            let macMarkdown = try #require(copied { c.copyReadOnlySelection() })
            let macRects = c.textSelection.selectionRects(atlas: atlas)
            c.textSelection.clear()

            // The same range by touch.
            let from = at(la, ia), to = at(lb, ib)
            #expect(c.rowIndex(ofRow: from.row) == anchor.blockIndex && from.offset == anchor.utf16Offset)
            #expect(c.rowIndex(ofRow: to.row) == head.blockIndex && to.offset == head.utf16Offset)
            c.setTouchSelection(from: from, to: to)
            #expect(c.documentText(from: from, to: to) == macPlain)
            #expect(copied { c.copySelectionAsPlainText() } == macPlain)
            #expect(copied { c.copyReadOnlySelection() } == macMarkdown)
            try draw(v)
            #expect(c.textSelection.selectionRects(atlas: atlas) == macRects, "the canvas highlights the same rects")
            #expect(c.textRects(from: from, to: to).map(\.rect) == macRects, "the system is given the highlighted rects")
            c.clearTouchSelection()
        }
    }

    @Test func pointsLandOnTheDrawnCharactersAndRectsMarkTheEnds() throws {
        let (c, v) = try pane()
        let atlas = v.compositor.atlas
        let intro = try line(c, "Intro with bold words and code span here.")
        let item = try line(c, "second item")
        for (l, i) in [(intro, 0), (intro, 7), (intro, 13), (intro, 28), (intro, 40), (item, 3)] {
            #expect(c.textLocation(atViewPoint: point(l, i, atlas: atlas)) == at(l, i), "\(l.text) at \(i)")
        }
        // Left of a line gives its start, right of it its end (the Mac's press on blank space).
        #expect(c.textLocation(atViewPoint: CGPoint(x: intro.rectPt.minX - 30, y: intro.rectPt.midY)) == at(intro, 0))
        #expect(c.textLocation(atViewPoint: CGPoint(x: intro.rectPt.maxX + 30, y: intro.rectPt.midY))
                == at(intro, (intro.text as NSString).length))

        // A range over three lines: one rect per line, the first holds the start, the last the end, each edge where
        // the characters are drawn.
        let rects = c.textRects(from: at(intro, 6), to: at(item, 3))
        #expect(rects.count >= 3)
        #expect(rects.first?.containsStart == true && rects.dropFirst().allSatisfy { !$0.containsStart })
        #expect(rects.last?.containsEnd == true && rects.dropLast().allSatisfy { !$0.containsEnd })
        let first = try #require(rects.first).rect, last = try #require(rects.last).rect
        #expect(abs(first.minX - (point(intro, 6, atlas: atlas).x - 0.3)) < 0.5)
        #expect(abs(first.minY - intro.rectPt.minY) < 0.01 && abs(first.height - intro.rectPt.height) < 0.01)
        #expect(abs(last.maxX - (point(item, 3, atlas: atlas).x - 0.3)) < 0.5)
        #expect(abs(last.minY - item.rectPt.minY) < 0.01)
        let caret = try #require(c.caretRect(at: at(intro, 7)))
        #expect(abs(caret.midX - (point(intro, 7, atlas: atlas).x - 0.3)) < 0.5)
    }

    /// A wide code block scrolled sideways: a point lands on the character drawn under it, a range's rects are where
    /// its characters are drawn, and what is scrolled out of the block has none.
    @Test func aWideCodeBlockScrolledSidewaysKeepsPlacesAndRectsOnItsCharacters() throws {
        let code = "widecode column1 column2 column3 column4 column5 column6 column7 column8 column9 column10 column11 end"
        let (c, v) = try pane(body: "Before the code.\n\n```text\n\(code)\n```\n\nAfter the code.")
        let atlas = v.compositor.atlas
        let zone = try #require(c.horizontalZones.first, "the block scrolls sideways")
        let before = try line(c, code)
        let column2 = at(before, 17), column2End = at(before, 24)
        let rect0 = try #require(c.textRects(from: column2, to: column2End).first).rect
        let p = point(before, 20, atlas: atlas)
        #expect(c.textLocation(atViewPoint: p) == at(before, 20))

        c.setExternalZoneOffset(zone.id, x: 40)
        try draw(v)
        let after = try line(c, code)
        #expect(abs(after.rectPt.minX - (before.rectPt.minX - 40)) < 0.01, "the line is where it is drawn")
        let rect1 = try #require(c.textRects(from: column2, to: column2End).first).rect
        #expect(abs(rect1.minX - (rect0.minX - 40)) < 0.5 && abs(rect1.width - rect0.width) < 0.5, "the rect moved with the code: \(rect0) -> \(rect1)")
        let landed = try #require(c.textLocation(atViewPoint: p))
        #expect(landed.offset > 20, "the same point is further on in the line: \(landed)")
        // "widecode" is scrolled out of the block's left edge: nothing of it shows.
        #expect(c.textRects(from: at(after, 0), to: at(after, 4)).isEmpty, "no rect outside the block")
        #expect(c.clipSelectionRect(rect1) == rect1)
    }

    @Test func theSelectionStaysOnItsCharactersThroughRowsAboveAndOutsideTheDrawnWindow() throws {
        let (c, v) = try pane(more: 40)
        let m = try line(c, "Message 1 line 1")
        let from = at(m, 8), to = at(m, 14)
        c.setTouchSelection(from: from, to: to)
        try draw(v)
        let index = try #require(c.rowIndex(ofRow: "m1"))
        #expect(c.textSelection.anchor == TextSelectionAnchor(blockIndex: index, utf16Offset: from.offset))
        #expect(copied { c.copySelectionAsPlainText() } == "1 line")
        #expect(!c.textRects(from: from, to: to).isEmpty)

        // Ten earlier messages arrive above: the rows' indices move, the selection stays on "1 line".
        let earlier = (0..<10).map { Self.message("e\($0)", 10 + $0, "Earlier \($0)") }
        c.applyPush(.apply(headerJSON: #"{"info":{"title":"Touch"}}"#, upserts: earlier, removed: []))
        try draw(v)
        let moved = try #require(c.rowIndex(ofRow: "m1"))
        #expect(moved >= index + 10)
        #expect(c.touchSelection?.start == from && c.touchSelection?.end == to)
        #expect(c.textSelection.anchor == TextSelectionAnchor(blockIndex: moved, utf16Offset: from.offset))
        #expect(copied { c.copySelectionAsPlainText() } == "1 line")

        // Scrolled far away, the row is not drawn: no geometry, the selection and its copy stay.
        c.scroll.snapTo(c.scroll.maxOffset)
        try draw(v)
        #expect(!c.textSelection.lines.contains { $0.blockID == "m1" })
        #expect(c.textRects(from: from, to: to).isEmpty && c.caretRect(at: from) == nil)
        #expect(c.touchSelection != nil)
        #expect(copied { c.copyReadOnlySelection() } == "1 line")

        // Back: drawn where the row is now, the canvas highlighting the same rects.
        c.scroll.snapTo(0)
        try draw(v)
        let back = try line(c, "Message 1 line 1")
        let rects = c.textRects(from: from, to: to).map(\.rect)
        #expect(rects.count == 1 && abs((rects.first?.minY ?? 0) - back.rectPt.minY) < 0.01)
        #expect(c.textSelection.selectionRects(atlas: v.compositor.atlas) == rects)
    }

    @Test func aChangedRowKeepsTheSelectionWhileItsTextIsThereAndClearsItOtherwise() throws {
        let (c, v) = try pane(more: 3)
        let m = try line(c, "Message 2 line 1")
        c.setTouchSelection(from: at(m, 0), to: at(m, 9))
        let generation = c.touchSelectionGeneration
        try draw(v)

        // The message grows after the selection (streaming): kept.
        c.applyPush(.apply(headerJSON: #"{"info":{"title":"Touch"}}"#,
                           upserts: [Self.message("m2", 500, "Message 2 line 1\n\nMessage 2 line 2 and a third sentence.", revision: 2)], removed: []))
        try draw(v)
        #expect(c.touchSelection?.text == "Message 2")
        #expect(c.touchSelectionGeneration == generation)
        #expect(c.textSelection.hasSelection)

        // The selected characters change: cleared, and the host sees a change it did not make.
        c.applyPush(.apply(headerJSON: #"{"info":{"title":"Touch"}}"#,
                           upserts: [Self.message("m2", 500, "Changed 2 line 1\n\nMessage 2 line 2", revision: 3)], removed: []))
        try draw(v)
        #expect(c.touchSelection == nil)
        #expect(!c.textSelection.hasSelection)
        #expect(c.touchSelectionGeneration != generation)

        // A selected row that goes: cleared.
        let other = try line(c, "Message 0 line 1")
        c.setTouchSelection(from: at(other, 0), to: at(other, 7))
        try draw(v)
        c.applyPush(.apply(headerJSON: #"{"info":{"title":"Touch"}}"#, upserts: [], removed: ["m0"]))
        try draw(v)
        #expect(c.touchSelection == nil && !c.textSelection.hasSelection)
    }
}
#endif
