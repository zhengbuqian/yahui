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

/// Markdown source is coloured by Markdown's own marks with its prose in the text colour; plain text is not
/// coloured; and every glyph of a highlighted line, whatever its colour or script, sits on the line's one baseline.
@Suite("ZeroKit Markdown source", .serialized)
struct ZeroKitMarkdownSourceTests {
    typealias Role = ZeroKitCodeHighlighter.TokenRole

    /// The role of every character of `line` as highlighted.
    static func roles(_ line: String, _ language: String = "markdown") -> [(Character, Role)] {
        roles(lines: [line], language)[0]
    }

    static func roles(lines: [String], _ language: String = "markdown") -> [[(Character, Role)]] {
        ZeroKitCodeHighlighter.highlight(lines: lines, language: language).map { spans in
            spans.flatMap { s in s.text.map { ($0, s.role) } }
        }
    }

    /// The roles of the first occurrence of `part` in `line`'s characters.
    static func roles(of part: String, in chars: [(Character, Role)], sourceLocation: SourceLocation = #_sourceLocation) -> Set<Role> {
        let text = chars.map(\.0), want = Array(part)
        guard want.count <= text.count,
              let at = (0...(text.count - want.count)).first(where: { Array(text[$0..<($0 + want.count)]) == want }) else {
            Issue.record("\(part) not in the line", sourceLocation: sourceLocation)
            return []
        }
        return Set(chars[at..<(at + want.count)].map(\.1))
    }

    static func expect(_ line: String, _ cases: [(String, Role)], _ language: String = "markdown",
                       sourceLocation: SourceLocation = #_sourceLocation) {
        let chars = roles(line, language)
        #expect(String(chars.map(\.0)) == line, sourceLocation: sourceLocation)
        for (part, role) in cases {
            #expect(roles(of: part, in: chars, sourceLocation: sourceLocation) == [role], "\(part) in \(line)", sourceLocation: sourceLocation)
        }
    }

    @Test func proseWordsWithCapitalsKeepTheTextColour() {
        let line = "Turn Changes 汇总卡片：Goal、Schedules、Working 与 Fold，Read 和 Search 都基于 WKWebView 和 CoreGraphics"
        #expect(Set(Self.roles(line).map(\.1)) == [.plain])
        let prose = "If the Markdown file is for a ZeroKit view, then return to it while it works."
        #expect(Set(Self.roles(prose).map(\.1)) == [.plain], "no keyword rule on prose")
        Self.expect("a my_var_name and snake_case_word here", [("my_var_name", .plain), ("snake_case_word", .plain)])
    }

    @Test func codeSpansAreCodeWithTheirBackticks() {
        let line = "- [x] 替换 `ViewerWebView`：基于 ZeroKit 实现大文件代码/Markdown 视图"
        Self.expect(line, [("`ViewerWebView`", .string), ("替换 ", .plain), ("：基于 ZeroKit 实现大文件代码/Markdown 视图", .plain)])
        Self.expect("two ``code with ` inside`` spans `b`", [("``code with ` inside``", .string), ("`b`", .string), (" spans ", .plain)])
        Self.expect("an `unclosed backtick", [("an `unclosed backtick", .plain)])
    }

    @Test func headingsEmphasisAndMarkers() {
        Self.expect("## Goal 目标", [("## Goal 目标", .keyword)])
        Self.expect("#hashtag is not a heading", [("#hashtag is not a heading", .plain)])
        Self.expect("Some **Bold Words** and *Lean* and ~~Gone~~ text", [
            ("**Bold Words**", .number), ("*Lean*", .number), ("~~Gone~~", .number), ("Some ", .plain), (" text", .plain)
        ])
        // A code span inside emphasis stays code; a mark after white space does not close.
        Self.expect("- [x] **Turn Changes 汇总卡片 (`Edited N files`)**：在 Turn 结束", [
            ("-", .attribute), ("[x]", .attribute), ("**Turn Changes 汇总卡片 (", .number), ("`Edited N files`", .string),
            (")**", .number), ("：在 Turn 结束", .plain)
        ])
        Self.expect("- [x] **Turn Changes (`Edited N files`) **：end", [
            ("**Turn Changes (", .plain), ("`Edited N files`", .string), (") **：end", .plain)
        ])
        Self.expect("- [ ] Open item", [("-", .attribute), ("[ ]", .attribute), ("Open item", .plain)])
        Self.expect("12. Twelfth Step", [("12.", .attribute), ("Twelfth Step", .plain)])
        Self.expect("> Quoted Words", [(">", .attribute), ("Quoted Words", .plain)])
        Self.expect("---", [("---", .comment)])
    }

    @Test func linksAndAddresses() {
        Self.expect("See [Docs Page](https://example.com/a) and https://example.com/b or <https://example.com/c>.", [
            ("[Docs Page](https://example.com/a)", .function), ("https://example.com/b", .function),
            ("<https://example.com/c>", .function), (" and ", .plain), (" or ", .plain)
        ])
    }

    @Test func fencedBlocksTakeTheirFenceLanguage() {
        let lines = ["Before Fence", "```swift", "let View = 1", "```", "After Fence", "~~~", "Plain Words if for", "~~~"]
        let r = Self.roles(lines: lines)
        #expect(Set(r[0].map(\.1)) == [.plain])
        #expect(Set(r[1].map(\.1)) == [.comment])
        #expect(Self.roles(of: "let", in: r[2]) == [.keyword], "the fence's language")
        #expect(Set(r[3].map(\.1)) == [.comment])
        #expect(Set(r[4].map(\.1)) == [.plain], "after the block, prose again")
        #expect(Set(r[6].map(\.1)) == [.plain], "a block without a language: plain")
        #expect(Set(r[7].map(\.1)) == [.comment])
    }

    @Test func plainTextIsNotColoured() {
        for lang in ["text", "plaintext", "txt"] {
            #expect(Set(Self.roles("Turn Changes if for return 42 // not a comment", lang).map(\.1)) == [.plain], "\(lang)")
        }
        #expect(ZeroKitViewerLanguage.detect(path: "/Users/example/project/NOTES").id == "text")
    }

    // MARK: - One baseline per line

    /// The glyphs drawn inside `rectPt` (a line's rect, at 2×): those of the most common height (the line's `H`s)
    /// with their bottoms and colours, and whether a wider glyph (CJK) is among them.
    @MainActor
    static func lineGlyphs(_ layerGlyphs: [[[GlyphInstanceGPU]]], in rectPt: CGRect)
        -> (bottoms: [Float], colours: Set<SIMD4<Float>>, hasWide: Bool) {
        let band = CGRect(x: rectPt.minX * 2, y: rectPt.minY * 2, width: rectPt.width * 2, height: rectPt.height * 2)
        let inBand = layerGlyphs.joined().joined().filter { g in
            band.contains(CGPoint(x: CGFloat(g.rect.x + g.rect.z / 2), y: CGFloat(g.rect.y + g.rect.w / 2)))
        }
        let byHeight = Dictionary(grouping: inBand) { $0.rect.w }
        guard let hs = byHeight.max(by: { $0.value.count < $1.value.count })?.value else { return ([], [], false) }
        let width = hs.map(\.rect.z).max() ?? 0
        return (hs.map { $0.rect.y + $0.rect.w }, Set(hs.map(\.color)), inBand.contains { $0.rect.z > width * 1.4 })
    }

    static func expectOneBaseline(_ g: (bottoms: [Float], colours: Set<SIMD4<Float>>, hasWide: Bool), count: Int, _ what: String,
                                  sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(g.bottoms.count == count, "\(what): \(count) H drawn, \(g.bottoms.count) found", sourceLocation: sourceLocation)
        #expect(g.colours.count >= 2, "\(what): a coloured token among them", sourceLocation: sourceLocation)
        #expect(g.hasWide, "\(what): CJK on the line", sourceLocation: sourceLocation)
        let lo = g.bottoms.min() ?? 0, hi = g.bottoms.max() ?? 0
        #expect(hi - lo < 0.5, "\(what): the H bottoms run from \(lo) to \(hi) px", sourceLocation: sourceLocation)
    }

    static let viewerLine = "中文说明 HHHH `HHHH` HHHH"
    static let viewerFile = """
    # 标题 Viewer Source

    \(viewerLine)

    - [x] **Turn Changes 汇总卡片 (`Edited N files`)**：在 Turn 结束后汇总 Goal 与 Working
    - [x] 替换 `ViewerWebView`：基于 ZeroKit 实现大文件代码/Markdown 视图，Read 和 Search 照常
    > Quoted 引用 with [a Link](https://example.com/docs)

    ```swift
    let view = ZeroKitView() // 中文注释
    ```
    """

    static let swiftLine = "let 名字 = \"中文 HHHH\" + HHHH"

    @MainActor
    static func openViewer(_ files: [String: String], light: Bool) throws -> (ZeroKitViewerController, ZeroKitViewerContainerView, AppModel) {
        let model = AppModel(storage: MemoryStorage())
        let api = MockViewerFilesAndGitAPI(files: files, oldSide: "", newSide: "")
        model.filesOverride = api
        model.gitOverride = api
        let viewer = ZeroKitViewerController(model: model)
        viewer.setTheme(Theme.system(for: light ? .light : .dark).id)
        let container = try ZeroKitViewerContainerView(controller: viewer)
        container.canvasView.isLightMode = light
        container.frame = NSRect(origin: .zero, size: CGSize(width: 900, height: 420))
        container.layoutSubtreeIfNeeded()
        return (viewer, container, model)
    }

    /// Opens `path` and draws until a line holding `text` is drawn (in the source view or the preview).
    @MainActor
    static func show(_ path: String, holding text: String, in viewer: ZeroKitViewerController, _ container: ZeroKitViewerContainerView,
                     model: AppModel) async throws {
        model.filePanel.open(FileRef(machineId: "m1", scope: .workspace("ws1"), path: path), preview: false)
        if let p = model.filePanel.pendingOpen { viewer.open(p) }
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(30))
            _ = try container.canvasView.captureHeadlessSnapshot(scaleOverride: 2.0)
            if viewer.canvasController.textSelection.lines.contains(where: { $0.text.contains(text) }) { return }
        }
        Issue.record("\(path) not drawn")
    }

    /// The viewer's source view: CJK text, a coloured token and a plain Latin word on one line share its baseline,
    /// in a code file and in Markdown source (CJK prose, a code span, a plain word).
    @MainActor
    @Test(arguments: [true, false])
    func viewerSourceLineHasOneBaseline(light: Bool) async throws {
        let mode = light ? "light" : "dark"
        let (viewer, container, model) = try Self.openViewer(["Sources/Mixed.swift": Self.swiftLine + "\n", "Docs/Mixed.md": Self.viewerFile],
                                                             light: light)
        defer { withExtendedLifetime(model) {} }
        let ctl = viewer.canvasController

        try await Self.show("Sources/Mixed.swift", holding: "HHHH", in: viewer, container, model: model)
        var snap = try container.canvasView.captureHeadlessSnapshot(scaleOverride: 2.0)
        let code = try #require(ctl.textSelection.lines.first { $0.blockID == "viewer-src" && $0.text == Self.swiftLine })
        Self.saveShot(snap.image, name: "viewer-code-\(mode)-line", crop: code.rectPt.insetBy(dx: -8, dy: -4))
        Self.expectOneBaseline(Self.lineGlyphs(snap.scene.layerGlyphs, in: code.rectPt), count: 8, "viewer code source")

        try await Self.show("Docs/Mixed.md", holding: "Turn Changes", in: viewer, container, model: model)
        if !ctl.textSelection.lines.contains(where: { $0.blockID == "viewer-src" }) {
            viewer.command("togglePreview")
        }
        snap = try container.canvasView.captureHeadlessSnapshot(scaleOverride: 2.0)
        let line = try #require(ctl.textSelection.lines.first { $0.blockID == "viewer-src" && $0.text == Self.viewerLine })
        Self.saveShot(snap.image, name: "viewer-md-source-\(mode)", crop: nil)
        Self.saveShot(snap.image, name: "viewer-md-source-\(mode)-line", crop: line.rectPt.insetBy(dx: -8, dy: -4))
        if let todo = ctl.textSelection.lines.first(where: { $0.blockID == "viewer-src" && $0.text.contains("ViewerWebView") }) {
            Self.saveShot(snap.image, name: "viewer-md-source-\(mode)-todo", crop: todo.rectPt.insetBy(dx: -8, dy: -4))
        }
        Self.expectOneBaseline(Self.lineGlyphs(snap.scene.layerGlyphs, in: line.rectPt), count: 12, "viewer Markdown source")

        // The rendered Markdown of the same file, for a look at its inline code.
        viewer.command("togglePreview")
        let preview = try container.canvasView.captureHeadlessSnapshot(scaleOverride: 2.0)
        Self.saveShot(preview.image, name: "viewer-md-preview-\(mode)", crop: nil)
    }

    static let chatLine = "中文 HHHH HHHHx HHHH"

    /// A chat code block: CJK, a coloured word and a plain Latin word on one line share its baseline.
    @MainActor
    @Test func chatCodeBlockLineHasOneBaseline() throws {
        let controller = ZeroKitChatController(machineId: "m1", paneId: "p1", model: nil)
        controller.theme = Theme.system(for: .light)
        let item: [String: Any] = [
            "id": "a1", "position": "100", "revision": "1", "kind": "assistant_message",
            "blocks": [["type": "text", "body": ["text": "Code:\n\n```swift\n\(Self.chatLine)\n```\n"]]]
        ]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: item), as: UTF8.self)
        controller.applyPush(.apply(headerJSON: #"{"info":{"title":"Code"}}"#, upserts: [json], removed: []))
        let canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: CGSize(width: 800, height: 600)))
        canvas.isLightMode = true
        canvas.controller = controller
        controller.canvasView = canvas
        canvas.layoutSubtreeIfNeeded()
        var snap = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        for t in 0..<60 { _ = controller.step(dt: 1.0 / 60.0, viewportPt: CGSize(width: 800, height: 600), now: 10 + Double(t) / 60) }
        snap = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        let line = try #require(controller.textSelection.lines.first { $0.text == Self.chatLine })
        Self.saveShot(snap.image, name: "chat-code-line", crop: line.rectPt.insetBy(dx: -8, dy: -4))
        Self.expectOneBaseline(Self.lineGlyphs(snap.scene.layerGlyphs, in: line.rectPt), count: 12, "chat code block")
    }

    /// Writes `image` (cut to `crop`, in points at 2×) when `YAHUI_VIEWER_SHOTS_DIR` is set.
    @MainActor
    static func saveShot(_ image: CGImage, name: String, crop: CGRect?) {
        guard let dir = ProcessInfo.processInfo.environment["YAHUI_VIEWER_SHOTS_DIR"], !dir.isEmpty else { return }
        var img = image
        if let crop {
            let px = CGRect(x: crop.minX * 2, y: crop.minY * 2, width: crop.width * 2, height: crop.height * 2).integral
            img = image.cropping(to: px) ?? image
        }
        guard let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        guard let flat = ctx.makeImage(), let png = ZeroKitRichBlockRasterizer.encodePNG(flat) else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }
}
#endif
