#if os(macOS)
import AppKit
import GhosttyKit
import Testing
@testable import TerminalKit

/// A stream view's `full` frame on a real Ghostty surface: the grid is pinned to the frame's size,
/// the emulator starts afresh (`prepareRepaint`, a full reset), then the backend's paint is fed. The
/// paint is shaped as herdr-core's paint of an attach that asks for history: CAN, DECSTR, the modes
/// off, the alternate screens left, `ESC [ H ESC [ 2 J`, the history lines, a newline per row that
/// pushes them above the screen, `ESC [ H ESC [ 2 J` again, the screen.
@MainActor
struct RepaintSurface {
    /// One runtime for the process, as in the app: Ghostty's wakeups reach it after a test ended, and
    /// it holds no reference to itself.
    static let runtime = Result { try GhosttyRuntime(configText: GhosttyRuntime.defaultConfig) }
    let view: TerminalSurfaceView

    init(cols: Int, rows: Int) throws {
        view = TerminalSurfaceView(runtime: try Self.runtime.get(), frame: NSRect(x: 0, y: 0, width: 800, height: 400), label: "repaint")
        view.setGrid(cols: cols, rows: rows)
    }

    /// Feeds output and waits until Ghostty parsed it (and everything queued before it).
    func feed(_ text: String) async {
        await withCheckedContinuation { c in view.feed(Data(text.utf8)) { @Sendable in c.resume() } }
    }

    /// Every line the terminal holds, the history above the screen first.
    func allLines() -> [String] {
        guard let s = view.surface else { return [] }
        var text = ghostty_text_s()
        let sel = ghostty_selection_s(
            top_left: ghostty_point_s(tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
            bottom_right: ghostty_point_s(tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0),
            rectangle: false)
        guard ghostty_surface_read_text(s, sel, &text) else { return [] }
        defer { ghostty_surface_free_text(s, &text) }
        guard let p = text.text else { return [] }
        return String(decoding: UnsafeRawBufferPointer(start: p, count: Int(text.text_len)), as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// The rows shown (the viewport), down to the last non-empty one.
    func shownRows() -> [String] {
        var rows = view.screenText().split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        while rows.last == "" { rows.removeLast() }
        return rows
    }

    /// A `full` frame at `cols` x `rows`, as the session applies it: grid, reset, paint.
    func full(cols: Int, rows: Int, _ paint: String) async {
        view.setGrid(cols: cols, rows: rows)
        view.prepareRepaint()
        await feed(paint)
    }

    /// herdr-core's paint: `history` above the screen, then the screen's rows; a full-screen
    /// program's screen after the main screen's.
    static func paint(history: [String], screen: [String], rows: Int, alternate: [String]? = nil) -> String {
        var p = "\u{18}\u{1b}[!p\u{1b}[?2026l\u{1b}[?1000l\u{1b}[?2004l\u{1b}[?1049l\u{1b}[?1047l\u{1b}[?47l\u{1b}[H\u{1b}[2J"
        if !history.isEmpty {
            p += history.joined(separator: "\r\n") + "\u{1b}[0m\r\n" + String(repeating: "\n", count: rows) + "\u{1b}[H\u{1b}[2J"
        }
        p += screen.joined(separator: "\r\n")
        if let alternate { p += "\u{1b}[?1049h\u{1b}[!p\u{1b}[H" + alternate.joined(separator: "\r\n") }
        return p + "\u{1b}[0m"
    }

    static func numbered(_ prefix: String, _ n: ClosedRange<Int>) -> [String] { n.map { "\(prefix)-\($0)" } }

    /// A shell that marks its prompts (OSC 133), `seq 1 60`, the prompt again on the last row: what the
    /// emulator showed before the paint.
    static let before = "\u{1b}]133;A\u{7}$ seq 1 60\r\n" + numbered("old", 1...60).map { $0 + "\r\n" }.joined() + "\u{1b}]133;A\u{7}$ "
}

@MainActor
@Suite(.serialized) struct RepaintTests {
    /// The numbers of the lines named `prefix-N` in `lines`, in their order.
    static func order(_ lines: [String], _ prefix: String) -> [Int] {
        lines.compactMap { $0.hasPrefix(prefix + "-") ? Int($0.dropFirst(prefix.count + 1)) : nil }
    }

    /// The paint's history is above the screen, once and in order; nothing of what the emulator held
    /// before stays, also after the same paint again or a paint at another size.
    @Test func aPaintStartsAfreshWithItsHistory() async throws {
        let t = try RepaintSurface(cols: 40, rows: 10)
        await t.feed(RepaintSurface.before)
        let history = RepaintSurface.numbered("hist", 1...80)
        let screen = RepaintSurface.numbered("row", 1...9) + ["$ "]
        await t.full(cols: 30, rows: 10, RepaintSurface.paint(history: history, screen: screen, rows: 10))
        await t.full(cols: 30, rows: 10, RepaintSurface.paint(history: history, screen: screen, rows: 10))
        await t.full(cols: 40, rows: 12, RepaintSurface.paint(history: history, screen: screen, rows: 12))
        let lines = t.allLines()
        #expect(Self.order(lines, "old").isEmpty, "the lines from before the paint are gone: \(lines)")
        #expect(Self.order(lines, "hist") == Array(1...80), "the history once, in order: \(lines)")
        #expect(Self.order(lines, "row") == Array(1...9))
        #expect(Self.order(t.shownRows(), "hist").isEmpty, "the history is above the screen")
        #expect(t.shownRows().first == "row-1")
    }

    /// The history the paint brought can be scrolled to.
    @Test func thePaintsHistoryScrollsIntoView() async throws {
        let t = try RepaintSurface(cols: 40, rows: 10)
        await t.feed(RepaintSurface.before)
        await t.full(cols: 40, rows: 10, RepaintSurface.paint(
            history: RepaintSurface.numbered("hist", 1...80), screen: ["$ "], rows: 10))
        let s = try #require(t.view.surface)
        let action = "scroll_to_top"
        #expect(ghostty_surface_binding_action(s, action, UInt(action.utf8.count)))
        let deadline = ContinuousClock.now + .seconds(3)
        while t.shownRows().first != "hist-1", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(t.shownRows().first == "hist-1", "\(t.shownRows())")
    }

    /// Why the reset: fed on top of what the emulator holds, a paint with history adds its history
    /// again under the history already there.
    @Test func withoutTheResetThePaintsHistoryDoubles() async throws {
        let t = try RepaintSurface(cols: 40, rows: 10)
        let paint = RepaintSurface.paint(history: RepaintSurface.numbered("hist", 1...30), screen: ["$ "], rows: 10)
        await t.feed(paint)
        await t.feed(paint)
        #expect(Self.order(t.allLines(), "hist") == Array(1...30) + Array(1...30))
    }

    /// A full-screen program's paint: the main screen with its history, then the program's screen.
    /// Nothing of the program's screen reaches the history; the main screen's lines stay once each.
    @Test func aFullScreenProgramsPaint() async throws {
        let t = try RepaintSurface(cols: 40, rows: 10)
        await t.feed(RepaintSurface.before + "less\r\n\u{1b}[?1049h\u{1b}[H" + RepaintSurface.numbered("alt", 1...9).joined(separator: "\r\n"))
        let paint = RepaintSurface.paint(
            history: RepaintSurface.numbered("hist", 1...40), screen: ["$ less"], rows: 10,
            alternate: RepaintSurface.numbered("alt", 1...9))
        await t.full(cols: 30, rows: 10, paint)
        #expect(t.shownRows().first == "alt-1", "the program's screen is shown")
        await t.feed("\u{1b}[?1049l")
        let lines = t.allLines()
        #expect(Self.order(lines, "alt").isEmpty, "\(lines)")
        #expect(Self.order(lines, "old").isEmpty, "\(lines)")
        #expect(Self.order(lines, "hist") == Array(1...40), "\(lines)")
        #expect(t.shownRows().first == "$ less")
    }
}
#endif
