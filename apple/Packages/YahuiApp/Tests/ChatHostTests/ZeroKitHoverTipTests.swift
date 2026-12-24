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

/// A file link the pointer rests on shows its full path in a label the chat draws: after the delay from the pointer
/// coming onto the link, never before it; gone when the pointer moves off, on a scroll, a click, a key or the window
/// losing key status; always inside the chat's visible area, under the pointer or above it near the bottom.
@Suite("ZeroKit link label", .serialized)
@MainActor
struct ZeroKitHoverTipTests {
    static func answer(_ n: Int, _ text: String) -> (String, String) {
        let pos = String(format: "%02d", n)
        return ("a\(pos)", #"{"id":"a\#(pos)","position":"\#(pos)","revision":"2","turn_id":"t1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"\#(text)"}}]}"#)
    }

    static let short = [answer(1, "See [a.rs](src/a.rs) and [the docs](https://example.com/docs).")]
    static let deep = "some/rather/deeply/nested/folder/of/the/sources/c.rs"
    /// Answers each with a file link, the last one ending on a link with a long path.
    static let long = (1...12).map { answer($0, "Step \($0) reads [file\($0).rs](src/step/file\($0).rs) and moves on to the next part.") }
        + [answer(13, "Last, see [c.rs](\(deep))")]

    @MainActor final class Fixture {
        let model = AppModel(storage: MemoryStorage())
        let controller: ZeroKitChatController
        let canvas: ZeroKitCanvasView
        let session: ChatSession
        let viewport: CGSize
        var t = Date(timeIntervalSince1970: 1_000_000)
        var hits: [HitRegion] = []
        private var stepNow = 10.0

        init(items: [(String, String)], viewport: CGSize = CGSize(width: 720, height: 480), light: Bool = true) throws {
            self.viewport = viewport
            let header = ConversationHeaderValue(conversationId: "c1", agentKind: "example", agentName: "Example", generation: "g1", revision: "2",
                                                 title: "Links", turnsJSON: "[]",
                                                 infoJSON: #"{"title":"Links","cwd":"/Users/example/project"}"#,
                                                 liveJSON: #"{"activity":{"state":"idle"}}"#)
            session = ChatSession(machineId: "box", conversationId: "c1", handle: LinkConversation(header: header, items: items))
            controller = ZeroKitChatController(machineId: "box", paneId: "p1", model: model)
            controller.theme = Theme.system(for: light ? .light : .dark)
            canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: viewport))
            canvas.isLightMode = light
            canvas.controller = controller
            controller.canvasView = canvas
            controller.contentInsetTop = 40
            controller.contentInsetBottom = 90
            session.refresh()
            controller.attach(session: session, launchJSON: nil)
            controller.clock = { [weak self] in self?.t ?? Date() }
            canvas.layoutSubtreeIfNeeded()
            _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
            for _ in 0..<90 {
                _ = controller.step(dt: 1.0 / 60.0, viewportPt: viewport, now: stepNow)
                stepNow += 1.0 / 60.0
            }
            try frame()
        }

        /// One frame; its picture saved as `shot` when the pictures' folder is set.
        func frame(shot: String? = nil) throws {
            let snap = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
            hits = snap.scene.hitRegions
            if let shot { save(snap.image, name: shot) }
        }

        var drawn: (text: String, rectPt: CGRect)? { controller.drawnHoverTip }

        func link(_ url: String) throws -> HitRegion {
            try #require(hits.first { controller.actionLinks[$0.id] == url }, "a link to \(url): \(hits.map(\.id))")
        }

        func hover(_ hit: HitRegion, at pt: CGPoint? = nil) {
            controller.handleHover(id: hit.id, pointerPt: pt ?? CGPoint(x: hit.rectPt.midX, y: hit.rectPt.midY))
        }

        /// Off everything, back onto `hit`, and the delay over: the label shows.
        func show(_ hit: HitRegion, at pt: CGPoint? = nil) throws {
            controller.handleHover(id: nil, pointerPt: nil)
            hover(hit, at: pt)
            t += ZeroKitChatController.hoverTipDelay + 0.01
            try frame()
        }

        /// Scrolls up a few points at a time until a link to a url passing `wanted` sits where a label under its middle
        /// would pass the bottom of the area.
        func linkNearTheBottom(_ wanted: (String) -> Bool) throws -> HitRegion {
            for _ in 0..<40 {
                let a = area
                if let hit = hits.first(where: { h in
                    wanted(controller.actionLinks[h.id] ?? "") && h.rectPt.midY + 18 + 22 > a.maxY + 2 && h.rectPt.maxY < a.maxY
                }) { return hit }
                controller.handleVerticalScroll(deltaY: -3, isPrecise: true, began: true, ended: true, isMomentum: false,
                                                isStatelessPrecise: false, viewportPt: viewport)
                for _ in 0..<30 {
                    _ = controller.step(dt: 1.0 / 60.0, viewportPt: viewport, now: stepNow)
                    stepNow += 1.0 / 60.0
                }
                try frame()
            }
            Issue.record("no link near the bottom")
            throw CancellationError()
        }

        var area: CGRect {
            controller.hoverTipArea(CGRect(origin: .zero, size: viewport))
                .insetBy(dx: ZeroKitChatController.hoverTipMargin, dy: ZeroKitChatController.hoverTipMargin)
        }

        private func save(_ image: CGImage, name: String) {
            guard let dir = ProcessInfo.processInfo.environment["YAHUI_HOVERTIP_SHOTS_DIR"], !dir.isEmpty,
                  let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            let light = controller.theme.appearance == .light
            ctx.setFillColor(light ? CGColor(red: 1, green: 1, blue: 1, alpha: 1) : CGColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard let flat = ctx.makeImage(), let png = ZeroKitRichBlockRasterizer.encodePNG(flat) else { return }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    @Test func aRestingPointerShowsTheFullPathAfterTheDelayAndEachInputHidesIt() throws {
        let f = try Fixture(items: Self.short)
        let file = try f.link("src/a.rs"), web = try f.link("https://example.com/docs")
        let path = "/Users/example/project/src/a.rs"

        f.hover(file)
        try f.frame()
        #expect(f.drawn == nil, "not at once")
        f.t += 0.79
        try f.frame()
        #expect(f.drawn == nil, "not before the delay")
        f.t += 0.02
        try f.frame()
        let shown = try #require(f.drawn, "after the delay")
        #expect(shown.text == path)
        #expect(!f.hits.contains { $0.rectPt == shown.rectPt }, "the label takes no hits")

        // Moving on the link keeps the label where it showed and does not start the wait again.
        f.hover(file, at: CGPoint(x: file.rectPt.minX + 2, y: file.rectPt.midY))
        try f.frame()
        #expect(f.drawn?.rectPt == shown.rectPt)

        // Moving off the link.
        f.controller.handleHover(id: nil, pointerPt: CGPoint(x: 4, y: 4))
        try f.frame()
        #expect(f.drawn == nil, "gone off the link")
        #expect(f.controller.hoverTipKeyMonitor == nil, "no key watch without a label")

        // A link without a label: none, however long the pointer rests.
        f.hover(web)
        f.t += 2
        try f.frame()
        #expect(f.drawn == nil)

        // A scroll.
        try f.show(file)
        #expect(f.drawn?.text == path)
        f.controller.handleVerticalScroll(deltaY: 3, isPrecise: false, began: false, ended: false, isMomentum: false,
                                          isStatelessPrecise: false, viewportPt: f.viewport)
        try f.frame()
        #expect(f.drawn == nil, "gone on a scroll")
        f.t += 2
        try f.frame()
        #expect(f.drawn == nil, "and stays gone while the pointer stays")

        // A click, a right-click.
        try f.show(file)
        #expect(f.drawn != nil)
        _ = f.controller.handlePointerDown(pointPt: CGPoint(x: file.rectPt.midX, y: file.rectPt.midY), clickCount: 1, modifiers: [])
        try f.frame()
        #expect(f.drawn == nil, "gone on a click")
        try f.show(file)
        #expect(f.drawn != nil)
        _ = f.controller.contextMenu(at: CGPoint(x: file.rectPt.midX, y: file.rectPt.midY), hit: file, defaultMenu: nil)
        try f.frame()
        #expect(f.drawn == nil, "gone on a right-click")

        // A key: watched while the label waits or shows, anywhere in the app.
        try f.show(file)
        #expect(f.controller.hoverTipKeyMonitor != nil)

        // The window losing key status.
        f.controller.cancelActiveGestures()
        try f.frame()
        #expect(f.drawn == nil, "gone when the window resigns key")
        #expect(f.controller.hoverTipKeyMonitor == nil)
    }

    /// Placement for a pointer near each edge and corner of the visible area: inside it, under the pointer, above it
    /// where under it does not fit.
    @Test func theFrameStaysInsideTheVisibleAreaNearEachEdge() {
        let area = CGRect(x: 0, y: 40, width: 400, height: 300)
        let inner = area.insetBy(dx: ZeroKitChatController.hoverTipMargin, dy: ZeroKitChatController.hoverTipMargin)
        let size = CGSize(width: 180, height: 22)
        let mid = ZeroKitChatController.hoverTipFrame(size: size, pointer: CGPoint(x: 120, y: 150), area: area)
        #expect(mid == CGRect(x: 112, y: 168, width: 180, height: 22), "under the pointer, starting a little before it")
        let points = [CGPoint(x: 1, y: 150), CGPoint(x: 399, y: 150), CGPoint(x: 200, y: 41), CGPoint(x: 200, y: 339),
                      CGPoint(x: 1, y: 41), CGPoint(x: 399, y: 41), CGPoint(x: 1, y: 339), CGPoint(x: 399, y: 339)]
        for p in points {
            let r = ZeroKitChatController.hoverTipFrame(size: size, pointer: p, area: area)
            #expect(inner.contains(r), "\(p): \(r)")
            if p.y > 300 { #expect(r.maxY <= p.y, "flipped above near the bottom: \(p)") } else { #expect(r.minY > p.y, "under: \(p)") }
        }
    }

    /// In a narrow chat, a long path near the bottom right: cut in the middle, flipped above the pointer, inside the
    /// area above the message box; a link at the top left: under the pointer, inside the area.
    @Test func theLabelOfARealLinkStaysInsideTheChat() throws {
        let f = try Fixture(items: Self.long, viewport: CGSize(width: 340, height: 420))
        let last = try f.linkNearTheBottom { $0 == Self.deep }
        let pt = CGPoint(x: last.rectPt.maxX - 1, y: last.rectPt.midY)
        try f.show(last, at: pt)
        let below = try #require(f.drawn)
        #expect(f.area.contains(below.rectPt), "\(below.rectPt) in \(f.area)")
        #expect(below.rectPt.maxY <= pt.y)
        #expect(below.text.hasPrefix("/Users/example/") && below.text.hasSuffix("/c.rs") && below.text.contains("…"), "\(below.text)")

        let top = try Fixture(items: Self.short, viewport: CGSize(width: 340, height: 420))
        let file = try top.link("src/a.rs")
        let at = CGPoint(x: file.rectPt.minX + 1, y: file.rectPt.midY)
        try top.show(file, at: at)
        let drawn = try #require(top.drawn)
        #expect(top.area.contains(drawn.rectPt), "\(drawn.rectPt) in \(top.area)")
        #expect(drawn.rectPt.minY > at.y)
    }

    /// Pictures, light and dark: the label under a link in mid-chat, and above a link near the bottom.
    @Test(arguments: [true, false])
    func pictures(light: Bool) throws {
        let mode = light ? "light" : "dark"
        let f = try Fixture(items: Self.long, light: light)
        let vpMid = f.viewport.height / 2
        let files = f.hits.filter { (f.controller.actionLinks[$0.id] ?? "").hasPrefix("src/step/") }
        let mid = try #require(files.min { abs($0.rectPt.midY - vpMid) < abs($1.rectPt.midY - vpMid) })
        try f.show(mid)
        try f.frame(shot: "label-mid-\(mode)")
        #expect(f.drawn != nil)
        let last = try f.linkNearTheBottom { $0.hasPrefix("src/step/") || $0 == Self.deep }
        try f.show(last)
        try f.frame(shot: "label-bottom-\(mode)")
        let drawn = try #require(f.drawn)
        #expect(drawn.rectPt.maxY <= last.rectPt.midY)
    }
}
#endif
