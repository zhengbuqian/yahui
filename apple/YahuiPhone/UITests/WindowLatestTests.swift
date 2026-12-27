import UIKit
import XCTest

// The Latest pill of a chat plate in the window's layout (an iPad; an iPhone wide enough for it, such as a foldable's
// inner screen held wide), with the sidebar shown and hidden. The plate takes the taps on its content to focus it, so
// the pill's tap reaches the chat as a lift taken from its view; the conversation still goes to its end. On the debug
// build's made-up fleet with the long conversation (YAHUI_UITEST_DEMO_LONG), kingfish's chat. Skipped in a narrow
// window (the iPhone's screens).

final class WindowLatestTests: XCTestCase {
    let env = ProcessInfo.processInfo.environment
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = true
        app = XCUIApplication()
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
    }

    func el(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    func button(_ label: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch }

    func waitFor(_ t: TimeInterval = 10, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(t)
        while Date() < end { if cond() { return true }; RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        return cond()
    }

    func shot(_ name: String) {
        guard let dir = env["YAHUI_SHOTS"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }

    /// kingfish's chat in the window's layout, drawn by ZeroKit or (`web`) by the chat page; skipped in a narrow window.
    func open(web: Bool) throws {
        app.launchArguments = ["-YahuiReset", "-appearanceTheme", "light"] + (web ? XCUIApplication.webRenderer : [])
        app.launchEnvironment["YAHUI_UITEST_DEMO"] = "1"
        app.launchEnvironment["YAHUI_UITEST_DEMO_LONG"] = "1"
        if let ctl = env["YAHUI_CTL"] { app.launchEnvironment["YAHUI_CTL"] = ctl }
        app.launch()
        XCTAssertTrue(el("home.row.meadow").waitForExistence(timeout: 20), "the demo fleet")
        try XCTSkipUnless(button("Hide Sidebar").exists || button("Show Sidebar").exists, "a narrow window: the iPhone's screens")
        if button("Show Sidebar").exists { button("Show Sidebar").tap() }
        let all = el("sidebar.tab.all")
        if all.waitForExistence(timeout: 5) { all.tap() }
        let row = el("home.row.kingfish")
        XCTAssertTrue(row.waitForExistence(timeout: 15), "kingfish in the sidebar")
        row.tap()
    }

    /// The ZeroKit chat on screen (the widest).
    func chat() -> XCUIElement? {
        app.descendants(matching: .any).matching(identifier: "pane.chat.zerokit").allElementsBoundByIndex
            .filter { $0.frame.width > 100 && $0.frame.height > 60 }.max { $0.frame.width < $1.frame.width }
    }

    /// The chat's reading (`ZeroKitTouchChatAdapter.debugState`).
    func reading(_ chat: XCUIElement) -> [String: String] {
        let f = chat.frame
        let probe = app.descendants(matching: .any).matching(identifier: "pane.chat.zerokit.state").allElementsBoundByIndex
            .first { abs($0.frame.minX - f.minX) < 3 && abs($0.frame.minY - f.minY) < 3 }
        var d: [String: String] = [:]
        for part in (probe?.value as? String ?? "").split(separator: " ") {
            let kv = part.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { d[String(kv[0])] = String(kv[1]) }
        }
        return d
    }

    func num(_ r: [String: String], _ key: String) -> Double { Double(r[key] ?? "") ?? .nan }
    func brief(_ r: [String: String]) -> String {
        ["y", "cy", "max", "h", "vh", "follow", "pill", "anim", "moving", "taps", "lastTap", "insetBottom", "ch", "track", "dec", "downs"]
            .map { "\($0)=\(r[$0] ?? "-")" }.joined(separator: " ")
    }

    /// The conversation's end on screen: following, the scroll view at the controller's end, which is the content's.
    func atEnd(_ r: [String: String]) -> Bool {
        r["follow"] == "1" && r["pill"] == "0" && abs(num(r, "y") - num(r, "max")) < 1
            && abs(num(r, "max") - (num(r, "h") - num(r, "vh"))) < 1
    }

    /// Read back from the end by a slow drag and at rest, the Latest pill drawn; then a tap on the pill (by its element,
    /// then by a finger's short press at its middle): the conversation goes to its end, the last message on screen, and
    /// the pill goes. With the sidebar shown, then hidden.
    func testATapOnLatestBringsTheEndWithTheSidebarShownAndHidden() throws {
        try open(web: false)
        XCTAssertTrue(waitFor(20) { self.chat() != nil }, "the ZeroKit chat")
        for shown in [true, false] {
            if !shown {
                button("Hide Sidebar").tap()
                XCTAssertTrue(button("Show Sidebar").waitForExistence(timeout: 5), "the sidebar hidden")
                sleep(2)
            }
            for finger in [false, true] {
                let label = "sidebar \(shown ? "shown" : "hidden"), \(finger ? "press" : "tap")"
                guard let c = chat() else { XCTFail("\(label): the chat"); continue }
                XCTAssertTrue(waitFor(10) { (Int(self.reading(c)["items"] ?? "") ?? 0) > 0 }, "\(label): the conversation")
                func at(_ dx: CGFloat, _ dy: CGFloat) -> XCUICoordinate { c.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: dy)) }
                at(0.5, 0.3).press(forDuration: 0.05, thenDragTo: at(0.5, 0.75), withVelocity: .slow, thenHoldForDuration: 0.3)
                XCTAssertTrue(waitFor(8) { let r = self.reading(c); return r["dec"] == "0" && r["moving"] == "0" && r["pill"] == "1" },
                              "\(label): at rest, read back, the pill drawn: \(brief(reading(c)))")
                let pill = app.descendants(matching: .any).matching(identifier: "latest-pill").allElementsBoundByIndex
                    .first { c.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
                guard let pill else { XCTFail("\(label): the Latest pill"); continue }
                let before = reading(c)
                print("LATEST \(label) chat \(c.frame) pill \(pill.frame) before: \(brief(before))")
                if finger {
                    let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
                    let win = app.windows.firstMatch.frame
                    origin.withOffset(CGVector(dx: pill.frame.midX - win.minX, dy: pill.frame.midY - win.minY)).press(forDuration: 0.12)
                } else {
                    pill.tap()
                }
                let ended = waitFor(5) { self.atEnd(self.reading(c)) }
                let after = reading(c)
                print("LATEST \(label) after: \(brief(after))")
                XCTAssertTrue(ended, "\(label): at the end, the pill gone: before \(brief(before)); after \(brief(after))")
                XCTAssertEqual(Int(after["taps"] ?? ""), (Int(before["taps"] ?? "") ?? -1) + 1, "\(label): the tap acted once: \(after["lastTap"] ?? "-")")
                shot("window-latest-\(shown ? "shown" : "hidden")-\(finger ? "press" : "tap")")
                sleep(2)
            }
        }
    }

    /// The same with the chat page: read back by a slow drag, Jump to latest brings the page to its end and it follows.
    func testTheChatPagesLatestBringsTheEndWithTheSidebarShown() throws {
        try open(web: true)
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.waitForExistence(timeout: 20) && waitFor(15) { web.staticTexts.count > 0 }, "the chat page")
        sleep(2)
        func state() -> String {
            page("(()=>{const s=document.getElementById('scroller');return JSON.stringify({top:Math.round(s.scrollTop),dist:Math.round(s.scrollHeight-s.clientHeight-s.scrollTop),following:JSON.parse(yahuiChat.debug()).following})})()") ?? "-"
        }
        func at(_ dx: CGFloat, _ dy: CGFloat) -> XCUICoordinate { web.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: dy)) }
        // The page shows Jump to latest half a screen or more from its end.
        let latest = web.buttons["Jump to latest"]
        for _ in 0..<3 where !latest.exists {
            at(0.5, 0.3).press(forDuration: 0.05, thenDragTo: at(0.5, 0.75), withVelocity: .slow, thenHoldForDuration: 0.3)
            sleep(1)
        }
        XCTAssertTrue(latest.waitForExistence(timeout: 5), "Jump to latest: \(state())")
        let before = state()
        latest.tap()
        XCTAssertTrue(waitFor(5) { state().contains("\"dist\":0,\"following\":true") }, "the page at its end, following: before \(before), after \(state())")
    }

    /// A script in the focused chat page (the debug bridge, YAHUI_CTL); its result as text.
    func page(_ js: String, _ t: TimeInterval = 10) -> String? {
        guard let dir = env["YAHUI_CTL"] else { return nil }
        let out = dir + "/eval.out"
        try? FileManager.default.removeItem(atPath: out)
        FileManager.default.createFile(atPath: dir + "/eval.js", contents: Data(js.utf8))
        guard waitFor(t, { FileManager.default.fileExists(atPath: out) }) else { return nil }
        return try? String(contentsOfFile: out, encoding: .utf8)
    }
}
