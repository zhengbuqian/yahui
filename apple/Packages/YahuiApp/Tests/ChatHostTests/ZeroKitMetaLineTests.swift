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

/// The line under a message (its time, its turn's usage, its copy button) shows with a pointer only while the pointer
/// is over the message, the line included; its place is kept, so nothing moves. It goes when the pointer leaves, the
/// window resigns key or a drag selection runs, and a pressed copy button keeps it while its check shows. On touch it
/// always shows.
@Suite("ZeroKit message meta line", .serialized)
@MainActor
struct ZeroKitMetaLineTests {
    static func user(_ id: String, _ pos: Int, _ turn: String, _ text: String, delivery: String? = nil) -> (String, String) {
        let d = delivery.map { #","delivery":"\#($0)""# } ?? ""
        return (id, #"{"id":"\#(id)","position":"\#(pos)","revision":"2","turn_id":"\#(turn)","created_at":"2000-01-01T10:42:00Z","kind":"user_message","blocks":[{"type":"text","body":{"text":"\#(text)"}}]\#(d)}"#)
    }

    static func answer(_ id: String, _ pos: Int, _ turn: String, _ text: String) -> (String, String) {
        (id, #"{"id":"\#(id)","position":"\#(pos)","revision":"2","turn_id":"\#(turn)","created_at":"2000-01-01T10:43:00Z","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"\#(text)"}}]}"#)
    }

    static func turn(_ id: String, _ pos: Int, usage: Bool = false) -> String {
        let u = usage ? #","usage":{"input_tokens":9000,"output_tokens":1200,"cost":{"amount":0.21,"currency":"USD"}}"# : ""
        return #"{"id":"\#(id)","position":"\#(pos)","revision":"2","state":"ended","outcome":"completed","started_at":"2000-01-01T10:40:00Z"\#(u)}"#
    }

    static let items = [
        user("u1", 100, "t1", "Check the nightly build"),
        answer("a1", 110, "t1", "The nightly build passes; the flaky test was retried once."),
        user("u2", 200, "t2", "Also look at the release notes", delivery: "steer"),
        answer("a2", 210, "t2", "The release notes list every change of the week."),
    ]
    static let turns = [turn("t1", 100, usage: true), turn("t2", 200)]
    static let long = (1...8).flatMap { n in
        [user("u\(n)", n * 100, "t\(n)", "Question \(n) about the build"),
         answer("a\(n)", n * 100 + 10, "t\(n)", "Answer \(n): the build passes and the tests are green on every machine.")]
    }

    @MainActor final class Fixture {
        let model = AppModel(storage: MemoryStorage())
        let controller: ZeroKitChatController
        let canvas: ZeroKitCanvasView
        let session: ChatSession
        let viewport: CGSize
        var t = Date(timeIntervalSince1970: 1_000_000)
        var hits: [HitRegion] = []
        var glyphs: [GlyphInstanceGPU] = []
        private var stepNow = 10.0

        init(items: [(String, String)] = ZeroKitMetaLineTests.items, turns: [String] = ZeroKitMetaLineTests.turns,
             times: Bool = true, copy: Bool = true, touch: Bool = false, light: Bool = true,
             viewport: CGSize = CGSize(width: 720, height: 520)) throws {
            self.viewport = viewport
            let header = ConversationHeaderValue(conversationId: "c1", agentKind: "example", agentName: "Example", generation: "g1", revision: "2",
                                                 title: "Meta", turnsJSON: "[" + turns.joined(separator: ",") + "]",
                                                 infoJSON: #"{"title":"Meta","cwd":"/Users/example/project"}"#,
                                                 liveJSON: #"{"activity":{"state":"idle"}}"#)
            session = ChatSession(machineId: "m1", conversationId: "c1", handle: LinkConversation(header: header, items: items))
            controller = ZeroKitChatController(machineId: "m1", paneId: "p1", model: model)
            controller.theme = Theme.system(for: light ? .light : .dark)
            controller.showMessageTimes = times
            controller.showCopyFinal = copy
            if touch { controller.inputIdiom = .touch }
            canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: viewport))
            canvas.isLightMode = light
            canvas.controller = controller
            controller.canvasView = canvas
            controller.clock = { [weak self] in self?.t ?? Date() }
            session.refresh()
            controller.attach(session: session, launchJSON: nil)
            canvas.layoutSubtreeIfNeeded()
            _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
            for _ in 0..<90 { step() }
            controller.isAutoFollow = false
            controller.scroll.snapTo(0)
            try frame()
        }

        func step() {
            _ = controller.step(dt: 1.0 / 60.0, viewportPt: viewport, now: stepNow)
            stepNow += 1.0 / 60.0
        }

        /// One frame; its picture saved as `shot` when `YAHUI_METALINE_SHOTS_DIR` is set.
        func frame(shot: String? = nil) throws {
            let snap = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
            hits = snap.scene.hitRegions
            glyphs = Array(snap.scene.layerGlyphs.joined().joined())
            if let shot { save(snap.image, name: shot) }
        }

        /// Frames until every fade has ended: one to take the pointer's message, one for content that moved under it,
        /// then the fade's time.
        func settle() throws {
            try frame()
            try frame()
            t += ZeroKitMetaLineFade.duration + 0.01
            try frame()
        }

        func hit(_ id: String) throws -> HitRegion { try #require(hits.first { $0.id == id }, "\(id) in \(hits.map(\.id))") }
        func line(_ id: String) throws -> ZeroKitDrawnMetaLine { try #require(controller.drawnMetaLines.first { $0.rowId == id }, "\(id)'s meta line") }
        func opacity(_ id: String) throws -> Float { try line(id).opacity }

        /// The glyphs drawn (not fully transparent) inside `rectPt`.
        func glyphCount(in rectPt: CGRect) -> Int {
            let band = CGRect(x: rectPt.minX * 2, y: rectPt.minY * 2, width: rectPt.width * 2, height: rectPt.height * 2)
            return glyphs.filter { g in
                g.color.w > 0.01 && band.contains(CGPoint(x: CGFloat(g.rect.x + g.rect.z / 2), y: CGFloat(g.rect.y + g.rect.w / 2)))
            }.count
        }

        func hover(_ pt: CGPoint) { controller.handleHover(id: canvas.lastScene?.hitTest(pointPt: pt)?.id, pointerPt: pt) }

        /// The rows' places and every hit region's frame, to compare two states.
        var layout: [String] {
            controller.rowsOnScreenForTesting().map { "\($0.id) \($0.screenTop) \($0.height)" }
                + hits.map { "\($0.id) \($0.rectPt)" }.sorted()
        }

        private func save(_ image: CGImage, name: String) {
            guard let dir = ProcessInfo.processInfo.environment["YAHUI_METALINE_SHOTS_DIR"], !dir.isEmpty,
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

    /// Without the pointer no line draws a glyph; over an answer, over its line (its copy button) and over a user
    /// message, that message's line fades in and the others stay hidden; a tagged message keeps its tag and gains its
    /// time. The rows and every hit region are the same in both states. Before: every line was always drawn.
    @Test func theLineShowsOnlyWhileThePointerIsOverItsMessage() throws {
        let f = try Fixture()
        for id in ["u1", "a1", "u2", "a2"] {
            #expect(try f.opacity(id) == 0, "\(id): hidden without the pointer")
        }
        for id in ["u1", "a1", "a2"] {
            #expect(f.glyphCount(in: try f.line(id).line) == 0, "\(id): no glyph of its line")
        }
        let tagOnly = f.glyphCount(in: try f.line("u2").line)
        #expect(tagOnly > 0, "the steer tag stays")
        _ = try f.hit("copy:ans:a1")
        let hidden = f.layout

        // Over the answer's text.
        let a1 = try f.line("a1")
        f.hover(CGPoint(x: a1.frame.midX, y: a1.frame.minY + 10))
        try f.frame()
        #expect(f.controller.metaLinesFading, "a fade runs")
        f.t += ZeroKitMetaLineFade.duration / 2
        try f.frame()
        let mid = try f.opacity("a1")
        #expect(mid > 0.2 && mid < 0.8, "half way: \(mid)")
        f.t += ZeroKitMetaLineFade.duration
        try f.frame()
        #expect(try f.opacity("a1") == 1)
        #expect(!f.controller.metaLinesFading, "no frames once the fade has ended")
        #expect(f.glyphCount(in: try f.line("a1").line) > 0, "its time, usage and copy button")
        for id in ["u1", "u2", "a2"] { #expect(try f.opacity(id) == 0, "\(id) stays hidden") }
        #expect(f.layout == hidden, "nothing moves")

        // Over its copy button: the line stays, the button takes the hit.
        let copy = try f.hit("copy:ans:a1")
        let onCopy = CGPoint(x: copy.rectPt.midX, y: copy.rectPt.midY)
        #expect(f.canvas.lastScene?.hitTest(pointPt: onCopy)?.id == "copy:ans:a1")
        f.hover(onCopy)
        try f.settle()
        #expect(try f.opacity("a1") == 1)

        // Over a user message: its time; the answer's line goes.
        let u1 = try f.line("u1")
        f.hover(CGPoint(x: u1.frame.maxX - 20, y: u1.frame.minY + 10))
        try f.settle()
        #expect(try f.opacity("u1") == 1)
        #expect(try f.opacity("a1") == 0)
        #expect(f.glyphCount(in: try f.line("u1").line) > 0)
        #expect(f.glyphCount(in: try f.line("a1").line) == 0)

        // Over the tagged message: the tag and its time.
        let u2 = try f.line("u2")
        f.hover(CGPoint(x: u2.frame.maxX - 20, y: u2.frame.minY + 10))
        try f.settle()
        #expect(try f.opacity("u2") == 1)
        #expect(f.glyphCount(in: try f.line("u2").line) > tagOnly, "the time joins the tag")
        #expect(f.layout == hidden, "nothing moves")
    }

    /// The pointer leaving the chat, the window resigning key and a drag selection hide the line; the pointer moving
    /// again shows it. Before: the line was always drawn.
    @Test func leavingResigningAndADragSelectionHideTheLine() throws {
        let f = try Fixture()
        let a1 = try f.line("a1")
        let over = CGPoint(x: a1.frame.midX, y: a1.frame.minY + 10)
        f.hover(over)
        try f.settle()
        #expect(try f.opacity("a1") == 1)

        f.controller.handleHover(id: nil, pointerPt: nil)
        try f.settle()
        #expect(try f.opacity("a1") == 0, "the pointer left")

        f.hover(over)
        try f.settle()
        #expect(try f.opacity("a1") == 1)
        f.controller.cancelActiveGestures()
        try f.settle()
        #expect(try f.opacity("a1") == 0, "the window resigned key")
        f.hover(CGPoint(x: over.x + 1, y: over.y))
        try f.settle()
        #expect(try f.opacity("a1") == 1, "the pointer moved again")

        let text = try #require(f.controller.textSelection.lines.first { $0.blockID == "a1" })
        let start = CGPoint(x: text.rectPt.minX + 2, y: text.rectPt.midY)
        #expect(f.controller.handlePointerDown(pointPt: start, clickCount: 1, modifiers: []))
        try f.settle()
        #expect(try f.opacity("a1") == 1, "a press alone keeps it")
        f.controller.handlePointerDrag(pointPt: CGPoint(x: text.rectPt.minX + 120, y: text.rectPt.midY))
        f.controller.handleHover(id: nil, pointerPt: CGPoint(x: text.rectPt.minX + 120, y: text.rectPt.midY))
        try f.settle()
        #expect(try f.opacity("a1") == 0, "a drag selection runs")
        f.controller.handlePointerUp(pointPt: CGPoint(x: text.rectPt.minX + 120, y: text.rectPt.midY))
        try f.settle()
        #expect(try f.opacity("a1") == 1, "the selection ended under the pointer")
    }

    /// Content scrolled under a resting pointer moves the line to the message now under it. Before: every line was
    /// always drawn.
    @Test func contentScrolledUnderARestingPointerMovesTheLine() throws {
        let f = try Fixture(items: Self.long, turns: (1...8).map { Self.turn("t\($0)", $0 * 100) }, viewport: CGSize(width: 720, height: 420))
        let a1 = try f.line("a1"), a2 = try f.line("a2")
        let pt = CGPoint(x: a1.frame.midX, y: a1.frame.midY)
        f.hover(pt)
        try f.settle()
        #expect(try f.opacity("a1") == 1)

        // By as far as the next answer is below: it comes under the pointer.
        f.controller.handleVerticalScroll(deltaY: Float(a2.frame.minY - a1.frame.minY), isPrecise: true, began: true, ended: true, isMomentum: false,
                                          isStatelessPrecise: false, viewportPt: f.viewport)
        for _ in 0..<60 { f.step() }
        try f.settle()
        let under = f.controller.drawnMetaLines.last { $0.frame.contains(pt) }
        let now = try #require(under, "a message under the pointer after the scroll")
        #expect(now.rowId != "a1", "the content moved")
        #expect(now.opacity == 1, "\(now.rowId) shows its line")
        #expect(f.controller.drawnMetaLines.filter { $0.opacity > 0 }.map(\.rowId) == [now.rowId], "only that one")
    }

    /// Message times off: the answer's line holds the usage and the copy button, a user message has none; Copy off:
    /// no button; both off: a line only for the usage. Each hidden until the pointer comes. Before: the lines were
    /// always drawn.
    @Test func theSettingsDecideWhatTheLineHolds() throws {
        let noTimes = try Fixture(times: false)
        #expect(noTimes.controller.drawnMetaLines.map(\.rowId) == ["a1", "a2"], "no user message has a line")
        _ = try noTimes.hit("copy:ans:a2")
        let a2 = try noTimes.line("a2")
        #expect(a2.opacity == 0 && noTimes.glyphCount(in: a2.line) == 0, "hidden without the pointer")
        noTimes.hover(CGPoint(x: a2.frame.midX, y: a2.frame.minY + 10))
        try noTimes.settle()
        #expect(try noTimes.opacity("a2") == 1)
        #expect(abs(try noTimes.hit("copy:ans:a2").rectPt.minX - a2.line.minX) < 0.5, "the button leads the line: no time")

        let noCopy = try Fixture(copy: false)
        #expect(!noCopy.hits.contains { $0.id.hasPrefix("copy:ans:") }, "no copy button")
        let line = try noCopy.line("a2")
        #expect(line.opacity == 0 && noCopy.glyphCount(in: line.line) == 0, "hidden without the pointer")
        noCopy.hover(CGPoint(x: line.frame.midX, y: line.frame.minY + 10))
        try noCopy.settle()
        #expect(noCopy.glyphCount(in: line.line) > 0, "its time")

        let neither = try Fixture(times: false, copy: false)
        #expect(neither.controller.drawnMetaLines.map(\.rowId) == ["a1"], "only the answer with its turn's usage")
    }

    /// A pressed copy button keeps its line, with its check, after the pointer leaves, until the check ends.
    /// Before: the line was always drawn.
    @Test func aPressedCopyButtonKeepsTheLineUntilItsCheckEnds() throws {
        let f = try Fixture()
        let copy = try f.hit("copy:ans:a1")
        f.hover(CGPoint(x: copy.rectPt.midX, y: copy.rectPt.midY))
        try f.settle()
        f.controller.handleAction(id: "copy:ans:a1", pointPt: CGPoint(x: copy.rectPt.midX, y: copy.rectPt.midY), modifiers: [], clickCount: 1)
        f.controller.handleHover(id: nil, pointerPt: nil)
        try f.settle()
        #expect(try f.opacity("a1") == 1, "the check shows")
        #expect(f.glyphCount(in: copy.rectPt) > 0, "the check is drawn")

        _ = f.controller.step(dt: 1.0 / 60.0, viewportPt: f.viewport, now: CACurrentMediaTime() + 5)
        try f.settle()
        #expect(try f.opacity("a1") == 0, "gone with the check")
    }

    /// Touch has no hover: every line shows, as before.
    @Test func onTouchEveryLineShows() throws {
        let f = try Fixture(touch: true)
        for id in ["u1", "a1", "u2", "a2"] { #expect(try f.opacity(id) == 1, "\(id)") }
        #expect(f.glyphCount(in: try f.line("a1").line) > 0)
    }

    /// Pictures, light and dark: nothing hovered, the answer hovered, the user message hovered, the tagged one hovered.
    @Test(arguments: [true, false])
    func pictures(light: Bool) throws {
        let mode = light ? "light" : "dark"
        let f = try Fixture(light: light)
        try f.frame(shot: "meta-none-\(mode)")
        for id in ["a1", "u1", "u2"] {
            let l = try f.line(id)
            f.hover(CGPoint(x: l.frame.maxX - 30, y: l.frame.minY + 10))
            try f.settle()
            try f.frame(shot: "meta-\(id)-\(mode)")
            #expect(try f.opacity(id) == 1)
        }
    }
}
#endif
