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

    /// The screen below the status bar (its clock changes) and left of the strip where a scroll bar fades, once it
    /// stops changing.
    @discardableResult
    func screenAtRest(_ timeout: TimeInterval = 8) -> Data {
        func capture() -> Data {
            let image = XCUIScreen.main.screenshot().image
            let s = image.scale, w = image.size.width, h = image.size.height
            guard let cg = image.cgImage?.cropping(to: CGRect(x: 0, y: 60 * s, width: (w - 24) * s, height: (h - 60) * s)) else { return Data() }
            return UIImage(cgImage: cg).pngData() ?? Data()
        }
        var last = capture()
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            Thread.sleep(forTimeInterval: 0.3)
            let now = capture()
            if now == last { return now }
            last = now
        }
        XCTFail("the screen did not come to rest within \(timeout) s")
        return last
    }

    /// The same three places of the conversation, by the same gestures on the screen: the latest messages, a slow
    /// drag back from there, the start. Returns where `latest` (the button back to the latest message) is at the start.
    func walkEdges(_ tag: String, latest: XCUIElement) -> CGRect {
        screenAtRest()
        shot("edge-\(tag)-1-bottom")
        let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        upper.press(forDuration: 0.05, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0.3)
        screenAtRest()
        shot("edge-\(tag)-2-middle")
        for _ in 0..<6 { app.swipeDown(velocity: .fast) }
        screenAtRest()
        shot("edge-\(tag)-3-top")
        let frame = wait(latest, 5, "the \(tag) Latest button at the start").frame
        print("latest button (\(tag)): \(frame)")
        return frame
    }

    /// The demo conversation drawn by the chat page, then by ZeroKit, at the same places: the edges under the status
    /// bar and the top bar and above the message box, side by side in the screenshots.
    func testEdgesBesideTheChatPage() {
        app.launchArguments = ["-YahuiReset", "-appearanceTheme", "light"]
        app.launchEnvironment["YAHUI_UITEST_DEMO"] = "1"
        app.launchEnvironment["YAHUI_UITEST_DEMO_LONG"] = "1"
        app.launch()
        app.showHomeTab("Machines")
        wait(el("home.row.kingfish"), 15, "kingfish on build-box").tap()
        wait(el("pane.chat"), 15, "the chat page")
        wait(el("composer.box"), 15, "the message box")
        Thread.sleep(forTimeInterval: 1.5)
        let webLatest = walkEdges("web", latest: app.webViews.buttons["Jump to latest"])
        // Back to the latest messages, where the ZeroKit chat then opens too.
        for _ in 0..<8 { app.swipeUp(velocity: .fast) }
        screenAtRest()

        wait(el("pane.back"), 5, "the back button").tap()
        app.showHomeTab("Settings")
        wait(el("settings.appearance"), 10, "Settings › Appearance").tap()
        wait(app.buttons["ZeroKit (Beta)"], 5, "the ZeroKit segment").tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.showHomeTab("Machines")
        wait(el("home.row.kingfish"), 15, "kingfish on build-box").tap()
        wait(el("pane.chat.zerokit"), 15, "the ZeroKit chat")
        let zkLatest = walkEdges("zk", latest: el("latest-pill"))
        // The Latest button where the chat page puts its own: centred on the same point above the message box.
        XCTAssertEqual(zkLatest.midY, webLatest.midY, accuracy: 2, "the Latest buttons' heights: \(zkLatest) / \(webLatest)")
        XCTAssertEqual(zkLatest.midX, webLatest.midX, accuracy: 2, "the Latest buttons centred alike")
    }

    /// The first region drawn whose id begins with `prefix` (the canvas's accessibility elements are its hit
    /// regions, as taps take them).
    func region(_ prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
    }

    /// The sideways zones drawn and their offsets (`hx=id@offset,…`).
    func zones(_ s: [String: String]) -> [String: Double] {
        var d: [String: Double] = [:]
        for part in (s["hx"] ?? "").split(separator: ",") {
            guard let at = part.lastIndex(of: "@") else { continue }
            d[String(part[..<at])] = Double(part[part.index(after: at)...])
        }
        return d
    }

    /// A point of the screen.
    func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
    }

    /// On touch: a small button takes taps over 44 pt (a tap beside its drawn edge is its), a wide code block scrolls
    /// sideways under the finger and by a fling while the conversation stays, the back swipe from the screen's edge
    /// over it still goes back, and a tap on the status bar takes the conversation to its start by itself.
    func testTouchTargetsSidewaysCodeAndTheStatusBar() {
        app.launchArguments = ["-YahuiReset", "-appearanceTheme", "light"]
        app.launchEnvironment["YAHUI_UITEST_DEMO"] = "1"
        app.launchEnvironment["YAHUI_UITEST_DEMO_LONG"] = "1"
        app.launch()
        app.showHomeTab("Settings")
        wait(el("settings.appearance"), 10, "Settings › Appearance").tap()
        wait(app.buttons["ZeroKit (Beta)"], 5, "the ZeroKit segment").tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.showHomeTab("Machines")
        wait(el("home.row.kingfish"), 15, "kingfish on build-box").tap()
        var chat = wait(el("pane.chat.zerokit"), 15, "the ZeroKit chat")
        atRest(chat)

        // Back from the latest messages until the code block's Copy button is in the upper part of the chat: the
        // finger down while it is above that (or not drawn yet), up while it is below.
        let copy = region("copy-code:")
        var placed = false
        for _ in 0..<16 {
            let top = chat.frame.minY, h = chat.frame.height
            let y = copy.exists ? copy.frame.minY : -.greatestFiniteMagnitude
            if y > top + 40 && y < top + h * 0.45 { placed = true; break }
            let below = y >= top + h * 0.45
            point(chat.frame.midX, top + h * (below ? 0.65 : 0.3))
                .press(forDuration: 0.05, thenDragTo: point(chat.frame.midX, top + h * (below ? 0.45 : 0.65)),
                       withVelocity: .slow, thenHoldForDuration: 0.3)
            atRest(chat)
        }
        XCTAssertTrue(placed, "the code block's Copy button in the upper part of the chat")

        // The Copy button (drawn 18 pt high) takes taps over 44 × 44; a tap 4 pt inside the top of that, 9 pt above
        // the drawn button, copies.
        let f = copy.frame
        XCTAssertGreaterThanOrEqual(f.height, 43.5, "the Copy button's touch height: \(f)")
        XCTAssertGreaterThanOrEqual(f.width, 43.5, "the Copy button's touch width: \(f)")
        shot("zk-t1-copy")
        let before = state()
        point(f.midX, f.minY + 4).tap()
        shot("zk-t2-copied")
        let tapped = state()
        XCTAssertTrue((tapped["lastTap"] ?? "").hasPrefix("copy-code:"), "the tap beside the drawn button copied")
        XCTAssertEqual(int(tapped["taps"]), int(before["taps"]) + 1, "one tap acted")
        XCTAssertEqual(offset(tapped["now"]), offset(before["now"]), accuracy: 0.5, "a tap does not scroll")
        atRest(chat)

        // Sideways in the code: the code follows the finger to its end and stays there; a fling back glides to its
        // start. The conversation does not move.
        let page = offset(tapped["now"])
        let start = zones(tapped)
        let code = start.keys.first { $0.hasPrefix("code:") }
        XCTAssertNotNil(code, "the code block is a sideways zone: \(tapped["hx"] ?? "")")
        guard let code else { return }
        let y = f.maxY + 60
        let right = point(chat.frame.width * 0.8, y), left = point(chat.frame.width * 0.25, y)
        right.press(forDuration: 0.05, thenDragTo: left, withVelocity: .slow, thenHoldForDuration: 0.3)
        atRest(chat)
        let dragged = state()
        XCTAssertGreaterThan(zones(dragged)[code] ?? 0, (start[code] ?? 0) + 20, "the code moved sideways: \(dragged["hx"] ?? "")")
        XCTAssertEqual(offset(dragged["now"]), page, accuracy: 0.5, "the conversation stayed")
        shot("zk-t3-sideways")
        left.press(forDuration: 0.02, thenDragTo: right, withVelocity: .fast, thenHoldForDuration: 0)
        atRest(chat)
        let flung = state()
        XCTAssertEqual(zones(flung)[code] ?? -1, 0, accuracy: 0.5, "a fling back reaches the start: \(flung["hx"] ?? "")")
        XCTAssertEqual(offset(flung["now"]), page, accuracy: 0.5, "the conversation stayed")

        // The back swipe from the left edge across the code block goes back.
        point(2, y).press(forDuration: 0.05, thenDragTo: point(chat.frame.width * 0.85, y), withVelocity: .default,
                          thenHoldForDuration: 0)
        wait(el("home.row.kingfish"), 10, "the pane list after the edge swipe").tap()
        chat = wait(el("pane.chat.zerokit"), 15, "the ZeroKit chat again")
        atRest(chat)

        // The status bar: a tap takes the conversation to its start by itself. A tap at the status bar from the test
        // has not reached the chat in the Simulator, also with its scroll view the only one taking status bar taps
        // (`stt`; with more than one UIKit scrolls none): the checks are expected to fail until it does.
        let away = state()
        XCTAssertGreaterThan(offset(away["now"]), 200, "away from the start")
        let statusBar = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 20))
        let known = XCTExpectedFailure.Options()
        known.isStrict = false
        continueAfterFailure = true
        XCTExpectFailure("a status bar tap from the test has not reached the chat", options: known) {
            statusBar.tap()
            let asked = state()
            XCTAssertEqual(int(asked["topTaps"]), int(away["topTaps"]) + 1,
                           "the status bar tap reached the chat; scroll views taking it: \(away["stt"] ?? "")")
            atRest(chat)
            XCTAssertEqual(offset(state()["now"]), 0, accuracy: 0.5, "at the start")
        }
        continueAfterFailure = false
        shot("zk-t4-top")

        // From further down again, a touch right after the status bar tap: when it came down while the conversation
        // moved, it stops it there and it stays.
        for _ in 0..<4 { chat.swipeUp(velocity: .fast) }
        atRest(chat)
        let down = state()
        statusBar.tap()
        chat.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let caught = state()
        let seen = (caught["down"] ?? "").split(separator: ">").map(String.init)
        print("status bar then touch: from \(down["now"] ?? "") down \(caught["down"] ?? "") now \(caught["now"] ?? "")")
        if seen.count == 2 && phase(seen.first) == "animating" {
            XCTAssertEqual(phase(seen.last), "held", "the touch stopped the scroll to the start")
            XCTAssertGreaterThan(offset(seen.last), 0.5, "stopped before the start")
            Thread.sleep(forTimeInterval: 0.6)
            XCTAssertEqual(offset(state()["now"]), offset(seen.last), accuracy: 0.5, "and it stays")
        }
        atRest(chat)
        shot("zk-t5-after-status-bar-and-touch")
    }

    /// Home, and time for the app to reach the background. Whether it did is read from the chat's state on return
    /// (`suspends`): the reported application state is not reliable right after the press.
    func leave() {
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        shot("zk-suspend-away")
    }

    /// Back to the app, then until it is in the foreground.
    func comeBack() {
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "the app came back")
    }

    func int(_ value: String?) -> Int { Int(value ?? "") ?? -1 }

    /// The canvas draws nothing while the app is in the background, also when the appearance changes there (as for
    /// the system's snapshots): no frame is built between suspend and resume. On return it is not suspended, draws
    /// again and scrolls under the finger. A fling running when the app leaves stops where it was and does not move on.
    func testSuspendsDrawingInTheBackground() {
        let device = XCUIDevice.shared
        let appearance = device.appearance
        addTeardownBlock { XCUIDevice.shared.appearance = appearance }
        device.appearance = .light
        // The theme follows the system, so an appearance change in the background asks the canvas to draw.
        app.launchArguments = ["-YahuiReset", "-appearanceTheme", "system"]
        app.launchEnvironment["YAHUI_UITEST_DEMO"] = "1"
        app.launchEnvironment["YAHUI_UITEST_DEMO_LONG"] = "1"
        app.launch()
        app.showHomeTab("Settings")
        wait(el("settings.appearance"), 10, "Settings › Appearance").tap()
        wait(app.buttons["ZeroKit (Beta)"], 5, "the ZeroKit segment").tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.showHomeTab("Machines")
        wait(el("home.row.kingfish"), 15, "kingfish on build-box").tap()
        var chat = wait(el("pane.chat.zerokit"), 15, "the ZeroKit chat")
        atRest(chat)
        let before = state()
        XCTAssertEqual(before["suspended"], "0", "drawing before leaving")
        XCTAssertGreaterThan(int(before["frames"]), 0, "frames were built")

        // Away, with the appearance changed and changed back meanwhile.
        leave()
        device.appearance = .dark
        Thread.sleep(forTimeInterval: 1.5)
        device.appearance = .light
        Thread.sleep(forTimeInterval: 1.5)
        comeBack()
        chat = wait(el("pane.chat.zerokit"), 10, "the ZeroKit chat after return")
        atRest(chat)
        let back = state()
        shot("zk-suspend-01-back")
        XCTAssertEqual(int(back["suspends"]), int(before["suspends"]) + 1, "suspended once in the background")
        XCTAssertGreaterThanOrEqual(int(back["framesAtSuspend"]), int(before["frames"]), "the count at suspend")
        XCTAssertEqual(int(back["framesAtResume"]), int(back["framesAtSuspend"]), "no frame built in the background")
        XCTAssertEqual(back["suspended"], "0", "not suspended after return")
        XCTAssertGreaterThan(int(back["frames"]), int(back["framesAtResume"]), "drawn again after return")

        // A drag scrolls again.
        let upper = chat.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        let lower = chat.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        upper.press(forDuration: 0.05, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0.3)
        atRest(chat)
        let dragged = state()
        XCTAssertLessThan(offset(dragged["now"]), offset(back["now"]) - 50, "a drag down after return shows earlier messages")
        shot("zk-suspend-02-dragged")

        // A fling toward the start, and away while it moves.
        chat.swipeDown(velocity: .fast)
        let flung = state()
        XCTAssertTrue(["decelerating", "springing"].contains(phase(flung["now"])), "the fling moves")
        leave()
        Thread.sleep(forTimeInterval: 1.5)
        comeBack()
        chat = wait(el("pane.chat.zerokit"), 10, "the ZeroKit chat after the second return")
        let caught = state()
        XCTAssertEqual(int(caught["suspends"]), int(back["suspends"]) + 1, "suspended again")
        XCTAssertEqual(int(caught["framesAtResume"]), int(caught["framesAtSuspend"]), "no frame built in the background")
        XCTAssertEqual(phase(caught["now"]), "idle", "the fling stopped")
        XCTAssertEqual(offset(caught["now"]), Double(caught["offsetAtSuspend"] ?? "") ?? .nan, accuracy: 0.5,
                       "where it was when the app left")
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(offset(state()["now"]), offset(caught["now"]), accuracy: 0.01, "and it does not move on")
        shot("zk-suspend-03-fling-back")

        // The app switcher opened from the app (a swipe up from the bottom edge, held): its card, for the screenshot.
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.998))
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        edge.press(forDuration: 0.05, thenDragTo: middle, withVelocity: XCUIGestureVelocity(600), thenHoldForDuration: 1.2)
        Thread.sleep(forTimeInterval: 1)
        shot("zk-suspend-04-switcher")
        comeBack()
        _ = state()
    }
}
