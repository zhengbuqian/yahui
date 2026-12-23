#if os(macOS)
import AppKit
import AppState
import CoreGraphics
import DesignSystem
import Foundation
import Testing
@testable import ChatHost
import ZeroKitCore
import ZeroKitMac

/// A line of text drawn from several pieces (plain, bold, italic, a code chip, a link, a list marker, the cells of a
/// table row, a tool row's path) has one baseline, whatever script each piece holds: a piece with CJK text
/// sits where the same piece in Latin text sits. Measured on the drawn `H` glyphs, at 2×. (The viewer's rendered
/// Markdown draws each line as one piece.)
@Suite("ZeroKit text baseline", .serialized)
@MainActor
struct ZeroKitTextBaselineTests {
    /// The glyph `H` of one font: its size in pixels and how far its bottom is drawn from the baseline.
    struct GlyphShape: Hashable {
        let character: Character
        let widthPx: Float
        let heightPx: Float
        let bottomToBaselinePx: Float
    }

    static func shape(_ character: Character, role: FontRole, sizePt: CGFloat, atlas: GlyphAtlas) -> GlyphShape? {
        guard let e = atlas.shapeLine(text: String(character), role: role, sizePt: sizePt, scale: 2).glyphs.first?.entry else { return nil }
        return GlyphShape(character: character, widthPx: (e.widthPt * 2).rounded(), heightPx: (e.heightPt * 2).rounded(),
                          bottomToBaselinePx: floorf(e.bearingYPt * 2 + 0.502))
    }

    /// The baselines (in pixels) of the glyphs drawn inside `bandPt` that are one of `shapes`, per character.
    static func baselines(_ layerGlyphs: [[[GlyphInstanceGPU]]], in bandPt: CGRect, shapes: Set<GlyphShape>) -> [Character: [Float]] {
        let band = CGRect(x: bandPt.minX * 2, y: bandPt.minY * 2, width: bandPt.width * 2, height: bandPt.height * 2)
        var out: [Character: [Float]] = [:]
        for g in layerGlyphs.joined().joined()
        where band.contains(CGPoint(x: CGFloat(g.rect.x + g.rect.z / 2), y: CGFloat(g.rect.y + g.rect.w / 2))) {
            if let s = shapes.first(where: { $0.widthPx == g.rect.z && $0.heightPx == g.rect.w }) {
                out[s.character, default: []].append(g.rect.y + g.rect.w + s.bottomToBaselinePx)
            }
        }
        return out
    }

    static func spread(_ values: [Float]) -> Float { (values.max() ?? 0) - (values.min() ?? 0) }

    // MARK: - Chat messages

    static let message = """
    中文 HHHH **HHHH** `HHHH` [HHHH](https://example.com/a) *HHHH*

    HHHH **粗体 HHHH** `代码 HHHH` [链接 HHHH](https://example.com/b) *斜体 HHHH*

    **中文HHHH** HHHH `HHHH中文` 说明

    # 标题 HHHH `HHHH` 中文

    ## 二级 HHHH `代码 HHHH`

    ### 三级 HHHH **粗体HHHH**

    1. 列表 HHHH `HHHH` **粗体HHHH**

    > 引用 HHHH **HHHH** `代码HHHH`

    | 列 HHHH | `HHHH` |
    |---|---|
    | 中文 HHHH **HHHH** | `代码HHHH` HHHH |
    """

    static let userText = "用户 HHHH `HHHH` **粗体 HHHH** HHHH"

    static func chat(light: Bool, items: [[String: Any]]) throws -> (ZeroKitCanvasView, ZeroKitChatController) {
        let controller = ZeroKitChatController(machineId: "m1", paneId: "p1", model: nil)
        controller.theme = Theme.system(for: light ? .light : .dark)
        let upserts = try items.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
        controller.applyPush(.apply(headerJSON: #"{"info":{"title":"Baseline"}}"#, upserts: upserts, removed: []))
        let canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: CGSize(width: 820, height: 1100)))
        canvas.isLightMode = light
        canvas.controller = controller
        controller.canvasView = canvas
        canvas.layoutSubtreeIfNeeded()
        _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        for t in 0..<60 { _ = controller.step(dt: 1.0 / 60.0, viewportPt: canvas.bounds.size, now: 10 + Double(t) / 60) }
        controller.isAutoFollow = false
        controller.scroll.snapTo(0)
        return (canvas, controller)
    }

    /// Every line of a message (a paragraph, a heading, a list item with its marker, a quote, a table row, a user
    /// bubble) holding CJK and Latin pieces in plain, bold, italic, code and link styles: all its `H`s on one baseline.
    @Test(arguments: [true, false])
    func messageLinesHaveOneBaseline(light: Bool) throws {
        let mode = light ? "light" : "dark"
        let (canvas, controller) = try Self.chat(light: light, items: [
            ["id": "u1", "position": "100", "revision": "1", "kind": "user_message",
             "blocks": [["type": "text", "body": ["text": Self.userText]]]],
            ["id": "a1", "position": "200", "revision": "1", "kind": "assistant_message",
             "blocks": [["type": "text", "body": ["text": Self.message]]]]
        ])
        let snap = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        let atlas = canvas.compositor.atlas
        ZeroKitMarkdownSourceTests.saveShot(snap.image, name: "baseline-chat-\(mode)", crop: nil)

        let lines = controller.textSelection.lines.filter { $0.text.contains("H") }
        // The lines drawn at one y: a line of a block, or the cells of one table row.
        let rows = Dictionary(grouping: lines) { Int(($0.rectPt.minY * 2).rounded()) }
        #expect(rows.count == 11, "\(rows.count) lines with H drawn")
        for (_, row) in rows.sorted(by: { $0.key < $1.key }) {
            let text = row.sorted { $0.rectPt.minX < $1.rectPt.minX }.map(\.text).joined(separator: " | ")
            let band = row.dropFirst().reduce(row[0].rectPt) { $0.union($1.rectPt) }
            var shapes = Set(row.flatMap(\.runs).compactMap { Self.shape("H", role: $0.role, sizePt: $0.sizePt, atlas: atlas) })
            let isListItem = text.hasPrefix("列表")
            if isListItem, let one = Self.shape("1", role: .semibold, sizePt: row[0].sizePt, atlas: atlas) { shapes.insert(one) }
            // The marker stands left of the text.
            let found = Self.baselines(snap.scene.layerGlyphs, in: isListItem ? band.insetBy(dx: -24, dy: 0) : band, shapes: shapes)
            let hs = found["H", default: []]
            let all = hs + found["1", default: []]
            // Each piece's baselines, for the report.
            let pieces = row.flatMap { line in line.runs.map { run in
                let x0 = line.rectPt.minX + run.xOffsetPt
                let piece = CGRect(x: x0, y: band.minY, width: run.widthPt, height: band.height)
                let b = Self.baselines(snap.scene.layerGlyphs, in: piece, shapes: shapes)["H", default: []]
                return "\(run.text.trimmingCharacters(in: .whitespaces))[\(run.role)]=\(Set(b).sorted())"
            } }.joined(separator: " ")
            let marker = found["1"].map { " marker=\($0)" } ?? ""
            ZeroKitMarkdownSourceTests.saveShot(snap.image, name: "baseline-chat-\(mode)-\(Int(band.minY))",
                                                crop: band.insetBy(dx: isListItem ? -28 : -6, dy: -4))
            print("baseline \(mode) \(text): \(pieces)\(marker)")
            #expect(hs.count == text.filter { $0 == "H" }.count, "\(text): \(hs.count) H found")
            if isListItem { #expect(found["1"]?.count == 1, "\(text): the marker found") }
            #expect(Self.spread(all) < 0.5, "\(text): baselines from \(all.min() ?? 0) to \(all.max() ?? 0) px")
        }
    }

    // MARK: - Tool rows

    /// A tool row's path sits on the same baseline whether or not it holds CJK.
    @Test func toolRowPathKeepsItsBaselineWithCJK() throws {
        func tool(_ id: String, _ pos: String, _ path: String) -> [String: Any] {
            ["id": id, "position": pos, "revision": "1", "kind": "tool_call", "call_id": "call-\(id)", "name": "HH",
             "tool_kind": "read", "state": "succeeded", "summary": path, "display": ["type": "read", "path": path]]
        }
        let latin = "/Users/example/project/HHHH/HHHH.md"
        let cjk = "/Users/example/project/文档/HHHH/HHHH.md"
        let (canvas, controller) = try Self.chat(light: true, items: [
            ["id": "u1", "position": "100", "revision": "1", "kind": "user_message",
             "blocks": [["type": "text", "body": ["text": "Read the notes"]]]],
            tool("t1", "200", latin),
            ["id": "a1", "position": "250", "revision": "1", "kind": "assistant_message",
             "blocks": [["type": "text", "body": ["text": "One more"]]]],
            tool("t2", "300", cjk)
        ])
        let snap = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        ZeroKitMarkdownSourceTests.saveShot(snap.image, name: "baseline-tool-rows", crop: nil)
        let atlas = canvas.compositor.atlas
        let pathH = try #require(Self.shape("H", role: .mono, sizePt: 11.5, atlas: atlas))
        let nameH = try #require(Self.shape("H", role: .medium, sizePt: 12.5, atlas: atlas))
        // Each row's name `HH` gives the row; its path's `H`s are the mono ones beside it.
        let all = canvas.bounds
        let names = Set(Self.baselines(snap.scene.layerGlyphs, in: all, shapes: [nameH])["H", default: []]).sorted()
        let paths = Self.baselines(snap.scene.layerGlyphs, in: all, shapes: [pathH])["H", default: []]
        #expect(names.count == 2, "tool names on \(names) px; lines \(controller.textSelection.lines.map(\.text))")
        var offsets: [Float] = []
        for name in names {
            let hs = paths.filter { abs($0 - name) < 12 }
            print("baseline tool row: name \(name) px, path \(Set(hs).sorted()) px")
            #expect(hs.count == 8, "row at \(name) px: \(hs.count) H found")
            #expect(Self.spread(hs) < 0.5, "row at \(name) px: path baselines from \(hs.min() ?? 0) to \(hs.max() ?? 0) px")
            offsets.append((hs.first ?? 0) - name)
        }
        if offsets.count == 2 {
            #expect(abs(offsets[0] - offsets[1]) < 0.5,
                    "the path's baseline \(offsets[0]) px from the name's in Latin, \(offsets[1]) px with CJK")
        }
    }
}
#endif
