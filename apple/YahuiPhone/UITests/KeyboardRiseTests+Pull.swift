import UIKit
import XCTest

/// The message box steps back with the content while the pane button is pulled out to the pane switcher: the content
/// recedes under the finger (scaled down and tilted a little), and the box is part of it. Read in every display frame
/// by the same probe (`watch()` from the pull): the bottom of the box's field and the bottom of the shown chat, both as
/// drawn. On the iPhone's pane screen, with the pane button in the top row or in the system's bar on a side.
extension KeyboardRiseTests {
    /// A picture into `$YAHUI_SHOTS` (none without it).
    func pullShot(_ name: String) {
        guard let dir = env["YAHUI_SHOTS"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }

    func screenPoint(_ p: CGPoint) -> CGPoint {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.x, dy: p.y)).screenPoint
    }

    /// Out of the pane button into the content slowly, resting half way and at the end, and back onto the button
    /// (the switcher closes under the finger): in every sample the field keeps its distance from the chat's bottom
    /// within a few points while the chat's bottom moves, the field takes many places on the way, and at rest again it
    /// is where it was.
    func pullStepsTheBoxBack(web: Bool) throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "iPhone only")
        open(web: web)
        try XCTSkipIf(app.buttons["Show Sidebar"].exists || app.buttons["Hide Sidebar"].exists, "the window's layout: no pane button")
        let name = web ? "pull-web" : "pull-zerokit"
        let map = wait(el("pane.map"), 5, "the pane button").frame
        let back = wait(el("pane.back"), 5, "Back").frame
        let window = app.windows.firstMatch.frame
        let box = wait(el("composer.box"), 5, "the message box").frame
        // Into the content: beside the system's bar on a side (the button under Back), or down from the top row.
        let onSide = map.minY >= back.maxY - 1
        let start = CGPoint(x: map.midX, y: map.midY)
        let end = onSide ? CGPoint(x: map.minX - 220, y: start.y) : CGPoint(x: window.midX, y: window.minY + window.height * 0.6)
        let half = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        print("keyboard motion \(name): window \(window), the pane button \(map), the box \(box), on a side \(onSide)")
        pullShot("\(name)-rest")
        var path = TouchPath(down: screenPoint(start), hold: 0.1)
        path.move(to: screenPoint(half), speed: 250, rest: 1.2)
        path.move(to: screenPoint(end), speed: 250, rest: 1.2)
        path.move(to: screenPoint(start), speed: 250, rest: 0.4)
        let touch = try path.start(in: app)
        // Pictures at rest, half way and at the end of the way out (the finger rests 1.2 s at each).
        let out = Double(hypot(half.x - start.x, half.y - start.y) / 250)
        for (wait, what) in [(0.1 + out + 0.6, "half"), (1.2 + out, "full")] {
            Thread.sleep(forTimeInterval: wait)
            pullShot("\(name)-\(what)")
        }
        try touch.wait()
        Thread.sleep(forTimeInterval: 2.5)
        XCTAssertFalse(el("switcher.done").exists, "\(name): back on the button, the switcher closed")

        let all = motion()
        let f = { (v: Double?) in v.map { String(format: "%.1f", $0) } ?? "-" }
        // The samples where something changed.
        var log: [String] = []
        var shown = ""
        for s in all {
            let v = "\(f(s.field))/\(f(s.chat))"
            if v != shown { log.append("\(s.ms):\(v)"); shown = v }
        }
        let text = log.joined(separator: " ")
        print("keyboard motion \(name): \(text)")
        let samples = all.filter { $0.field != nil && $0.chat != nil }
        guard let first = samples.first, let last = samples.last else { return XCTFail("\(name): no samples of the field and the chat: \(text)") }
        let gap0 = first.field! - first.chat!
        let chats = samples.map { $0.chat! }
        XCTAssertGreaterThan(chats.max()! - chats.min()!, 5, "\(name): the content stepped back: \(text)")
        // The content steps back by at most 4.5 % towards its middle (and tilts about its bottom edge, which moves its
        // lower part hardly at all): the field moves no further than that carries its place, and keeps its distance
        // from the chat's bottom within what the scale takes from it.
        let reach = 0.045 * abs(first.field! - Double(window.midY)) + 2
        let slack = 0.045 * abs(gap0) + 2
        var worst = 0.0, at = -1, far = 0.0, farAt = -1
        for s in samples {
            let off = abs(s.field! - s.chat! - gap0)
            if off > worst { worst = off; at = s.ms }
            let moved = abs(s.field! - first.field!)
            if moved > far { far = moved; farAt = s.ms }
        }
        XCTAssertLessThanOrEqual(far, reach, "\(name): the field moved \(far) pt from its place at \(farAt) ms, the content's step back carries it \(reach) pt at most: \(text)")
        XCTAssertLessThanOrEqual(worst, slack, "\(name): the field was \(worst) pt off its place on the content at \(at) ms: \(text)")
        let places = Set(samples.map { ($0.field! * 2).rounded() / 2 })
        XCTAssertGreaterThanOrEqual(places.count, 6, "\(name): the field took \(places.count) places on the way: \(text)")
        XCTAssertEqual(last.field!, first.field!, accuracy: 0.5, "\(name): the field back where it was: \(text)")
        XCTAssertEqual(el("composer.box").frame.maxY, box.maxY, accuracy: 0.5, "\(name): the box at rest where it was")
    }

    func testTheZeroKitBoxStepsBackWithThePull() throws { try pullStepsTheBoxBack(web: false) }

    func testTheWebChatBoxStepsBackWithThePull() throws { try pullStepsTheBoxBack(web: true) }
}
