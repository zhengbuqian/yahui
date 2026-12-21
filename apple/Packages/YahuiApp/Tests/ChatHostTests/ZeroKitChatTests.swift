import AppState
import CoreGraphics
import DesignSystem
import Foundation
import Testing
@testable import ChatHost
#if os(macOS)
import QuartzCore
import ZeroKitCore
import ZeroKitMac
#endif

@Suite("ZeroKit chat timeline & rendering", .serialized)
struct ZeroKitChatTests {
    @Test func timelineParsesSurfaceItemsOrdersPositionsAndGroupsWork() {
        let tl = ZeroKitChatTimeline()
        let header = """
        {"info":{"title":"Cache module","cwd":"/repo","branch":"main","settings":[{"category":"model","label":"Sonnet"}],"context":{"used_tokens":4000,"window_tokens":100000}},"live":{"activity":{"state":"working","freshness":"live"},"requests":[{"id":"req-1","kind":"permission","title":"Edit","subject":{"paths":["cache/store.go"]},"options":[{"id":"yes","label":"Yes","kind":"allow_once"}]}]},"has_more":true}
        """
        let upserts = [
            #"{"id":"i5","position":"1000","revision":"5","turn_id":"t1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"Done **updating** `store.go`.\n\n```swift\nlet x = 1\n```"}}]}"#,
            #"{"id":"i1","position":"100","revision":"1","turn_id":"t1","kind":"user_message","blocks":[{"type":"text","body":{"text":"Rename the cache module."}}]}"#,
            #"{"id":"w:i2","position":"200","revision":"4","turn_id":"t1","kind":"work","last_position":"400","tool_calls":2,"reasoning":1,"files_changed":1,"added_lines":3,"removed_lines":1}"#,
            #"{"id":"i4","position":"400","revision":"4","turn_id":"t1","head":true,"kind":"tool_call","call_id":"call-4","name":"Edit","tool_kind":"edit","state":"succeeded","summary":"cache/store.go","display":{"type":"diff","files":[{"path":"cache/store.go","op":"modify","added":3,"removed":1}]},"duration_ms":40}"#,
            #"{"id":"i45","position":"450","revision":"4","turn_id":"t1","kind":"hook","outcome":"passed","event":"PostToolUse","name":"format"}"#
        ]

        tl.apply(.apply(headerJSON: header, upserts: upserts, removed: []))

        #expect(tl.header.title == "Cache module")
        #expect(tl.header.isWorking)
        #expect(tl.header.requests.count == 1)
        #expect(tl.orderedEntries.map(\.id) == ["i1", "w:i2", "i4", "i45", "i5"])

        let collapsedIds = tl.visibleRows().map(\.id)
        #expect(collapsedIds == ["i1", "w:i2", "i45", "i5"])

        #expect(tl.toggleWorkExpanded("w:i2"))
        let expandedRows = tl.visibleRows()
        #expect(expandedRows.map(\.id) == ["i1", "w:i2", "i4", "i45", "i5"])
        #expect(expandedRows[2].indented)
    }

    @Test func gfmMarkdownParsesTablesTasksMathMermaidImagesAndHerdrAddresses() {
        let md = """
        ## Summary
        It costs $5 and $10, while $E = mc^2$ and ~~old~~ **new** live in w1:t2:p3.
        - [x] Done task
          - [ ] Nested open task

        | Name | Value | Note |
        | :--- | :---: | ---: |
        | `a\\|b` | 42 | [file](src/main.swift#L12) |

        $$
        \\int_0^1 x^2 dx = \\frac{1}{3}
        $$

        ```mermaid
        flowchart LR
          A --> B
        ```

        ```mermaid
        flowchart TD
          StreamingUnclosed
        """

        let blocks = ZeroKitMarkdown.parse(md, allowHerdr: true)
        #expect(blocks.count == 8)

        if case .heading(let lvl, _) = blocks[0] {
            #expect(lvl == 2)
        } else {
            Issue.record("Expected heading")
        }

        if case .paragraph(let inlines) = blocks[1] {
            let hasCurrencyPlain = inlines.contains {
                if case .text(let s, _) = $0 { return s.contains("$5 and $10") }
                return false
            }
            let hasMath = inlines.contains {
                if case .inlineMath(let tex, _) = $0 { return tex == "E = mc^2" }
                return false
            }
            let hasStrike = inlines.contains {
                if case .text(let s, let st) = $0 { return s == "old" && st.isStrikethrough }
                return false
            }
            let hasHerdr = inlines.contains {
                if case .text(let s, let st) = $0, case .herdr(let addr) = st.target {
                    return s == "w1:t2:p3" && addr == "w1:t2:p3"
                }
                return false
            }
            #expect(hasCurrencyPlain)
            #expect(hasMath)
            #expect(hasStrike)
            #expect(hasHerdr)
        } else {
            Issue.record("Expected paragraph")
        }

        if case .listItem(let i0, _, let t0, _) = blocks[2],
           case .listItem(let i1, _, let t1, _) = blocks[3] {
            #expect(i0 == 0 && t0 == .checked)
            #expect(i1 == 1 && t1 == .unchecked)
        } else {
            Issue.record("Expected task list items")
        }

        if case .table(let headers, let aligns, let rows) = blocks[4] {
            #expect(headers.count == 3)
            #expect(aligns == [.leading, .center, .trailing])
            #expect(rows.count == 1)
        } else {
            Issue.record("Expected table")
        }

        if case .mathBlock(let tex) = blocks[5] {
            #expect(tex.contains("\\int_0^1"))
        } else {
            Issue.record("Expected mathBlock")
        }

        if case .mermaid(let src) = blocks[6] {
            #expect(src.contains("A --> B"))
        } else {
            Issue.record("Expected closed mermaid block")
        }

        // Verify unclosed streaming mermaid stays codeBlock
        let streaming = ZeroKitMarkdown.parse("```mermaid\nflowchart TD\n  A --> B")
        if case .codeBlock(let lang, _, let closed) = streaming.first {
            #expect(lang == "mermaid" && !closed)
        } else {
            Issue.record("Expected unclosed codeBlock for streaming mermaid")
        }
    }

    @Test func codeHighlighterHighlightsMultiLineCommentsAndKeywords() {
        let lines = [
            "/* start comment",
            "still comment */ let x = 42",
            "func greet(_ name: String) -> Bool { return true }"
        ]
        let out = ZeroKitCodeHighlighter.highlight(lines: lines, language: "swift")
        #expect(out.count == 3)
        #expect(out[0].first?.role == .comment)
        #expect(out[1].first?.role == .comment)
        #expect(out[1].contains { $0.role == .keyword && $0.text == "let" })
        #expect(out[1].contains { $0.role == .number && $0.text == "42" })
        #expect(out[2].contains { $0.role == .type && $0.text == "String" })
    }

    #if os(macOS)
    private static func hasNonEmptyLeftThirdPixels(_ cg: CGImage) -> Bool {
        let w = cg.width
        let h = cg.height
        guard w > 6, h > 4 else { return false }
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &buf,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let maxX = max(1, w / 3)
        var opaqueCount = 0
        for y in 0..<h {
            for x in 0..<maxX {
                let a = buf[(y * w + x) * 4 + 3]
                if a > 24 { opaqueCount += 1 }
            }
        }
        return opaqueCount > 8
    }

    @MainActor
    @Test func offscreenRasterizerRendersKaTeXAndMermaidToCGImage() async {
        let r = ZeroKitRichBlockRasterizer.shared
        r.hibernateWebView()

        // Cold-start inline E = mc^2 + display integral to catch KaTeX font FOIT blank glyphs
        let coldSamples: [(String, Bool)] = [
            (#"E = mc^2"#, false),
            (#"\int_{-\infty}^{+\infty} e^{-x^2} dx = \sqrt{\pi}"#, true),
            (#"\begin{cases} x^2, & x < 0 \\ 0, & x = 0 \\ \sqrt{x}, & x > 0 \end{cases}"#, true)
        ]
        for (tex, display) in coldSamples {
            var done = false
            let st = r.mathState(tex: tex, display: display, colorHex: "#ffffff", fontSizePt: 15) {
                done = true
            }
            if case .loading = st {
                for _ in 0..<240 {
                    if done { break }
                    try? await Task.sleep(for: .milliseconds(25))
                }
            }
            let fin = r.mathState(tex: tex, display: display, colorHex: "#ffffff", fontSizePt: 15) {}
            if case .ready(let asset) = fin {
                #expect(asset.cgImage.width > 16)
                #expect(asset.cgImage.height > 10)
                #expect(Self.hasNonEmptyLeftThirdPixels(asset.cgImage), "Expected non-blank left glyphs for TeX: \(tex)")
            } else {
                Issue.record("Expected KaTeX asset for \(tex), got \(fin)")
            }
        }

        var mmdDone = false
        let initialMmd = r.mermaidState(source: "flowchart LR\n  A[Prompt] --> B[Metal]", isDark: true, maxWidthPt: 600) {
            mmdDone = true
        }
        if case .loading = initialMmd {
            for _ in 0..<240 {
                if mmdDone { break }
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
        let finalMmd = r.mermaidState(source: "flowchart LR\n  A[Prompt] --> B[Metal]", isDark: true, maxWidthPt: 600) {}
        if case .ready(let asset) = finalMmd {
            #expect(asset.cgImage.width > 40)
            #expect(asset.cgImage.height > 20)
        } else {
            Issue.record("Expected Mermaid asset to rasterize, got \(finalMmd)")
        }

        r.hibernateWebView()
    }

    @MainActor
    @Test func headlessMetalRenderProducesGlyphsTablesHitRegionsAndZeroPtAnchorStability() throws {
        let controller = ZeroKitChatController(machineId: "m1", paneId: "p1", model: nil)
        var upserts: [String] = []
        for idx in 0..<18 {
            let pos = (idx + 1) * 100
            if idx % 3 == 0 {
                upserts.append(#"{"id":"u\#(idx)","position":"\#(pos)","revision":"1","kind":"user_message","blocks":[{"type":"text","body":{"text":"Question \#(idx) in w1:t2:p3"}}]}"#)
            } else if idx % 3 == 1 {
                upserts.append(#"{"id":"t\#(idx)","position":"\#(pos)","revision":"1","kind":"tool_call","call_id":"c\#(idx)","name":"Bash","tool_kind":"execute","state":"succeeded","summary":"echo ok","display":{"type":"shell","command":"echo ok","exit_code":0},"output":{"text":"line 1\nline 2\nline 3\nline 4\nline 5"}}"#)
            } else {
                upserts.append(#"{"id":"a\#(idx)","position":"\#(pos)","revision":"1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"Answer \#(idx) with ~~old~~ **bold** and `inline`.\n\n- [x] Ready\n- [ ] Pending\n\n| Col A | Col B |\n| :--- | ---: |\n| foo | 123 |\n\n```swift\nlet value = \#(idx)\n```"}}]}"#)
            }
        }
        controller.applyPush(.apply(headerJSON: #"{"info":{"title":"Perf"}}"#, upserts: upserts, removed: []))

        let canvas = try ZeroKitCanvasView(frame: NSRect(x: 0, y: 0, width: 960, height: 640))
        canvas.controller = controller
        controller.canvasView = canvas
        canvas.layoutSubtreeIfNeeded()

        let snap1 = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        #expect(snap1.scene.totalGlyphQuads > 0)
        #expect(snap1.scene.totalUIInstances > 0)

        let toolHit = snap1.scene.hitRegions.first { $0.id.hasPrefix("tool:") }
        #expect(toolHit != nil)
        if let th = toolHit {
            let diag = snap1.scene.diagnoseClick(at: th.screenCenterPt, intendedTargetID: th.id)
            #expect(diag.reachable)
        }

        controller.isAutoFollow = false
        controller.scroll.snapTo(max(0, controller.scroll.maxOffset - 240))
        controller.captureScrollAnchor()
        if let topTool = upserts.indices.first(where: { $0 % 3 == 1 }) {
            controller.handleAction(id: "tool:t\(topTool)", pointPt: .zero, modifiers: [], clickCount: 1)
        }
        _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        #expect(controller.maxAnchorDriftPt < 0.5)

        var settled = false
        for _ in 0..<240 {
            if !controller.step(dt: 1.0 / 120.0, viewportPt: CGSize(width: 960, height: 640), now: 100.0) {
                settled = true
                break
            }
        }
        #expect(settled)
    }

    @MainActor
    @Test func scrollDirectionMatchesSystemNaturalScrollingForVerticalAndHorizontalAxes() throws {
        let controller = ZeroKitChatController(machineId: "m1", paneId: "p1", model: nil)
        let longCode = String(repeating: "abcdef0123456789_", count: 12)
        var upserts: [String] = []
        for idx in 0..<18 {
            let pos = (idx + 1) * 100
            if idx == 17 {
                upserts.append(#"{"id":"a\#(idx)","position":"\#(pos)","revision":"1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"```swift\nlet veryLongLine = \"\#(longCode)\"\n```"}}]}"#)
            } else {
                upserts.append(#"{"id":"a\#(idx)","position":"\#(pos)","revision":"1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"Message \#(idx) line 1\n\nMessage \#(idx) line 2"}}]}"#)
            }
        }
        controller.applyPush(.apply(headerJSON: #"{"info":{"title":"Scroll"}}"#, upserts: upserts, removed: []))

        let viewport = CGSize(width: 640, height: 420)
        let canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: viewport))
        canvas.controller = controller
        controller.canvasView = canvas
        canvas.layoutSubtreeIfNeeded()

        let initialSnap = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        #expect(controller.scroll.maxOffset > 200)
        #expect(controller.isAutoFollow == true)
        #expect(abs(controller.scroll.offset - controller.scroll.maxOffset) < 1.0)

        // 1. Trackpad scroll UP toward earlier messages (dy < 0 in ZeroKit scroll-offset coords)
        canvas.processScrollEvent(deltaX: 0, deltaY: -60, locationPt: CGPoint(x: 320, y: 210), isPrecise: true, phase: .began, momentumPhase: [])
        canvas.processScrollEvent(deltaX: 0, deltaY: 0, locationPt: CGPoint(x: 320, y: 210), isPrecise: true, phase: .ended, momentumPhase: [])
        #expect(controller.isAutoFollow == false)
        #expect(controller.scroll.offset < controller.scroll.maxOffset - 50)

        // 2. Small upward nudge from bottom is NOT snapped back on terminal .ended
        controller.snapToLatest()
        controller.scroll.snapTo(controller.scroll.maxOffset)
        canvas.processScrollEvent(deltaX: 0, deltaY: -5, locationPt: CGPoint(x: 320, y: 210), isPrecise: true, phase: .began, momentumPhase: [])
        canvas.processScrollEvent(deltaX: 0, deltaY: 0, locationPt: CGPoint(x: 320, y: 210), isPrecise: true, phase: .ended, momentumPhase: [])
        #expect(controller.isAutoFollow == false)
        #expect(abs(controller.scroll.offset - (controller.scroll.maxOffset - 5)) < 0.5)

        // 3. Trackpad scroll DOWN toward latest messages (dy > 0)
        canvas.processScrollEvent(deltaX: 0, deltaY: 80, locationPt: CGPoint(x: 320, y: 210), isPrecise: true, phase: .began, momentumPhase: [])
        canvas.processScrollEvent(deltaX: 0, deltaY: 0, locationPt: CGPoint(x: 320, y: 210), isPrecise: true, phase: .ended, momentumPhase: [])
        for _ in 0..<60 {
            _ = controller.step(dt: 1.0 / 120.0, viewportPt: viewport, now: 1.0)
        }
        #expect(controller.isAutoFollow == true)
        #expect(abs(controller.scroll.offset - controller.scroll.maxOffset) < 1.0)

        // 4. Discrete mouse wheel UP (isPrecise: false, dy < 0)
        canvas.processScrollEvent(deltaX: 0, deltaY: -40, locationPt: CGPoint(x: 320, y: 210), isPrecise: false, phase: [], momentumPhase: [])
        for _ in 0..<20 {
            _ = controller.step(dt: 1.0 / 120.0, viewportPt: viewport, now: 2.0)
        }
        #expect(controller.isAutoFollow == false)
        #expect(controller.scroll.offset < controller.scroll.maxOffset - 20)

        // 5. Horizontal scroll on wide code block (dx > 0 shifts content left to reveal right columns)
        let copyHit = initialSnap.scene.hitRegions.first { $0.id == "copy-code:code:a17:0" }
        #expect(copyHit != nil)
        let zonePt = copyHit.map { CGPoint(x: $0.screenCenterPt.x - 60, y: $0.screenCenterPt.y + 18) } ?? CGPoint(x: 320, y: 360)
        canvas.processScrollEvent(deltaX: 45, deltaY: 0, locationPt: zonePt, isPrecise: true, phase: .began, momentumPhase: [])
        canvas.processScrollEvent(deltaX: 0, deltaY: 0, locationPt: zonePt, isPrecise: true, phase: .ended, momentumPhase: [])
        #expect(controller.horizontalScrollOffset(for: "code:a17:0") > 35)

        canvas.processScrollEvent(deltaX: -60, deltaY: 0, locationPt: zonePt, isPrecise: true, phase: .began, momentumPhase: [])
        canvas.processScrollEvent(deltaX: 0, deltaY: 0, locationPt: zonePt, isPrecise: true, phase: .ended, momentumPhase: [])
        #expect(controller.horizontalScrollOffset(for: "code:a17:0") == 0)
    }

    @Test func multiLineMathWithBlankLinesAndStandaloneEnvironmentsParseAsMathBlocks() {
        let md = """
        $$
        a = 1

        b = 2
        $$

        \\begin{aligned}
        \\nabla \\cdot \\mathbf{E} &= \\frac{\\rho}{\\varepsilon_0} \\\\
        \\nabla \\cdot \\mathbf{B} &= 0
        \\end{aligned}
        """
        let blocks = ZeroKitMarkdown.parse(md, allowHerdr: true)
        #expect(blocks.count == 2)
        if case .mathBlock(let t0) = blocks[0] {
            #expect(t0.contains("a = 1") && t0.contains("b = 2"))
        } else {
            Issue.record("Expected multi-line $$ math block with internal blank line")
        }
        if case .mathBlock(let t1) = blocks[1] {
            #expect(t1.contains("\\begin{aligned}") && t1.contains("\\end{aligned}"))
        } else {
            Issue.record("Expected standalone aligned math environment")
        }
    }

    @MainActor
    @Test func uxFixesScrollbarAutoHideWheelClampCursorMediaDragAndUserBubbleCollapse() throws {
        let controller = ZeroKitChatController(machineId: "m1", paneId: "p1", model: nil)
        let longSingleLineCode = "very_long_inline_code_" + String(repeating: "token_segment_", count: 16) + "end"
        let longUserText = (1...26).map { "User line \($0)" }.joined(separator: "\n")
        var upserts: [String] = [
            #"{"id":"u0","position":"50","revision":"1","kind":"user_message","blocks":[{"type":"text","body":{"text":"short"}}]}"#,
            #"{"id":"u1","position":"100","revision":"1","kind":"user_message","blocks":[{"type":"text","body":{"text":"\#(longUserText.replacingOccurrences(of: "\n", with: "\\n"))"}}]}"#
        ]
        for idx in 2..<14 {
            let pos = idx * 100
            upserts.append(#"{"id":"a\#(idx)","position":"\#(pos)","revision":"1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"Here is `\#(longSingleLineCode)` and [web](https://example.com) and [file](src/main.swift)"}}]}"#)
        }
        upserts.append(#"{"id":"a99","position":"9900","revision":"1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"```mermaid\nflowchart LR\n  A --> B\n```"}}]}"#)
        controller.applyPush(.apply(headerJSON: #"{"info":{"title":"UX"}}"#, upserts: upserts, removed: []))

        let viewport = CGSize(width: 480, height: 420)
        let canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: viewport))
        canvas.controller = controller
        controller.canvasView = canvas
        canvas.layoutSubtreeIfNeeded()

        // Wait briefly for Mermaid preview rasterization so its hit region exists
        _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)

        // 1. Scrollbar hidden at rest; becomes visible only on user scroll
        #expect(controller.scrollbarAlpha == 0)
        for stepIdx in 0..<30 {
            canvas.processScrollEvent(deltaX: 0, deltaY: -400, locationPt: CGPoint(x: 240, y: 200), isPrecise: false, phase: [], momentumPhase: [])
            for sub in 0..<4 {
                let t = 100.0 + Double(stepIdx * 4 + sub) * (1.0 / 120.0)
                _ = controller.step(dt: 1.0 / 120.0, viewportPt: viewport, now: t)
            }
        }
        #expect(controller.scrollbarAlpha > 0.5)
        for i in 0..<240 {
            _ = controller.step(dt: 1.0 / 120.0, viewportPt: viewport, now: 101.0 + Double(i) * (1.0 / 120.0))
        }
        // MX Master 3 discrete wheel clamp: never overshoots into huge negative blank space above offset 0
        #expect(controller.scroll.offset == 0)

        // Scrollbar fades back out after inactivity timeout
        for i in 0..<200 {
            _ = controller.step(dt: 1.0 / 120.0, viewportPt: viewport, now: 103.0 + Double(i) * (1.0 / 120.0))
        }
        #expect(controller.scrollbarAlpha < 0.05)

        // 2. User bubble expand toggle changes row height ("Show all 26 lines" <-> "Show less")
        controller.isAutoFollow = false
        controller.scroll.snapTo(0)
        let snapTop = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        let moreHit = snapTop.scene.hitRegions.first { $0.id == "user-more:u1" }
        #expect(moreHit != nil)
        let hCollapsed = snapTop.scene.hitRegions.first { $0.id == "msg:u1" }?.rectPt.height ?? 0
        controller.handleAction(id: "user-more:u1", pointPt: .zero, modifiers: [], clickCount: 1)
        _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        for i in 0..<120 {
            _ = controller.step(dt: 1.0 / 120.0, viewportPt: viewport, now: 105.0 + Double(i) * (1.0 / 120.0))
        }
        let snapExpanded = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        let hExpanded = snapExpanded.scene.hitRegions.first { $0.id == "msg:u1" }?.rectPt.height ?? 0
        #expect(hExpanded > hCollapsed + 60)

        // Short user bubble fits tightly instead of occupying 84% column width
        let shortW = snapTop.scene.hitRegions.first { $0.id == "msg:u0" }?.rectPt.width ?? 999
        #expect(shortW < 120)

        // 3. Long single-line inline code wraps cleanly within column and links draw inside viewport
        controller.isAutoFollow = false
        controller.scroll.snapTo(min(controller.scroll.maxOffset, 900))
        let codeLinkRowSnap = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        #expect(codeLinkRowSnap.scene.hitRegions.contains { $0.id.hasPrefix("link:") })
        if let msgA2 = codeLinkRowSnap.scene.hitRegions.first(where: { $0.id.hasPrefix("msg:a") }) {
            #expect(msgA2.rectPt.height > 45)
        }

        // 4. Media modal drag vs click: >5pt drag must NOT open modal; <=5pt click opens modal
        var modalOpenCount = 0
        controller.onPresentMediaModal = { items, idx in
            modalOpenCount += 1
            #expect(!items.isEmpty)
            #expect(idx >= 0 && idx < items.count)
        }
        controller.snapToLatest()
        let botSnap = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        if let mmdHit = botSnap.scene.hitRegions.first(where: { $0.id.hasPrefix("mmd-zoom:") }) {
            let p0 = mmdHit.screenCenterPt
            #expect(controller.handlePointerDown(pointPt: p0, clickCount: 1, modifiers: []))
            controller.handlePointerDrag(pointPt: CGPoint(x: p0.x + 20, y: p0.y))
            controller.handlePointerUp(pointPt: CGPoint(x: p0.x + 20, y: p0.y))
            #expect(modalOpenCount == 0)

            #expect(controller.handlePointerDown(pointPt: p0, clickCount: 1, modifiers: []))
            controller.handlePointerUp(pointPt: p0)
            #expect(modalOpenCount == 1)
        }
    }

    @MainActor
    @Test func liveResizeReflowStaysFastAndZeroOverlapAcrossLargeConversation() throws {
        let controller = ZeroKitChatController(machineId: "m1", paneId: "p1", model: nil)
        let longCode = "internal/service/router/handler_" + String(repeating: "segment_", count: 10) + "v2"
        var upserts: [String] = []
        upserts.reserveCapacity(150)

        for idx in 0..<150 {
            let pos = (idx + 1) * 100
            if idx % 3 == 0 {
                let text = "请检查第 \(idx) 轮对话里的长文本与混合英文对齐情况，确保窗口拖拽 resize 时布局缓存和快速换行工作正常。"
                upserts.append(#"{"id":"m\#(idx)","position":"\#(pos)","revision":"1","kind":"user_message","blocks":[{"type":"text","body":{"text":"\#(text)"}}]}"#)
            } else if idx % 10 == 4 {
                let md = "Analysis #\(idx): See [handler](src/handler.swift) and `\(longCode)`.\n\n| Column A | Column B | Notes |\n| :--- | :---: | ---: |\n| item_\(idx) | `val_\(idx)` | Ready for fast table layout caching |\n\n```swift\nlet step\(idx) = \(idx) * 2\n```"
                let escaped = md.replacingOccurrences(of: "\n", with: "\\n")
                upserts.append(#"{"id":"m\#(idx)","position":"\#(pos)","revision":"1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"\#(escaped)"}}]}"#)
            } else {
                let text = "Step \(idx): 针对零卡顿窗口缩放（live resize）做的增量可见窗口重排与 CoreText 段落缓存测试，包含了较长的中文描述与英文标识符 `\(longCode)` 以及更多说明文字来验证折行性能和零重叠布局表现。"
                upserts.append(#"{"id":"m\#(idx)","position":"\#(pos)","revision":"1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"\#(text)"}}]}"#)
            }
        }

        controller.applyPush(.apply(headerJSON: #"{"info":{"title":"ResizePerf"}}"#, upserts: upserts, removed: []))

        let canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: CGSize(width: 960, height: 520)))
        canvas.controller = controller
        controller.canvasView = canvas
        canvas.layoutSubtreeIfNeeded()
        _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)

        // Anchor mid-conversation so both upward/downward anchor drift and message hit stacking are verified.
        controller.isAutoFollow = false
        controller.scroll.snapTo(controller.scroll.maxOffset * 0.6)
        controller.captureScrollAnchor()
        _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)

        let widths: [CGFloat] = [
            920, 880, 840, 790, 740, 690, 640, 590, 540, 490, 440, 400,
            380, 420, 470, 520, 580, 630, 680, 730, 780, 820, 860, 840
        ]
        var samplesMs: [Double] = []
        samplesMs.reserveCapacity(widths.count)

        for w in widths {
            controller.captureScrollAnchor()
            canvas.frame = NSRect(origin: .zero, size: CGSize(width: w, height: 520))
            canvas.layoutSubtreeIfNeeded()
            let snap = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
            samplesMs.append(controller.lastSceneBuildMs)

            let msgRects = snap.scene.hitRegions
                .filter { $0.id.hasPrefix("msg:") }
                .sorted { $0.rectPt.minY < $1.rectPt.minY }
            for i in 1..<msgRects.count {
                #expect(msgRects[i].rectPt.minY >= msgRects[i - 1].rectPt.maxY - 0.5)
            }
        }

        let sorted = samplesMs.sorted()
        let medianMs = sorted[sorted.count / 2]
        let meanMs = samplesMs.reduce(0, +) / Double(samplesMs.count)
        #expect(medianMs < 8.0)
        #expect(meanMs < 8.0)
        #expect(controller.maxAnchorDriftPt < 0.5)
    }

    @MainActor
    @Test func loadEarlierAndLiveStreamingPreserveMomentumAndScaleLinearlyOnLongTimeline() throws {
        let controller = ZeroKitChatController(machineId: "m1", paneId: "p1", model: nil)
        var initialUpserts: [String] = []
        initialUpserts.reserveCapacity(600)

        var posCounter = 100_000
        for g in 0..<120 {
            let workStart = posCounter
            let workEnd = workStart + 30
            initialUpserts.append(#"{"id":"w:\#(g)","position":"\#(workStart)","revision":"1","kind":"work","last_position":"\#(workEnd)","tool_calls":2,"reasoning":1,"files_changed":1,"added_lines":2,"removed_lines":1}"#)
            initialUpserts.append(#"{"id":"t1:\#(g)","position":"\#(workStart + 10)","revision":"1","kind":"tool_call","call_id":"c1_\#(g)","name":"Read","tool_kind":"read","state":"succeeded","summary":"src/file_\#(g).swift"}"#)
            initialUpserts.append(#"{"id":"r1:\#(g)","position":"\#(workStart + 20)","revision":"1","kind":"reasoning","body":{"text":"Reasoning step \#(g)"}}"#)
            initialUpserts.append(#"{"id":"t2:\#(g)","position":"\#(workEnd)","revision":"1","kind":"tool_call","call_id":"c2_\#(g)","name":"Edit","tool_kind":"edit","state":"succeeded","summary":"src/file_\#(g).swift"}"#)
            initialUpserts.append(#"{"id":"m:\#(g)","position":"\#(workEnd + 10)","revision":"1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"Group \#(g) completed cleanly with cached wrapping and fast two-pointer visibleRows."}}]}"#)
            posCounter += 100
        }
        let tailPos = posCounter + 100
        initialUpserts.append(#"{"id":"tail","position":"\#(tailPos)","revision":"1","kind":"assistant_message","streaming":true,"blocks":[{"type":"text","body":{"text":"Initial streaming response chunk."}}]}"#)

        controller.applyPush(.apply(headerJSON: #"{"info":{"title":"LongTimeline"},"has_more":true}"#, upserts: initialUpserts, removed: []))

        let canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: CGSize(width: 720, height: 500)))
        canvas.controller = controller
        controller.canvasView = canvas
        canvas.layoutSubtreeIfNeeded()
        _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)

        // Scroll mid-way with active upward momentum and trigger loadEarlier prepending 80 items above.
        controller.isAutoFollow = false
        controller.scroll.snapTo(600)
        controller.scroll.velocity = -1400
        controller.captureScrollAnchor()
        _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)

        var earlierUpserts: [String] = []
        earlierUpserts.reserveCapacity(80)
        for i in 0..<80 {
            let p = (i + 1) * 500
            earlierUpserts.append(#"{"id":"old:\#(i)","position":"\#(p)","revision":"1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"Historical turn \#(i) prepended above current scroll anchor during upward momentum."}}]}"#)
        }
        controller.applyPush(.apply(headerJSON: #"{"has_more":true}"#, upserts: earlierUpserts, removed: []))
        _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)

        #expect(controller.scroll.velocity < -1200)
        #expect(controller.maxAnchorDriftPt < 0.5)

        // Stream 10 deltas into the tail assistant message and measure total apply + scene build time.
        var streamTimesMs: [Double] = []
        for s in 2...11 {
            let t0 = CACurrentMediaTime()
            let text = String(repeating: "Streaming delta token batch #\(s) with `inline_code_symbol`. ", count: 3)
            controller.applyPush(.apply(
                headerJSON: "{}",
                upserts: [#"{"id":"tail","position":"\#(tailPos)","revision":"\#(s)","kind":"assistant_message","streaming":true,"blocks":[{"type":"text","body":{"text":"\#(text)"}}]}"#],
                removed: []
            ))
            _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
            let dtMs = (CACurrentMediaTime() - t0) * 1000.0
            streamTimesMs.append(dtMs)
        }

        let avgStreamMs = streamTimesMs.reduce(0, +) / Double(streamTimesMs.count)
        #expect(avgStreamMs < 8.0)
        #expect(controller.scroll.velocity < -1200)
    }

    @MainActor
    @Test func userBubbleMixedCJKAndLatinNeverWrapsOutsideBubbleAcrossWidths() throws {
        let controller = ZeroKitChatController(machineId: "m1", paneId: "p1", model: nil)
        let msg1 = "卡顿的原因你找到了吗？是不是还是zerokit实时更新的性能问题？貌似长会话在往上滚动触发加载的时候也会卡顿"
        let msg2 = "我发现当前 pane w11:tF:p1X 现在如果我 resize pane 或者 window 的时候会变得非常卡"
        var mdLines = ["### Bubble Title Check", "- list item with inline `code_token_here`"]
        for i in 3...24 {
            mdLines.append("Line \(i) in markdown user bubble.")
        }
        let msg3 = mdLines.joined(separator: "\n").replacingOccurrences(of: "\n", with: "\\n")

        controller.applyPush(.apply(headerJSON: #"{"info":{"title":"BubbleWrap"}}"#, upserts: [
            #"{"id":"u_cjk_latin","position":"100","revision":"1","kind":"user_message","blocks":[{"type":"text","body":{"text":"\#(msg1)"}}]}"#,
            #"{"id":"u_herdr","position":"200","revision":"1","kind":"user_message","blocks":[{"type":"text","body":{"text":"\#(msg2)"}}]}"#,
            #"{"id":"u_markdown","position":"300","revision":"1","kind":"user_message","blocks":[{"type":"text","body":{"text":"\#(msg3)"}}]}"#
        ], removed: []))

        let canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: CGSize(width: 980, height: 680)))
        canvas.controller = controller
        controller.canvasView = canvas
        canvas.layoutSubtreeIfNeeded()
        controller.isAutoFollow = false
        controller.scroll.snapTo(0)

        let wideSnap = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        if let bubble1 = wideSnap.scene.hitRegions.first(where: { $0.id == "msg:u_cjk_latin" }) {
            let lines1 = controller.selectableLineRectsByBlockID["u_cjk_latin"] ?? []
            #expect(lines1.count == 1)
            #expect(bubble1.rectPt.height < 52)
        } else {
            Issue.record("Missing u_cjk_latin hit region")
        }

        // Expand u_markdown as well so both collapsed previewBlocks and expanded Markdown blocks are checked.
        _ = controller.timeline.toggleItemExpanded("u_markdown")
        for width in stride(from: 340.0, through: 980.0, by: 37.3) {
            canvas.frame = NSRect(origin: .zero, size: CGSize(width: width, height: 680))
            canvas.layoutSubtreeIfNeeded()
            let snap = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
            for id in ["u_cjk_latin", "u_herdr", "u_markdown"] {
                guard let bubble = snap.scene.hitRegions.first(where: { $0.id == "msg:\(id)" }) else {
                    Issue.record("Missing msg:\(id) at width \(width)")
                    continue
                }
                let lineRects = controller.selectableLineRectsByBlockID[id] ?? []
                #expect(!lineRects.isEmpty)
                for lr in lineRects {
                    #expect(lr.minY >= bubble.rectPt.minY + 4)
                    #expect(lr.maxY <= bubble.rectPt.maxY - 4)
                }
            }
        }
    }
    #endif
}
