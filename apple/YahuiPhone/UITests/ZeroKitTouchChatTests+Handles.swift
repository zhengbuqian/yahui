import UIKit
import XCTest

/// A selection handle dragged slowly: what the chat noted while the finger was down (`drag=`), read after it lifted.
extension ZeroKitTouchChatTests {
    /// One note of a drag: `m` a move of the finger, `f` a frame built, `u` the lift; when (ms after the finger came
    /// down), the frames built until then, the selection's end, the end of the highlight (window points; nil: none)
    /// and the system's handles (window points).
    struct DragNote {
        let kind: Character
        let ms: Int
        let frames: Int
        let end: String
        let highlight: CGPoint?
        let handles: [CGRect]
    }

    func dragNotes(_ s: [String: String]) -> [DragNote] {
        (s["drag"] ?? "-").split(separator: ";").compactMap { note in
            let f = note.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            // kind+ms : frames : finger : end (`row:offset`, or `-`) : highlight : handles
            guard f.count >= 6, let kind = f[0].first, let ms = Int(f[0].dropFirst()), let frames = Int(f[1]) else { return nil }
            let end = f[3..<(f.count - 2)].joined(separator: ":")
            let hv = f[f.count - 2].split(separator: ",").compactMap { Double($0) }
            let highlight = hv.count == 2 ? CGPoint(x: hv[0], y: hv[1]) : nil
            let hs = f[f.count - 1]
            let handles: [CGRect] = hs == "-" ? [] : hs.split(separator: "/").enumerated().compactMap { i, part in
                guard i % 2 == 1 else { return nil }
                let r = rect(part)
                return r.isNull ? nil : r
            }
            return DragNote(kind: kind, ms: ms, frames: frames, end: end, highlight: highlight, handles: handles)
        }
    }

    /// The end handle dragged slowly from a word into the next answer, over about three seconds: while the finger
    /// moves, the selection's end moves with it and the canvas draws the highlight to that end frame by frame, not
    /// only once the finger lifts.
    func testTheHighlightFollowsAHandleWhileItIsDragged() throws {
        let chat = openChat()
        atRest(chat)
        var s = state()
        // At rest the chat is drawn with what lies over its bottom now: a frame left built with an older inset (the
        // tab bar's, before the chat was pushed) moves every row once the next frame is drawn, under the press below.
        XCTAssertEqual(s["drawnBottom"], s["insetBottom"], "the chat drawn with the bottom inset it has")
        var answer = noteAnswer(chat, s)
        for _ in 0..<6 where answer == nil {
            point(chat.frame.midX, chat.frame.minY + chat.frame.height * 0.3)
                .press(forDuration: 0.05, thenDragTo: point(chat.frame.midX, chat.frame.minY + chat.frame.height * 0.42),
                       withVelocity: .slow, thenHoldForDuration: 0.3)
            atRest(chat)
            s = state()
            answer = noteAnswer(chat, s)
        }
        let first = try XCTUnwrap(answer, "an answer of the notes in the upper half: \(s["fl"] ?? "")")
        point(first.rect.minX + 14, first.rect.midY).press(forDuration: 1.0)
        s = state()
        XCTAssertEqual(s["sel"], "\(first.row):0-\(first.row):5", "the long press selected the word")
        let word = try XCTUnwrap(selectionRects(s).last, "the word's rect")
        let target = try XCTUnwrap(firstLines(s).first { $0.row.hasPrefix("la") && $0.row != first.row && $0.rect.minY > first.rect.maxY },
                                   "the next answer on screen: \(s["fl"] ?? "")")
        let y0 = num(s, "y")
        let liftsBefore = int(s["lifts"])

        record("start")
        point(word.maxX, word.midY).press(forDuration: 0.5, thenDragTo: point(target.rect.minX + 40, target.rect.maxY + 14),
                                          withVelocity: XCUIGestureVelocity(70), thenHoldForDuration: 0.6)
        s = state()
        record("stop")
        shot("sel-f1-after-slow-drag")
        print("handle drag: frames \(s["dragFrames"] ?? "") highlights \(s["dragHl"] ?? "") moves \(s["dragMoves"] ?? "")")
        let notes = dragNotes(s)

        let ends = try XCTUnwrap(selectionEnds(s), "a selection after the drag")
        XCTAssertTrue(ends.end.hasPrefix(target.row + ":"), "the end is in the next answer: \(ends.end)")
        XCTAssertEqual(num(s, "y"), y0, accuracy: 0.5, "dragging the handle did not scroll")

        // While the finger moved (before the hold and the lift), the selection's end moved with it.
        let moves = notes.filter { $0.kind == "m" }
        let lastMove = try XCTUnwrap(moves.last, "moves noted")
        let duringMoves = notes.filter { $0.ms <= lastMove.ms }
        XCTAssertGreaterThan(Set(moves.map(\.end)).count, 4, "the selection's end moved while the finger moved")
        // The canvas drew the highlight to the moving end, frame by frame: highlights drawn while the finger moved,
        // each one at the end the selection had then.
        let drawn = duringMoves.filter { $0.kind == "f" }
        XCTAssertGreaterThan(Set(drawn.compactMap { $0.highlight.map { "\($0)" } }).count, 4,
                             "highlights drawn while the finger moved: \(drawn.count) frames")
        // Each end the selection took while the finger moved was drawn between the move before (the system may move
        // it on a touch event this reading sees later) and 100 ms after the move that first saw it.
        var late: [String] = []
        for (i, m) in moves.enumerated() where i == 0 || m.end != moves[i - 1].end {
            let from = i == 0 ? 0 : moves[i - 1].ms
            let shown = notes.contains { $0.kind == "f" && $0.ms >= from && $0.ms <= m.ms + 100 && $0.end == m.end }
            if !shown { late.append("\(m.end)@\(m.ms)") }
        }
        XCTAssertTrue(late.isEmpty, "ends not drawn within 100 ms while the finger moved: \(late)")
        // The last frame before the lift drew the highlight to where the system's handle stood then (the system may
        // set another range as the finger lifts: the check after the lift covers that).
        // A frame built in the same turn as the selection change reads the handles before the system has moved them
        // to the new range; the next note (a move or the lift) for the same end reads where they stand for it.
        let lastFrameIndex = try XCTUnwrap(notes.lastIndex { $0.kind == "f" }, "a frame drawn while the finger was down")
        let lastFrame = notes[lastFrameIndex]
        let lastEnd = try XCTUnwrap(lastFrame.highlight, "the highlight in the last frame")
        let standing = notes[(lastFrameIndex + 1)...].first { $0.end == lastFrame.end }?.handles ?? lastFrame.handles
        XCTAssertTrue(standing.contains { $0.insetBy(dx: -10, dy: -10).contains(lastEnd) },
                      "the last frame drew the end at the system's handle: \(lastEnd) \(standing)")

        // Once the finger lifted (the chat saw the lift), the canvas draws the range the system has: its handles stand
        // at the ends of the highlight.
        XCTAssertTrue(waitFor(2) { self.int(self.state()["lifts"]) > liftsBefore }, "the lift seen")
        let settled = state()
        let handles = handleRects(settled)
        let lo = try XCTUnwrap(selectionRects(settled).first, "the highlight after the lift")
        let hi = try XCTUnwrap(selectionRects(settled).last)
        print("handle drag: after the lift sel=\(settled["sel"] ?? "") highlight \(lo) ... \(hi) handles \(handles)")
        XCTAssertEqual(settled["sel"], s["sel"], "the selection the finger left")
        XCTAssertTrue(handles.contains { $0.insetBy(dx: -10, dy: -10).contains(CGPoint(x: lo.minX, y: lo.midY)) },
                      "a handle at the highlight's start: \(lo) \(handles)")
        XCTAssertTrue(handles.contains { $0.insetBy(dx: -10, dy: -10).contains(CGPoint(x: hi.maxX, y: hi.midY)) },
                      "a handle at the highlight's end: \(hi) \(handles)")
    }

    /// The system's selection handles (`handles=x,y,w,h;…`, window points).
    func handleRects(_ s: [String: String]) -> [CGRect] {
        let v = s["handles"] ?? "-"
        return v == "-" ? [] : v.split(separator: ";").map { rect($0) }
    }
}
