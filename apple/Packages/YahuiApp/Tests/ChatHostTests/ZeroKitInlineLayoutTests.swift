#if os(macOS)
import AppKit
import CoreGraphics
import DesignSystem
import Foundation
import SwiftUI
import Testing
@testable import ChatHost
import ZeroKitCore
import ZeroKitMac

/// Inline layout of markdown text: lines with formulas, code chips, list markers and line breaking around
/// CJK punctuation, checked on the geometry the canvas draws.
@Suite("ZeroKit inline layout", .serialized)
@MainActor
struct ZeroKitInlineLayoutTests {
    typealias Piece = ZeroKitChatController.DrawnInlinePiece

    static let fixture = #"""
    **分组规则：**

    - 第一步（`prepare_index`）：把每个分片的索引先建好。
      - 普通的一行，带有 `plain_chip` 代码。
      - 分片 $n$ 带有 `math_chip` 代码。
      - 下标 $x_1$ 带有 `sub_chip` 代码。
      - 不等 $a' \neq a$ 带有 `neq_chip` 代码。
      - 集合 $S = \{c_1, \dots, c_k\}$ 带有 `set_chip` 代码。
    - 旧方案中的各种例外（`hasCustomSortKey` 时直接跳过、`DropStale` 设置不同时把请求拆开、跨分区时再拆一次）都不再需要——统一改成看 Reader 真正读到的 block 列表：比如两路 `DropStale` 一个为 `true` 一个为 `false`，在甲节点上因为其中一路为空而不合并，在乙节点上列表完全相同，于是照常合并；
      - 集合 $S = \{c_1, \dots, c_k\}$ 在分片 $n$ 上提交一个读取任务，调用 `merge_rows(block[j])`（只占用读取线程，不占用写入线程）。
      - 若任意一路启用 `fast_path=true`（例如第二轮），`merge_rows` 打开 `use_cache=true`，可以直接复用上一轮写入的缓存，不必再算一遍。
      - 无需等待其他分片 $a' \neq a$，立即把 `counter[a]` 置为 $n$：当前线程通过 `RunNext`（类型匹配时）继续执行 $x_1$ 上的 `ScanWithMask`，其余的推入 `TaskQueue` 等待队列。
    """#

    /// Characters a line may not start with, and characters a line may not end with.
    static let noLineStart = Set("、。，．：；！？）］｝〕〉》」』】〗〙〛〞〟’”…‥・ー々ゝゞヽヾ,.;:!?)]}%")
    static let noLineEnd = Set("（［｛〔〈《「『【〖〘〚〝‘“([{")

    private func makeCanvas(width: CGFloat, light: Bool, text: String = Self.fixture, height: CGFloat = 1800) throws -> (ZeroKitCanvasView, ZeroKitChatController) {
        let controller = ZeroKitChatController(machineId: "m1", paneId: "p1", model: nil)
        controller.theme = Theme.system(for: light ? .light : .dark)
        let item: [String: Any] = [
            "id": "a1", "position": "100", "revision": "1", "kind": "assistant_message",
            "blocks": [["type": "text", "body": ["text": text]]]
        ]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: item), as: UTF8.self)
        controller.applyPush(.apply(headerJSON: #"{"info":{"title":"Inline"}}"#, upserts: [json], removed: []))
        let canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: CGSize(width: width, height: height)))
        canvas.isLightMode = light
        canvas.controller = controller
        controller.canvasView = canvas
        canvas.layoutSubtreeIfNeeded()
        controller.isAutoFollow = false
        controller.scroll.snapTo(0)
        controller.drawnInlinePieces = []
        return (canvas, controller)
    }

    /// Draws until every formula is drawn from its rendered image.
    private func settledFrame(_ canvas: ZeroKitCanvasView, _ controller: ZeroKitChatController) async throws -> (image: CGImage, column: CGRect, pieces: [Piece]) {
        for _ in 0..<300 {
            let snap = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
            let pieces = controller.drawnInlinePieces ?? []
            let formulas = pieces.filter { $0.kind == .math }
            if !formulas.isEmpty, formulas.allSatisfy({ $0.image != nil }),
               let column = snap.scene.hitRegions.first(where: { $0.id == "msg:a1" })?.rectPt {
                return (snap.image, column, pieces)
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        Issue.record("The formulas were not rendered in time")
        throw CancellationError()
    }

    private func linesByOrdinal(_ pieces: [Piece]) -> [Int: [Piece]] {
        Dictionary(grouping: pieces.filter { $0.kind != .marker }, by: \.line).mapValues { $0.sorted { $0.rectPt.minX < $1.rectPt.minX } }
    }

    private func line(containing text: String, in lines: [Int: [Piece]]) -> (ordinal: Int, pieces: [Piece])? {
        lines.first { $0.value.contains { $0.text.contains(text) } }.map { ($0.key, $0.value) }
    }

    /// Pixel boxes of the formula images already scanned.
    private static var inkPixelBoxes: [ObjectIdentifier: CGRect] = [:]

    /// The box of the visible pixels of a drawn formula, in points.
    private func inkRect(of piece: Piece) -> CGRect? {
        guard let cg = piece.image, let box = Self.inkPixelBox(cg) else { return nil }
        let sx = piece.rectPt.width / CGFloat(cg.width)
        let sy = piece.rectPt.height / CGFloat(cg.height)
        return CGRect(x: piece.rectPt.minX + box.minX * sx, y: piece.rectPt.minY + box.minY * sy,
                      width: box.width * sx, height: box.height * sy)
    }

    private static func inkPixelBox(_ cg: CGImage) -> CGRect? {
        if let known = inkPixelBoxes[ObjectIdentifier(cg)] { return known }
        let w = cg.width
        let h = cg.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w where buf[(y * w + x) * 4 + 3] > 24 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX else { return nil }
        let box = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        inkPixelBoxes[ObjectIdentifier(cg)] = box
        return box
    }

    /// Writes the frame over an opaque page colour when `YAHUI_INLINE_SHOTS_DIR` is set, to look at.
    private func saveShot(_ image: CGImage, light: Bool, name: String) {
        guard let dir = ProcessInfo.processInfo.environment["YAHUI_INLINE_SHOTS_DIR"], !dir.isEmpty,
              let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        let page: CGFloat = light ? 1.0 : 0.11
        ctx.setFillColor(CGColor(red: page, green: page, blue: page + (light ? 0 : 0.01), alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let flat = ctx.makeImage(), let png = ZeroKitRichBlockRasterizer.encodePNG(flat) else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    /// A list's markers sit in a column as wide as the widest marker of their level: in a list of 1 to 120 and in
    /// a nested list, each marker ends before its text, the texts of a level start at one edge, the dots line up,
    /// and a nested level starts under its parent's text.
    @Test func listMarkersFitTheWidestMarkerOfTheirLevel() throws {
        let flat = (1...120).map { "\($0). Step \($0) of the list" }.joined(separator: "\n")
        let nested = "1. Top\n  1. Inner one\n  2. Inner two\n    - Deep\n" + (2...12).map { "\($0). Item \($0)" }.joined(separator: "\n")
        let blocks = ZeroKitMarkdown.parse(nested)
        guard case .listItem(_, _, _, _, let deep) = blocks[3], case .listItem(_, _, _, _, let top) = blocks[0] else {
            Issue.record("a nested list"); return
        }
        #expect(top == ["00."] && deep == ["00.", "0.", "•"])

        var items: [(marker: Piece, text: Piece)] = []
        for (text, name) in [(flat, "list-markers-120"), (nested, "list-markers-nested")] {
            let (canvas, controller) = try makeCanvas(width: 720, light: true, text: text, height: text == flat ? 3800 : 700)
            _ = try canvas.captureHeadlessSnapshot(scaleOverride: 1.0)
            controller.drawnInlinePieces = []
            let snap = try canvas.captureHeadlessSnapshot(scaleOverride: 1.0)
            saveShot(snap.image, light: true, name: name)
            let pieces = controller.drawnInlinePieces ?? []
            let lines = linesByOrdinal(pieces)
            for m in pieces where m.kind == .marker {
                guard let t = lines[m.line]?.first(where: { $0.kind == .text }) else { Issue.record("the text of \(m.text)"); continue }
                #expect(m.rectPt.maxX + 3 <= t.rectPt.minX, "\(m.text) ends before its text")
                items.append((m, t))
            }
        }
        try #require(items.count == 120 + 4 + 11)
        func sameEdge(_ xs: [CGFloat], _ what: String) {
            #expect((xs.max() ?? 0) - (xs.min() ?? 0) < 0.5, "\(what)")
        }
        let list = Array(items.prefix(120)), outer = [items[120]] + Array(items.suffix(11)), inner = Array(items[121...122])
        #expect(list.map(\.marker.text) == (1...120).map { "\($0)." })
        sameEdge(list.map(\.text.rectPt.minX), "the texts of the list")
        sameEdge(list.map(\.marker.rectPt.maxX), "the dots of the list")
        sameEdge(outer.map(\.text.rectPt.minX), "the texts of the outer level")
        sameEdge(inner.map(\.text.rectPt.minX), "the texts of the inner level")
        #expect(inner[0].marker.rectPt.minX >= outer[0].text.rectPt.minX - 3, "a nested level starts under its parent's text")
        #expect(items[123].marker.rectPt.minX >= inner[0].text.rectPt.minX - 3)
        #expect(outer[0].text.rectPt.minX < list[0].text.rectPt.minX, "a list of two digits takes less room than one of three")
    }

    @Test func inlineMathLinesKeepTheTextLineHeightChipsMarkersAndSpacing() async throws {
        for light in [false, true] {
            for width in [980.0, 560.0] {
                let (canvas, controller) = try makeCanvas(width: width, light: light)
                let frame = try await settledFrame(canvas, controller)
                saveShot(frame.image, light: light, name: "inline-\(light ? "light" : "dark")-\(Int(width))")
                guard light == false, width == 980 else { continue }

                let lines = linesByOrdinal(frame.pieces)
                let markers = Dictionary(grouping: frame.pieces.filter { $0.kind == .marker }, by: \.line).compactMapValues(\.first)
                guard let plain = line(containing: "plain_chip", in: lines),
                      let plainChip = plain.pieces.first(where: { $0.kind == .code }),
                      let plainFirstText = plain.pieces.first(where: { $0.kind == .text }),
                      let plainMarker = markers[plain.ordinal] else {
                    Issue.record("The plain item was not drawn")
                    continue
                }
                let plainH = plain.pieces[0].lineRectPt.height
                let plainChipTop = plainChip.rectPt.minY - CGFloat(plainFirstText.baselinePt)
                let plainMarkerOffset = plainMarker.baselinePt - plainFirstText.baselinePt
                let spaceW = CGFloat(controller.lastAtlas?.measureWidth(text: " ", role: .regular, sizePt: 13.5) ?? 4)

                for chipName in ["math_chip", "sub_chip", "neq_chip", "set_chip"] {
                    guard let ml = line(containing: chipName, in: lines),
                          let chip = ml.pieces.first(where: { $0.kind == .code }),
                          let firstText = ml.pieces.first(where: { $0.kind == .text }),
                          let marker = markers[ml.ordinal] else {
                        Issue.record("The item with \(chipName) was not drawn")
                        continue
                    }
                    // A1: a line with a small formula is as tall as a plain line; the brace set may grow a little.
                    let h = ml.pieces[0].lineRectPt.height
                    if chipName == "set_chip" {
                        #expect(h <= plainH + 6, "\(chipName): line \(h) pt, plain line \(plainH) pt")
                    } else {
                        #expect(abs(h - plainH) <= 0.5, "\(chipName): line \(h) pt, plain line \(plainH) pt")
                    }
                    // A2: chips keep their height and their place on the text line.
                    #expect(abs(chip.rectPt.height - plainChip.rectPt.height) <= 0.5,
                            "\(chipName): chip \(chip.rectPt.height) pt tall, plain chip \(plainChip.rectPt.height) pt")
                    #expect(abs((chip.rectPt.minY - CGFloat(firstText.baselinePt)) - plainChipTop) <= 0.5,
                            "\(chipName): chip top \(chip.rectPt.minY - CGFloat(firstText.baselinePt)) pt from the text, plain \(plainChipTop) pt")
                    // A3: the marker sits where it sits on a plain item, relative to the first line's text.
                    #expect(abs((marker.baselinePt - firstText.baselinePt) - plainMarkerOffset) <= 0.5,
                            "\(chipName): marker \(marker.baselinePt - firstText.baselinePt) pt from the text, plain \(plainMarkerOffset) pt")
                    #expect(abs(marker.rectPt.height - plainMarker.rectPt.height) <= 0.01)
                    // A4: a formula leaves no more than the source space (plus a hair) on either side.
                    for (i, p) in ml.pieces.enumerated() where p.kind == .math {
                        guard let ink = inkRect(of: p), i > 0, i + 1 < ml.pieces.count else {
                            Issue.record("\(chipName): formula without neighbours or ink")
                            continue
                        }
                        let leftGap = ink.minX - ml.pieces[i - 1].rectPt.maxX
                        let rightGap = ml.pieces[i + 1].rectPt.minX - ink.maxX
                        #expect(leftGap <= spaceW + 3, "\(chipName): \(leftGap) pt before \(p.text) (space \(spaceW) pt)")
                        #expect(rightGap <= spaceW + 3, "\(chipName): \(rightGap) pt after \(p.text) (space \(spaceW) pt)")
                        #expect(ink.minY >= ml.pieces[0].lineRectPt.minY - 0.5 && ink.maxY <= ml.pieces[0].lineRectPt.maxY + 0.5,
                                "\(chipName): formula \(ink) outside its line \(ml.pieces[0].lineRectPt)")
                    }
                }
            }
        }
    }

    @Test func wrappedInlineLinesStayInsideTheColumnAndKeepPunctuationWithTheTextBeforeIt() async throws {
        var overflows: [String] = []
        var failures: [String] = []
        // One canvas narrowed a point at a time, as a pane is resized: the wrap point moves through chips,
        // formulas, the dash pair and punctuation, and nothing measured at one width may be reused at another.
        let (canvas, controller) = try makeCanvas(width: 1000, light: false)
        for width in stride(from: 1000.0, through: 380.0, by: -1.0) {
            canvas.frame = NSRect(origin: .zero, size: CGSize(width: width, height: 1800))
            canvas.layoutSubtreeIfNeeded()
            let frame = try await settledFrame(canvas, controller)
            let lines = linesByOrdinal(frame.pieces)
            for (ordinal, pieces) in lines {
                // B1: nothing drawn past the column.
                for p in pieces {
                    // A formula's image has transparent padding; what counts is its ink.
                    let drawn = p.kind == .math ? (inkRect(of: p) ?? p.rectPt) : p.rectPt
                    if drawn.maxX > frame.column.maxX + 0.5 {
                        overflows.append("w\(Int(width)): \(p.kind) \"\(p.text)\" ends at \(drawn.maxX), column ends at \(frame.column.maxX)")
                    }
                }
                // B2: no line starts with closing punctuation or ends with an opening bracket.
                if let first = pieces.first, first.kind == .text, let c = first.text.first, Self.noLineStart.contains(c) {
                    failures.append("w\(Int(width)): line starts with \"\(first.text.prefix(8))\"")
                }
                if let last = pieces.last, last.kind == .text,
                   let c = last.text.trimmingCharacters(in: .whitespaces).last {
                    if Self.noLineEnd.contains(c) {
                        failures.append("w\(Int(width)): line ends with \"\(last.text.suffix(8))\"")
                    }
                    if c == "—", let next = lines[ordinal + 1]?.first, next.text.hasPrefix("—") {
                        failures.append("w\(Int(width)): a dash pair is split across lines")
                    }
                }
            }
        }
        #expect(overflows.isEmpty, "\(overflows.count) overflows:\n\(overflows.prefix(40).joined(separator: "\n"))")
        #expect(failures.isEmpty, "\(failures.count) failures:\n\(failures.prefix(40).joined(separator: "\n"))")
    }
}
#endif
