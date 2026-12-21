import UIKit
import XCTest

/// The ZeroKit chat on the iPhone: chosen in Settings › Appearance › Renderer, then the demo conversation (made
/// long by `YAHUI_UITEST_DEMO_LONG`) scrolled by the finger: slow drags, flings, and a fling caught by a touch.
final class ZeroKitTouchChatTests: XCTestCase {
    let env = ProcessInfo.processInfo.environment
    var app: XCUIApplication!

    override func setUpWithError() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "iPhone only")
        continueAfterFailure = false
        app = XCUIApplication()
    }

    func el(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    @discardableResult
    func wait(_ e: XCUIElement, _ t: TimeInterval = 15, _ what: String) -> XCUIElement {
        XCTAssertTrue(e.waitForExistence(timeout: t), "missing \(what)")
        return e
    }

    func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if let dir = env["YAHUI_SHOTS"] {
            try? s.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }

    /// The touch scroller as the DEBUG build exposes it (`key=value`; a position is `phase@offset`).
    func state(_ chat: String = "pane.chat.zerokit") -> [String: String] {
        let value = wait(el(chat + ".state"), 5, "the touch state").value as? String ?? ""
        print("touch state: \(value)")
        var d: [String: String] = [:]
        for part in value.split(separator: " ") {
            let kv = part.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { d[String(kv[0])] = String(kv[1]) }
        }
        return d
    }

    func phase(_ position: String?) -> String { String((position ?? "").split(separator: "@").first ?? "") }
    func offset(_ position: String?) -> Double { Double((position ?? "").split(separator: "@").last ?? "") ?? .nan }

    /// The chat as drawn, without the strip at its right edge where the scrollbar fades on its own.
    func content(_ chat: XCUIElement) -> Data {
        let image = XCUIScreen.main.screenshot().image
        let f = chat.frame, s = image.scale
        let rect = CGRect(x: f.minX * s, y: f.minY * s, width: max(1, f.width - 24) * s, height: f.height * s)
        guard let cg = image.cgImage?.cropping(to: rect) else { return Data() }
        return UIImage(cgImage: cg).pngData() ?? Data()
    }

    /// The chat once it stops moving (two captures a quarter second apart are the same).
    @discardableResult
    func atRest(_ chat: XCUIElement, _ timeout: TimeInterval = 8) -> Data {
        var last = content(chat)
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            Thread.sleep(forTimeInterval: 0.25)
            let now = content(chat)
            if now == last { return now }
            last = now
        }
        XCTFail("the chat did not come to rest within \(timeout) s")
        return last
    }

    /// A fast fling toward the end, then `touch`.
    func catchFling(_ chat: XCUIElement, _ what: String, _ touch: () -> Void) {
        chat.swipeUp(velocity: .fast)
        let flung = state()
        XCTAssertTrue(["decelerating", "springing"].contains(phase(flung["now"])), "the fling moves (\(what))")
        touch()
        let caught = state()
        let down = (caught["down"] ?? "").split(separator: ">").map(String.init)
        XCTAssertEqual(down.count, 2, "a touch-down was seen (\(what))")
        XCTAssertTrue(["decelerating", "springing"].contains(phase(down.first)), "\(what) came down while the fling moved")
        XCTAssertEqual(phase(down.last), "held", "\(what) stopped it at touch-down")
        XCTAssertEqual(offset(caught["up"]), offset(down.last), accuracy: 0.01, "no motion while the finger was down (\(what))")
        XCTAssertGreaterThan(offset(down.last), offset(flung["now"]), "the fling moved before \(what)")
        XCTAssertEqual(caught["taps"], flung["taps"], "the lift of \(what) tapped nothing")
        XCTAssertEqual(phase(caught["now"]), "idle", "at rest after \(what)")
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(offset(state()["now"]), offset(caught["up"]), accuracy: 0.01, "the fling caught by \(what) does not move on")
    }

    func testScrollsUnderTheFinger() {
        app.launchArguments = ["-YahuiReset", "-appearanceTheme", "light"]
        app.launchEnvironment["YAHUI_UITEST_DEMO"] = "1"
        app.launchEnvironment["YAHUI_UITEST_DEMO_LONG"] = "1"
        app.launch()

        // Settings › Appearance › Renderer: ZeroKit; Show frame rate is offered only then.
        app.showHomeTab("Settings")
        wait(el("settings.appearance"), 10, "Settings › Appearance").tap()
        wait(el("settings.renderer"), 5, "the Renderer picker")
        XCTAssertFalse(el("settings.showFrameRate").exists, "Show frame rate only with ZeroKit")
        wait(app.buttons["ZeroKit (Beta)"], 5, "the ZeroKit segment").tap()
        wait(el("settings.showFrameRate"), 5, "Show frame rate")
        shot("zk-00-settings")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // The demo conversation, drawn by ZeroKit above the message box.
        app.showHomeTab("Machines")
        wait(el("home.row.kingfish"), 15, "kingfish on build-box").tap()
        let chat = wait(el("pane.chat.zerokit"), 15, "the ZeroKit chat")
        wait(el("composer.box"), 15, "the message box")
        XCTAssertFalse(app.webViews.firstMatch.exists, "no chat page")
        let bottom = atRest(chat)
        // At the latest message: following it, and no "Latest" pill.
        XCTAssertEqual(state()["follow"], "1", "follows the latest message")
        XCTAssertFalse(el("latest-pill").exists, "no Latest pill at the bottom")
        shot("zk-01-bottom")

        // Slow drags: the content follows the finger and stays where it is left.
        let upper = chat.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        let lower = chat.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        upper.press(forDuration: 0.05, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0.3)
        let middle = atRest(chat)
        XCTAssertNotEqual(middle, bottom, "a drag down shows earlier messages")
        shot("zk-02-middle")
        lower.press(forDuration: 0.05, thenDragTo: upper, withVelocity: .slow, thenHoldForDuration: 0.3)
        upper.press(forDuration: 0.05, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0.3)

        // Flings to the top.
        for _ in 0..<6 { chat.swipeDown(velocity: .fast) }
        let top = atRest(chat)
        XCTAssertNotEqual(top, middle, "flings reach earlier messages")
        // At the start, the first row below the top bar: the content's top inset covers the bar.
        let atTop = state()
        XCTAssertEqual(offset(atTop["now"]), 0, accuracy: 0.5, "at the start")
        let bar = wait(el("pane.back"), 5, "the back button").frame.maxY
        let inset = Double(atTop["insetTop"] ?? "") ?? 0
        XCTAssertGreaterThanOrEqual(Double(chat.frame.minY) + inset, Double(bar), "the content starts below the top bar")
        shot("zk-03-top")

        // A fling caught by a touch: the touch-down stops it where it is, its lift taps nothing, and it stays
        // there. A quick tap, then a touch held still.
        let centre = chat.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        catchFling(chat, "a tap") { centre.tap() }
        for _ in 0..<6 { chat.swipeDown(velocity: .fast) }
        atRest(chat)
        catchFling(chat, "a held touch") { centre.press(forDuration: 0.4) }
        atRest(chat)
        shot("zk-04-caught")

        // Back to the latest messages.
        for _ in 0..<8 { chat.swipeUp(velocity: .fast) }
        atRest(chat)
        shot("zk-05-end")
    }
}
