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

/// The space between entries: an entry ends where its content ends, or where the meta line kept under it ends (its
/// place is kept whether or not it shows); one gap follows (a little more where a new turn's message comes); the last
/// entry ends one end gap above the message box or the live rows. Touch has its own gaps.
@Suite("ZeroKit space between entries", .serialized)
@MainActor
struct ZeroKitEntrySpacingTests {
    static let gap = Float(DesignTokens.Spacing.entryGap)
    static let turnGap = Float(DesignTokens.Spacing.entryTurnGap)
    static let endGap = Float(DesignTokens.Spacing.entryEndGap)
    static let touchGap = Float(DesignTokens.Spacing.entryGapTouch)
    static let touchTurnGap = Float(DesignTokens.Spacing.entryTurnGapTouch)
    static let touchEndGap = Float(DesignTokens.Spacing.entryEndGapTouch)

    static func item(_ id: String, _ pos: Int, _ turn: String, _ rest: String) -> (String, String) {
        (id, #"{"id":"\#(id)","position":"\#(pos)","revision":"2","turn_id":"\#(turn)",\#(rest)}"#)
    }

    static func user(_ id: String, _ pos: Int, _ turn: String, _ text: String) -> (String, String) {
        item(id, pos, turn, #""created_at":"2000-01-01T10:42:00Z","kind":"user_message","blocks":[{"type":"text","body":{"text":"\#(text)"}}]"#)
    }

    static func answer(_ id: String, _ pos: Int, _ turn: String, _ text: String, streaming: Bool = false) -> (String, String) {
        item(id, pos, turn, #""created_at":"2000-01-01T10:43:00Z","kind":"assistant_message","streaming":\#(streaming),"blocks":[{"type":"text","body":{"text":"\#(text)"}}]"#)
    }

    static func work(_ id: String, _ pos: Int, _ turn: String, last: Int, tools: Int, files: Int = 0) -> (String, String) {
        item(id, pos, turn, #""kind":"work","last_position":"\#(last)","tool_calls":\#(tools),"files_changed":\#(files),"duration_ms":4000"#)
    }

    static func turn(_ id: String, _ pos: Int, running: Bool = false) -> String {
        let state = running ? #""state":"running""# : #""state":"ended","outcome":"completed""#
        return #"{"id":"\#(id)","position":"\#(pos)","revision":"2",\#(state),"started_at":"2000-01-01T10:40:00Z"}"#
    }

    /// Three turns: a short one; one with two steps, an answer with a list and its two edited files; one with a step
    /// and a short answer, last.
    static func items(lastStreaming: Bool = false) -> [(String, String)] {
        [
            user("u0", 10, "t0", "Where does the loader read its settings?"),
            answer("a0", 20, "t0", "From the file named in the environment, else from the built-in defaults."),
            user("u1", 100, "t1", "Tidy the config loader and keep the defaults"),
            work("w:1", 200, "t1", last: 310, tools: 2, files: 2),
            item("i2", 300, "t1", #""kind":"tool_call","call_id":"c2","name":"Read","tool_kind":"read","state":"succeeded","summary":"src/config.swift""#),
            item("i3", 310, "t1", #""kind":"tool_call","call_id":"c3","name":"Edit","tool_kind":"edit","state":"succeeded","summary":"src/config.swift","display":{"type":"diff","files":[{"path":"src/config.swift","op":"modify","added":12,"removed":4},{"path":"src/defaults.swift","op":"modify","added":3,"removed":1}]},"duration_ms":40"#),
            answer("a1", 400, "t1", #"The loader now reads the file once:\n\n- the defaults come first\n- the file overrides them\n- unknown keys are reported"#),
            user("u2", 500, "t2", "Run the tests too"),
            work("w:2", 600, "t2", last: 610, tools: 1),
            item("i6", 610, "t2", #""kind":"tool_call","call_id":"c6","name":"Bash","tool_kind":"execute","state":"succeeded","summary":"swift test""#),
            answer("a2", 700, "t2", "All 42 tests pass.", streaming: lastStreaming),
        ]
    }

    static let plan = #"{"kind":"todo","entries":[{"content":"Read the loader","status":"completed"},{"content":"Run the tests","status":"in_progress","active_form":"Running the tests"}]}"#

    @MainActor final class Fixture {
        let model = AppModel(storage: MemoryStorage())
        let controller: ZeroKitChatController
        let canvas: ZeroKitCanvasView
        let session: ChatSession
        let viewport: CGSize
        let touch: Bool
        var t = Date(timeIntervalSince1970: 1_000_000)
        var hits: [HitRegion] = []
        private var stepNow = 10.0

        /// `working`: the last turn runs (its answer written, the working line under it); `dock`: a plan over the box.
        init(working: Bool = false, dock: Bool = false, streaming: Bool = false, times: Bool = true, touch: Bool = false,
             light: Bool = true, viewport: CGSize = CGSize(width: 720, height: 560)) throws {
            self.viewport = viewport
            self.touch = touch
            let since = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-6))
            var live = [working || streaming ? #""activity":{"state":"working","since":"\#(since)"}"# : #""activity":{"state":"idle"}"#]
            if dock { live.append(#""plan":\#(ZeroKitEntrySpacingTests.plan)"#) }
            let turns = [ZeroKitEntrySpacingTests.turn("t0", 10), ZeroKitEntrySpacingTests.turn("t1", 100),
                         ZeroKitEntrySpacingTests.turn("t2", 500, running: working || streaming)]
            let header = ConversationHeaderValue(conversationId: "c1", agentKind: "example", agentName: "Example", generation: "g1", revision: "2",
                                                 title: "Spacing", turnsJSON: "[" + turns.joined(separator: ",") + "]",
                                                 infoJSON: #"{"title":"Spacing","cwd":"/Users/example/project"}"#,
                                                 liveJSON: "{" + live.joined(separator: ",") + "}")
            session = ChatSession(machineId: "m1", conversationId: "c1",
                                  handle: LinkConversation(header: header, items: ZeroKitEntrySpacingTests.items(lastStreaming: streaming)))
            controller = ZeroKitChatController(machineId: "m1", paneId: "p1", model: model)
            controller.theme = Theme.system(for: light ? .light : .dark)
            controller.showMessageTimes = times
            controller.showCopyFinal = true
            if touch {
                controller.inputIdiom = .touch
                controller.contentInsetBottom = Self.touchBox
            }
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
            try frame()
        }

        /// What lies over the bottom on touch: the message box and the home indicator's band.
        static let touchBox: Float = 92

        func step() {
            _ = controller.step(dt: 1.0 / 60.0, viewportPt: viewport, now: stepNow)
            stepNow += 1.0 / 60.0
        }

        /// One frame; its picture saved as `shot` when `YAHUI_SPACING_SHOTS_DIR` is set.
        func frame(shot: String? = nil) throws {
            let snap = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
            hits = snap.scene.hitRegions
            if let shot { save(snap.image, name: shot) }
        }

        func hit(_ id: String) throws -> HitRegion { try #require(hits.first { $0.id == id }, "\(id) in \(hits.map(\.id))") }
        func line(_ id: String) throws -> ZeroKitDrawnMetaLine {
            try #require(controller.drawnMetaLines.first { $0.rowId == id }, "\(id)'s meta line")
        }
        func row(_ id: String) throws -> (top: Float, bottom: Float, alpha: Float) {
            try #require(controller.rowReadingForTesting(id), "row \(id)")
        }

        /// The bottom of the text drawn for row `id`.
        func textEnd(_ id: String) throws -> Float {
            Float(try #require(controller.textSelection.lines.filter { $0.blockID == id }.map(\.rectPt.maxY).max(), "\(id)'s text"))
        }

        /// The end of what row `id` draws above its meta line: its bubble, else its text, else the row.
        func contentEnd(_ id: String) throws -> Float {
            if let bubble = hits.first(where: { $0.id == "msg:\(id)" && $0.role == .group }), id.hasPrefix("u") { return Float(bubble.rectPt.maxY) }
            if controller.textSelection.lines.contains(where: { $0.blockID == id }) { return try textEnd(id) }
            return try row(id).bottom
        }

        /// From the end of row `id`'s meta line (else its row) to the top of the row `next`.
        func gap(after id: String, to next: String) throws -> Float {
            let line = controller.drawnMetaLines.first { $0.rowId == id }
            let end = try line.map { Float($0.line.maxY) } ?? row(id).bottom
            return try row(next).top - end
        }

        func hover(_ pt: CGPoint) { controller.handleHover(id: canvas.lastScene?.hitTest(pointPt: pt)?.id, pointerPt: pt) }

        /// Every row's place and every hit region's frame, to compare two states.
        var layout: [String] {
            controller.rowsOnScreenForTesting().map { "\($0.id) \($0.screenTop) \($0.height)" } + hits.map { "\($0.id) \($0.rectPt)" }.sorted()
        }

        /// Each pair of rows on screen: content end → next top, the meta line's end → next top, row end → next top;
        /// then the last row's end to what lies under it.
        func map() throws -> [String] {
            let rows = controller.rowsOnScreenForTesting()
            var out: [String] = []
            for (a, b) in zip(rows, rows.dropFirst()) {
                let line = controller.drawnMetaLines.first { $0.rowId == a.id }
                let content = try contentEnd(a.id)
                out.append("\(a.id) → \(b.id): content→next \(b.screenTop - content), line \(line.map { "\(Float($0.line.minY) - content)+\(Float($0.line.height))" } ?? "none"), "
                           + "line→next \(line.map { b.screenTop - Float($0.line.maxY) } ?? .nan), row end→next \(b.screenTop - a.screenTop - a.height)")
            }
            if let last = rows.last {
                let under = Float(viewport.height) - (touch ? Self.touchBox : 0)
                let dock = hits.first { $0.id.hasPrefix("live-toggle:") }.map { Float($0.rectPt.minY) }
                out.append("\(last.id) end: content→bottom \(under - (try contentEnd(last.id))), row end→bottom \(under - last.screenTop - last.height)"
                           + (dock.map { ", row end→dock \($0 - last.screenTop - last.height)" } ?? ""))
            }
            return out
        }

        /// The picture with what lies under the content drawn in: on the Mac the message box under the canvas (the
        /// box's stack has 4 points above it), on touch the box over the canvas's bottom.
        private func save(_ image: CGImage, name: String) {
            guard let dir = ProcessInfo.processInfo.environment["YAHUI_SPACING_SHOTS_DIR"], !dir.isEmpty else { return }
            let s = CGFloat(image.height) / viewport.height
            let below = touch ? 0 : (4 + 52 + 10) * s
            guard let ctx = CGContext(data: nil, width: image.width, height: image.height + Int(below), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            let light = controller.theme.appearance == .light
            ctx.setFillColor(light ? CGColor(red: 1, green: 1, blue: 1, alpha: 1) : CGColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height + Int(below)))
            ctx.draw(image, in: CGRect(x: 0, y: below, width: CGFloat(image.width), height: CGFloat(image.height)))
            let side = (touch ? 12 : 24) * s
            let box = touch
                ? CGRect(x: side, y: 34 * s, width: CGFloat(image.width) - 2 * side, height: (CGFloat(Self.touchBox) - 34 - 4) * s)
                : CGRect(x: side, y: 10 * s, width: CGFloat(image.width) - 2 * side, height: 52 * s)
            ctx.addPath(CGPath(roundedRect: box, cornerWidth: 14 * s, cornerHeight: 14 * s, transform: nil))
            ctx.setFillColor(light ? CGColor(red: 0.97, green: 0.97, blue: 0.98, alpha: 1) : CGColor(red: 0.17, green: 0.17, blue: 0.19, alpha: 1))
            ctx.setStrokeColor(light ? CGColor(red: 0.82, green: 0.82, blue: 0.85, alpha: 1) : CGColor(red: 0.3, green: 0.3, blue: 0.33, alpha: 1))
            ctx.setLineWidth(1 * s)
            ctx.drawPath(using: .fillStroke)
            guard let flat = ctx.makeImage(), let png = ZeroKitRichBlockRasterizer.encodePNG(flat) else { return }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    static func near(_ value: Float, _ want: Float, _ what: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(abs(value - want) < 0.01, "\(what): \(value), want \(want)", sourceLocation: sourceLocation)
    }

    /// An answer ends with its meta line, and one gap follows to the next entry of its turn (its edited files), a turn
    /// gap to the next turn's message. The line hugs the text, and the pointer over the answer shows it without moving
    /// any row or hit region. Before: 9 points under the line plus a 10 point gap, whatever followed.
    @Test func anAnswerEndsWithItsLineThenOneGap() throws {
        let f = try Fixture(viewport: CGSize(width: 720, height: 900))
        print(try f.map().joined(separator: "\n"))
        let a1 = try f.line("a1")
        Self.near(try f.row("a1").bottom, Float(a1.line.maxY), "the row ends with its line")
        let hug = Float(a1.line.minY) - (try f.textEnd("a1"))
        #expect(hug < 7, "the line hugs the text: \(hug)")
        Self.near(try f.gap(after: "a1", to: "changes:t1"), Self.gap, "a1 → its edited files")
        Self.near(try f.gap(after: "a0", to: "u1"), Self.turnGap, "a0 → the next turn's message")

        let resting = f.layout
        f.hover(CGPoint(x: a1.frame.midX, y: a1.frame.minY + 8))
        try f.frame()
        f.t += ZeroKitMetaLineFade.duration + 0.01
        try f.frame()
        #expect(try f.line("a1").opacity == 1, "the line shows")
        #expect(f.layout == resting, "nothing moves")
        f.controller.handleHover(id: nil, pointerPt: nil)
        try f.frame()
        f.t += ZeroKitMetaLineFade.duration + 0.01
        try f.frame()
        #expect(try f.line("a1").opacity == 0)
        #expect(f.layout == resting, "nothing moves")
    }

    /// The answer the agent still works under: its line's place, then one gap to the working line. Before: 19 points.
    @Test func anAnswerAboveTheWorkingLine() throws {
        let f = try Fixture(working: true, viewport: CGSize(width: 720, height: 900))
        print(try f.map().joined(separator: "\n"))
        Self.near(try f.gap(after: "a2", to: "working"), Self.gap, "a2 → the working line")
    }

    /// A user's bubble ends with its time line, then one gap to the summary of its turn's steps; with times off it ends
    /// with the bubble. Before: a 10 point gap after an 18 point line, and the same gap after a bare bubble.
    @Test func aUserBubbleEndsWithItsLineThenOneGap() throws {
        let f = try Fixture(viewport: CGSize(width: 720, height: 900))
        let bubble = try f.hit("msg:u1")
        let line = try f.line("u1")
        Self.near(try f.row("u1").bottom, Float(line.line.maxY), "the row ends with its line")
        #expect(Float(line.line.minY - bubble.rectPt.maxY) < 5, "the line hugs the bubble")
        Self.near(try f.gap(after: "u1", to: "w:1"), Self.gap, "u1 → its steps")

        let bare = try Fixture(times: false, viewport: CGSize(width: 720, height: 900))
        Self.near(try bare.row("u1").bottom, Float(try bare.hit("msg:u1").rectPt.maxY), "no line: the row ends with the bubble")
        Self.near(try bare.gap(after: "u1", to: "w:1"), Self.gap, "no line: u1 → its steps")
    }

    /// At the end, following: the last answer's line, then the end gap to the view's bottom (the message box's stack
    /// starts there) or to the live rows. Before: 9 + 10 + 24 points to the bottom, 10 + 24 to the rows.
    @Test func theEndIsOneGapOverTheBoxAndTheDock() throws {
        let f = try Fixture()
        print(try f.map().joined(separator: "\n"))
        #expect(f.controller.isAutoFollow)
        let bottom = Float(f.viewport.height)
        Self.near(bottom - Float(try f.line("a2").line.maxY), Self.endGap, "a2's line → the bottom")
        Self.near(bottom - (try f.row("a2").bottom), Self.endGap, "a2 → the bottom")

        let docked = try Fixture(working: true, dock: true)
        print(try docked.map().joined(separator: "\n"))
        let dockTop = Float(try docked.hit("live-toggle:plan").rectPt.minY)
        Self.near(dockTop - (try docked.row("working").bottom), Self.endGap, "the working line → the live rows")
    }

    /// A streaming answer keeps its line's place under its text, so the line taking it when the text ends moves
    /// nothing. Before: the streaming answer was 6 points shorter.
    @Test func aStreamingAnswerKeepsItsLinesPlace() throws {
        let streaming = try Fixture(streaming: true, viewport: CGSize(width: 720, height: 900))
        let ended = try Fixture(working: true, viewport: CGSize(width: 720, height: 900))
        let s = try streaming.row("a2"), e = try ended.row("a2")
        Self.near(s.bottom - s.top, e.bottom - e.top, "streaming, against ended")
    }

    /// Touch shows every line and has its own gaps. An answer's line keeps the lower half of its copy button's finger
    /// sized target, so the card under it leaves the target whole. Before: 9 points under the line plus 10, and 34
    /// points at the end.
    @Test func touchHasItsOwnGaps() throws {
        let f = try Fixture(touch: true, viewport: CGSize(width: 390, height: 760))
        print(try f.map().joined(separator: "\n"))
        let a1 = try f.line("a1")
        #expect(a1.opacity == 1, "the line shows")
        let slack = (Float(ZeroKitTouchTargets.minimumSide) - Float(a1.line.height)) / 2
        Self.near(try f.row("a1").bottom - Float(a1.line.maxY), slack, "the line keeps the lower half of its target")
        Self.near(try f.row("changes:t1").top - (try f.row("a1").bottom), Self.touchGap, "a1 → its edited files")
        Self.near(try f.gap(after: "u2", to: "w:2"), Self.touchGap, "u2 → its steps")
        Self.near(try f.gap(after: "changes:t1", to: "u2"), Self.touchTurnGap, "the edited files → the next turn's message")
        let under = Float(f.viewport.height) - Fixture.touchBox
        Self.near(under - (try f.row("a2").bottom), Self.touchEndGap, "a2 → the box")
        let copy = try f.hit("copy:ans:a1")
        #expect(copy.rectPt.height >= ZeroKitTouchTargets.minimumSide - 0.01, "the copy button's target: \(copy.rectPt)")
    }

    /// Pictures: the Mac at rest and working with the dock, light and dark; touch at the iPhone's width.
    @Test(arguments: [true, false])
    func pictures(light: Bool) throws {
        let mode = light ? "light" : "dark"
        try Fixture(light: light).frame(shot: "mac-idle-\(mode)")
        try Fixture(working: true, dock: true, light: light).frame(shot: "mac-working-dock-\(mode)")
        let hovered = try Fixture(light: light)
        let a1 = try hovered.line("a1")
        hovered.hover(CGPoint(x: a1.frame.maxX - 30, y: a1.frame.minY + 8))
        try hovered.frame()
        hovered.t += ZeroKitMetaLineFade.duration + 0.01
        try hovered.frame(shot: "mac-hover-a1-\(mode)")
        try Fixture(touch: true, light: light, viewport: CGSize(width: 390, height: 760)).frame(shot: "touch-idle-\(mode)")
        try Fixture(working: true, dock: true, touch: true, light: light, viewport: CGSize(width: 390, height: 760)).frame(shot: "touch-working-dock-\(mode)")
    }
}
#endif
