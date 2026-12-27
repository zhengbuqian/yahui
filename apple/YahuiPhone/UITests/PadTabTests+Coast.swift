import XCTest

// The iPad's tab row by touch where its tabs overflow it: a flick scrolls it as a system scroll view does. The
// row goes on moving after the finger lifts, slows, and rests where it stops, at no tab's edge; a touch stops it
// where it is. Read from the tabs' frames at moments after the lift (each read takes a little time, so the
// moments are approximate).

extension PadTabTests {
    /// How far the row is scrolled: bench's offset from its place in a row that does not scroll (0 or less).
    func scrolled(_ start: CGFloat) -> CGFloat { capsuleTab(tabId(0)).frame.minX - start }

    /// The row's scroll read until `seconds` after `from`, with each reading's time since `from`.
    func readings(_ start: CGFloat, from: Date, until seconds: TimeInterval) -> [(t: TimeInterval, x: CGFloat)] {
        var out: [(t: TimeInterval, x: CGFloat)] = []
        repeat { out.append((Date().timeIntervalSince(from), scrolled(start))) } while Date().timeIntervalSince(from) < seconds
        return out
    }

    /// The first reading at or after `t` seconds.
    func reading(_ r: [(t: TimeInterval, x: CGFloat)], at t: TimeInterval) -> CGFloat { r.first { $0.t >= t }?.x ?? .nan }

    /// A flick along the row from `from` (window points): down, `dx` at `speed` points a second, and lifted at once.
    func flick(_ from: CGPoint, by dx: CGFloat, speed: CGFloat) throws {
        var path = TouchPath(down: screen(from), hold: 0.05)
        path.move(to: screen(CGPoint(x: from.x + dx, y: from.y)), speed: speed)
        try path.perform(in: app)
    }

    /// A tab that is not selected, near the middle of the row's shown part (`start` the row's start), to flick from.
    func middleTab(_ ids: [String], start: CGFloat) -> CGPoint {
        let frames = ids.filter { !capsuleTab($0).isSelected }.map { capsuleTab($0).frame }
        return centre(frames.min { abs($0.midX - start - 260) < abs($1.midX - start - 260) } ?? .zero)
    }

    /// Whether some tab's start lies at the row's start (to a point): the row rests on a tab's edge.
    func onATabsEdge(_ ids: [String], start: CGFloat) -> Bool { ids.contains { abs(capsuleTab($0).frame.minX - start) < 1 } }

    /// Sixteen tabs in the row (New Tab adds them; the last one selected, the row scrolled to it). A flick toward
    /// the start from a tab that is not selected: the row is still moving a second after the lift and rests within
    /// four seconds. A second, shorter flick rests elsewhere; the two rests are not both at a tab's edge. Then a
    /// flick caught by a finger that comes down and stays: the row stays where the finger caught it.
    func testAFlickGoesOnAfterTheLiftAndRestsWhereItStops() throws {
        launch()
        let start = capsuleTab(tabId(0)).frame.minX
        var ids = tabIds
        while ids.count < 16 {
            ids.append(tabId(ids.count))
            newTab(ids[ids.count - 1])
        }
        XCTAssertTrue(capsuleTab(ids[15]).isSelected, "the last new tab selected")
        let atEnd = scrolled(start)
        XCTAssertLessThan(atEnd, -600, "the row scrolled far toward its end: \(atEnd)")
        let order = rowOrder(ids), sent = commandCount
        let from = middleTab(ids, start: start)

        // A flick of 120 pt at 1000 pt/s toward the start: about 500 pt more after the lift.
        try flick(from, by: 120, speed: 1000)
        let lifted = Date()
        let first = readings(start, from: lifted, until: 4.5)
        print("PADTABS coast 1 \(first.map { String(format: "%.2f:%.1f", $0.t, $0.x) }.joined(separator: " "))")
        let x0 = first[0].x, a = reading(first, at: 0.9), b = reading(first, at: 1.6), rest1 = first[first.count - 1].x
        XCTAssertGreaterThan(rest1 - x0, 100, "the row went on after the lift: \(x0) to \(rest1)")
        XCTAssertGreaterThan(b - a, 8, "still moving a second after the lift: \(a) at 0.9 s, \(b) at 1.6 s")
        XCTAssertEqual(reading(first, at: 3.8), rest1, accuracy: 0.5, "at rest by 4 s")
        XCTAssertLessThan(rest1, 0, "short of the start: the rest is the coast's own, not an end")
        let edge1 = onATabsEdge(ids, start: start)
        shot("strip-coast-1")
        sleep(1)
        XCTAssertEqual(scrolled(start), rest1, accuracy: 0.5, "it stays where it stopped")

        // A shorter, slower flick back toward the end.
        try flick(middleTab(ids, start: start), by: -60, speed: 500)
        let second = readings(start, from: Date(), until: 3.5)
        print("PADTABS coast 2 \(second.map { String(format: "%.2f:%.1f", $0.t, $0.x) }.joined(separator: " "))")
        let rest2 = second[second.count - 1].x
        XCTAssertLessThan(rest2, second[0].x - 20, "the second flick went on too: \(second[0].x) to \(rest2)")
        XCTAssertEqual(reading(second, at: 3.0), rest2, accuracy: 0.5, "at rest by 3 s")
        let edge2 = onATabsEdge(ids, start: start)
        print("PADTABS rests \(rest1) edge=\(edge1) \(rest2) edge=\(edge2)")
        XCTAssertGreaterThan(abs(rest1 - rest2), 20, "two flicks, two rests")
        XCTAssertFalse(edge1 && edge2, "not both at a tab's edge: \(rest1), \(rest2)")
        XCTAssertTrue(capsuleTab(ids[15]).isSelected, "the last tab still selected")
        XCTAssertEqual(rowOrder(ids), order, "nothing moved")
        XCTAssertEqual(commandCount, sent, "nothing sent")

        // A flick caught 0.3 s after the lift by a finger that stays down (shorter than the tab menu's long
        // press): the row stays where it was caught. The finger lifts as a tap on the tab under it.
        let catchFrom = middleTab(ids, start: start)
        try flick(catchFrom, by: 120, speed: 1000)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        let touch = try TouchPath(down: screen(catchFrom), hold: 0.4).start(in: app)
        RunLoop.current.run(until: touch.started.addingTimeInterval(0.08))
        let caught = scrolled(start)
        RunLoop.current.run(until: touch.started.addingTimeInterval(0.35))
        let held = scrolled(start)
        try touch.wait()
        print("PADTABS caught \(caught) held \(held)")
        XCTAssertEqual(held, caught, accuracy: 1, "the finger stopped the row where it caught it")
    }
}
