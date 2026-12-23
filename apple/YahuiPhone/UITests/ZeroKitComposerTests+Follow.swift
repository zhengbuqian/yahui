import XCTest

/// A send at the conversation's end with the keyboard up, the prompt taken as a source takes it
/// (YAHUI_UITEST_DEMO_TURN: the receipt, the delivery at 0.3 s, working at 1.5 s, the record's message, the entry let
/// go, the answer growing, the turn's end, each in a push of its own; with YAHUI_UITEST_DEMO_RESET the record's message
/// comes with a refresh that resets the view). Read frame by frame from the chat's reading (`send=`): at the tap the
/// box is empty and the bubble rises alone from behind the box to the end over several frames, in its own look (no
/// fade); 0.4 s after the delivery "Waiting for…" rises under it (no timer), and at working the same line gets its
/// timer; the offset only grows, every frame is at the end except during those two rises, no animation of the scroll
/// view's own, no Latest pill; at the turn's end the line leaves and the view settles to the new end frame by frame
/// (no jump). Screenshots (YAHUI_SHOTS, zkf-*.png); the send's time goes to YAHUI_CTL
/// (`send-*.txt`) for a recording.
extension ZeroKitComposerTests {
    /// One frame of the reading: ms from the send, how far the offset is from the end, the pill, an animation of the
    /// scroll view's own, following, the send's row (`b` bubble, `m` recorded message; its bottom against the box's
    /// top; its opacity in percent), the content's height, the line (`w` waiting, `W` working, `-` none) and the
    /// message box's field (`e` empty, `t` text).
    struct SendFrame {
        let ms: Int, gap: Double, pill: Bool, anim: Bool, follow: Bool, row: String, rowBottom: Double, alpha: Double, height: Double
        let line: String, field: String
    }

    func sendFrames(_ s: [String: String]) -> [SendFrame] {
        (s["send"] ?? "").split(separator: ";").compactMap { e in
            let head = e.split(separator: ":", maxSplits: 1)
            guard head.count == 2, let ms = Int(head[0]) else { return nil }
            let f = head[1].split(separator: ",").map(String.init)
            guard f.count == 8 else { return nil }
            let r = f[4].split(separator: "/").map(String.init)
            return SendFrame(ms: ms, gap: Double(f[0]) ?? .nan, pill: f[1] == "1", anim: f[2] == "1", follow: f[3] == "1",
                             row: r.first ?? "-", rowBottom: r.count == 3 ? Double(r[1]) ?? .nan : .nan,
                             alpha: r.count == 3 ? Double(r[2]) ?? .nan : .nan, height: Double(f[5]) ?? .nan, line: f[6], field: f[7])
        }
    }

    func testASendAtTheEndRisesAndFollowsTheTurn() {
        continueAfterFailure = true
        for reset in [false, true] {
            let name = reset ? "reset" : "plain"
            openChat(demo: reset ? ["TURN", "RESET"] : ["TURN"])
            field.tap()
            wait(keyboard, 10, "the keyboard")
            XCTAssertTrue(waitFor(5) { self.insetReachesTheBox() && self.atEnd(self.state()) }, "at the end above the box: \(state())")
            let prompt = "Rebuild the index again"
            field.typeText(prompt)
            XCTAssertTrue(waitFor(3) { self.sendButton.isEnabled }, "Send")
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            let vh = Double(state()["vh"] ?? "") ?? .nan
            if let dir = env["YAHUI_CTL"] {
                try? "\(Date().timeIntervalSince1970)".write(toFile: dir + "/send-\(name).txt", atomically: true, encoding: .utf8)
            }
            sendButton.tap()
            let tapped = Date()
            // Nothing of the app is read until the turn's first events are over: reading its elements holds its main
            // thread for a while, and its frames with it.
            RunLoop.current.run(until: tapped.addingTimeInterval(2.5))
            XCTAssertEqual(value(field), "", "the box empty")
            shot("zkf-01-sent-\(name)")
            // Nor while the turn ends (5.25 s): its settle is read frame by frame too.
            RunLoop.current.run(until: tapped.addingTimeInterval(6.5))
            let answer = oneWord("Done. The sealed segments were kept, so the build read only the new ones. The old segments stay until the grace period ends. A failed run falls back to them.")
            XCTAssertTrue(waitFor(20) { self.state()["lastItem"] == answer && !(self.state()["tail"] ?? "").contains("working") },
                          "the answer, the turn ended: \(state()["lastItem"] ?? "") \(state()["tail"] ?? "")")
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            let s = state()
            shot("zkf-02-answered-\(name)")
            let frames = sendFrames(s)
            print("SENDFRAMES \(name) vh=\(vh) \(s["send"] ?? "-")")
            guard let first = frames.first else {
                XCTFail("no frame read after the send")
                continue
            }

            // The rise: the bubble alone starts below its place, in its own look; the offset grows to the end over
            // several frames.
            XCTAssertEqual(first.row, "b", "the bubble in the first frame: \(first)")
            XCTAssertEqual(first.line, "-", "no line at the tap: \(first)")
            XCTAssertEqual(first.field, "e", "the box empty in the bubble's first frame: \(first)")
            // Drawn frame by frame: while a rise still has some way to go, no two frames more than three refreshes apart
            // (a Simulator that records the screen skips one now and then).
            func everyFrame(_ part: ArraySlice<SendFrame>, _ what: String) {
                for (a, b) in zip(part, part.dropFirst()) where a.gap >= 3 {
                    XCTAssertLessThanOrEqual(b.ms - a.ms, 54, "\(what): \(a.ms) to \(b.ms) ms")
                }
            }
            XCTAssertGreaterThan(first.gap, 10, "the first frame short of the new end: the rise begins: \(first)")
            let riseEnd = frames.firstIndex { abs($0.gap) < 0.5 } ?? frames.count
            XCTAssertLessThan(riseEnd, frames.count, "the rise reaches the end")
            if riseEnd < frames.count {
                let ms = frames[riseEnd].ms - first.ms
                XCTAssertTrue(ms >= 150 && ms <= 450, "a short rise, not a jump: \(ms) ms")
                XCTAssertGreaterThanOrEqual(riseEnd, 5, "drawn frame by frame: \(Array(frames.prefix(riseEnd + 1)))")
                everyFrame(frames[...riseEnd], "the bubble's rise")
            }
            // The line: none until 0.4 s after the delivery (0.3 s), then waiting, then at working (1.5 s) the same
            // line timed; once there it stays until the answer, and never waits again once working.
            let lined = frames.firstIndex { $0.line != "-" }
            XCTAssertNotNil(lined, "a line")
            if let lined {
                XCTAssertGreaterThanOrEqual(frames[lined].ms, 650, "no line before 0.4 s after the delivery: \(frames[lined])")
                XCTAssertEqual(frames[lined].line, "w", "waiting first: \(frames[lined])")
                let worked = frames.firstIndex { $0.line == "W" }
                XCTAssertNotNil(worked, "working")
                if let worked {
                    XCTAssertGreaterThanOrEqual(frames[worked].ms, 1400, "working when the backend says so: \(frames[worked])")
                    XCTAssertLessThan(frames[worked].ms, 1750, "and not late: \(frames[worked])")
                }
                let lineEnd = frames[lined...].firstIndex { abs($0.gap) < 0.5 } ?? frames.count - 1
                everyFrame(frames[lined...lineEnd], "the line's rise")
                // The answer comes from 4 s, the turn ends at 5.25 s: the line stays through the answer.
                for f in frames[lined...] where f.ms < 5150 { XCTAssertNotEqual(f.line, "-", "the line stays: \(f)") }
                for f in frames[(worked ?? frames.count)...] { XCTAssertNotEqual(f.line, "w", "working stays: \(f)") }
            }
            for f in frames where f.row == "b" {
                XCTAssertTrue(abs(f.alpha - 55) < 1 || abs(f.alpha - 100) < 1, "the bubble in its own look, no fade: \(f)")
            }
            // The offset only grows (the content's height less the view's, less the gap); no animation, no pill,
            // following throughout; from the rise's end on, at the end with the send's row above the box.
            // Until the turn ends: then its line leaves the end, and the view settles to the new end (below).
            let turnEnd = frames.firstIndex { $0.ms > 4000 && $0.line == "-" } ?? frames.count
            var last = -Double.infinity
            for f in frames[..<turnEnd] {
                let offset = f.height - vh - f.gap
                XCTAssertGreaterThanOrEqual(offset, last - 0.5, "no frame back: \(f)")
                last = max(last, offset)
                XCTAssertFalse(f.pill, "no Latest pill: \(f)")
                XCTAssertFalse(f.anim, "no animation of the scroll view's own: \(f)")
                XCTAssertTrue(f.follow, "following: \(f)")
            }
            // The turn's end: the line leaves and the view comes down to the new end over several frames, drawn frame
            // by frame, only coming down, no step of more than half the way (the line's room went in one frame before),
            // following, no pill, no animation of the scroll view's own.
            if turnEnd > 0 && turnEnd < frames.count {
                let t0 = frames[turnEnd].ms
                let settle = Array(frames[(turnEnd - 1)...].prefix { $0.ms < t0 + 600 })
                let offsets = settle.map { $0.height - vh - $0.gap }
                let drop = (offsets.first ?? 0) - (offsets.last ?? 0)
                let steps = zip(offsets, offsets.dropFirst()).map { $0 - $1 }
                print("SETTLEFRAMES \(name) \(zip(settle, offsets).map { "\($0.ms):\(Int($1.rounded()))" }.joined(separator: " "))")
                XCTAssertGreaterThan(drop, 20, "the line's room goes: \(settle)")
                XCTAssertTrue(steps.allSatisfy { $0 >= -0.5 }, "only coming down: \(steps)")
                XCTAssertLessThanOrEqual(steps.max() ?? 0, drop / 2, "no jump at the turn's end: \(steps)")
                XCTAssertGreaterThanOrEqual(steps.filter { $0 > 0.5 }.count, 4, "over several frames: \(steps)")
                // Read in whole points: while it still has some way to go (its last points take several frames each).
                for (i, (a, b)) in zip(settle, settle.dropFirst()).enumerated() where steps[i] > 0.5 && offsets[i] - (offsets.last ?? 0) >= 3 {
                    XCTAssertLessThanOrEqual(b.ms - a.ms, 54, "the settle: \(a.ms) to \(b.ms) ms")
                }
                for f in settle {
                    XCTAssertTrue(f.follow && !f.pill && !f.anim, "following, no pill, no animation: \(f)")
                }
            }
            // From the rise's end on, at the end with the send's row above the box, but for the line's own rise.
            let lineRise = lined.map { frames[$0].ms }
            for f in frames.dropFirst(min(riseEnd, frames.count)) {
                if let t = lineRise, f.ms >= t && f.ms < t + 450 { continue }
                XCTAssertLessThan(abs(f.gap), 1, "at the end after the rise: \(f)")
                if !f.rowBottom.isNaN { XCTAssertLessThanOrEqual(f.rowBottom, 0.5, "the send's row above the box: \(f)") }
            }
            XCTAssertTrue(atEnd(s), "at the end when the turn ended: \(s)")
            app.terminate()
        }
    }
}
