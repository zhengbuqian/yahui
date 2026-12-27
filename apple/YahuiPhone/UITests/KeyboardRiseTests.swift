import UIKit
import XCTest

/// The message box rides on the software keyboard's top edge while the keyboard rises and falls: read in every display
/// frame of the motion by the debug build's keyboard probe (`keyboard.motion`, `KeyboardMotionProbe`, with
/// `YAHUI_UITEST_KEYBOARD`): the bottom of the box's field and the keyboard's top, both as drawn. The field starts to
/// move soon after the keyboard, takes many places on the way (it moves, it does not jump), and from its third sample
/// after its first move it is as far along its way as the keyboard is along its own, within a few points. On the
/// iPhone (the pane screen) and on an iPad plate with a docked keyboard, with the chat drawn by ZeroKit and by the page.
final class KeyboardRiseTests: XCTestCase {
    let env = ProcessInfo.processInfo.environment
    var app: XCUIApplication!
    /// The chat is a plate in the window's layout (`open`).
    var plates = false

    override func setUpWithError() throws {
        continueAfterFailure = true
        app = XCUIApplication()
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
    }

    func el(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    @discardableResult
    func wait(_ e: XCUIElement, _ t: TimeInterval = 15, _ what: String) -> XCUIElement {
        XCTAssertTrue(e.waitForExistence(timeout: t), "missing \(what)")
        return e
    }

    func waitFor(_ timeout: TimeInterval, _ ok: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            if ok() { return true }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < end
        return ok()
    }

    func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// The demo, kingfish's chat open (the iPhone's pane screen, or a plate in the window's layout: an iPad, a
    /// foldable iPhone's inner screen), drawn by ZeroKit or by the page.
    func open(web: Bool) {
        app.launchArguments = ["-YahuiReset", "-appearanceTheme", "light"] + (web ? XCUIApplication.webRenderer : [])
        app.launchEnvironment["YAHUI_UITEST_DEMO"] = "1"
        app.launchEnvironment["YAHUI_UITEST_KEYBOARD"] = "1"
        app.launch()
        if UIDevice.current.userInterfaceIdiom == .pad {
            plates = true
        } else {
            _ = el("home.row.meadow").waitForExistence(timeout: 20)
            plates = app.buttons["Hide Sidebar"].exists || app.buttons["Show Sidebar"].exists
        }
        if plates {
            if !el("sidebar.settings").waitForExistence(timeout: 20), app.buttons["Show Sidebar"].exists { app.buttons["Show Sidebar"].tap() }
            let all = el("sidebar.tab.all")
            if all.waitForExistence(timeout: 10) { all.tap() }
        } else {
            app.showHomeTab("All")
        }
        wait(el("home.row.kingfish"), 20, "kingfish on build-box").tap()
        if web {
            XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 20), "the chat page")
        } else {
            wait(el("pane.chat.zerokit"), 20, "the ZeroKit chat")
        }
        wait(el("composer.field"), 15, "the message box's field")
        Thread.sleep(forTimeInterval: 1.5)
    }

    /// One motion's samples: the frame change they belong to, ms, the field's bottom, the keyboard view's top, the
    /// announced keyboard's top and the shown chat's bottom (nil where not read).
    struct Sample { let change: Int; let ms: Int; let field: Double?; let view: Double?; let keyboard: Double?; let chat: Double? }

    func motion() -> [Sample] {
        let value = wait(el("keyboard.motion"), 5, "the keyboard probe").value as? String ?? ""
        var samples: [Sample] = []
        for part in value.split(separator: " ") where part.hasPrefix("d=") { print("keyboard motion announced \(part)") }
        for part in value.split(separator: " ") where part.hasPrefix("s=") {
            for s in part.dropFirst(2).split(separator: ";") {
                let v = s.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                guard v.count == 6, let change = Int(v[0]), let ms = Int(v[1]) else { continue }
                // The keyboard as drawn where its view is on screen; the announced motion otherwise (the same, to 0.1 pt,
                // except before the change's first commit, where the announced view's layer has no presentation yet).
                samples.append(Sample(change: change, ms: ms, field: Double(v[2]), view: Double(v[3]), keyboard: Double(v[3]) ?? Double(v[4]),
                                      chat: Double(v[5])))
            }
        }
        return samples
    }

    /// The field moved with the keyboard in every sample of the last motion (`what`), as the system moves what stands on
    /// the keyboard's safe area: for each frame change of the keyboard, from where the field was as the change began to
    /// where it is as it ends, as far along its way as the keyboard is along its own, so with the keyboard's curve and
    /// duration from the first frame to the last; within a few points at every sample. In the change that moved the
    /// keyboard furthest (the software keyboard coming or going) the field took several places on the way.
    func assertRides(_ what: String) {
        let all = motion()
        let f = { (v: Double?) in v.map { String(format: "%.1f", $0) } ?? "-" }
        let log = all.map { "\($0.change)/\($0.ms):\(f($0.field))/\(f($0.view))/\(f($0.keyboard))" }.joined(separator: " ")
        print("keyboard motion \(what): \(log)")
        let samples = all.filter { $0.field != nil && $0.keyboard != nil }
        let changes = Dictionary(grouping: samples, by: \.change).values.map { $0.sorted { $0.ms < $1.ms } }
        guard let main = changes.max(by: { abs($0.last!.keyboard! - $0.first!.keyboard!) < abs($1.last!.keyboard! - $1.first!.keyboard!) }) else {
            return XCTFail("\(what): no samples of the field and the keyboard: \(log)")
        }
        XCTAssertGreaterThan(abs(main.last!.keyboard! - main.first!.keyboard!), 200, "\(what): the software keyboard moved")
        var worst = 0.0, at = -1
        for c in changes {
            let k0 = c.first!.keyboard!, k1 = c.last!.keyboard!, f0 = c.first!.field!, f1 = c.last!.field!
            guard abs(k1 - k0) > 20 else { continue }
            guard let moved = c.firstIndex(where: { abs($0.field! - f0) >= 0.5 }) else {
                XCTFail("\(what): the field did not move while the keyboard moved \(abs(k1 - k0)) pt: \(log)")
                continue
            }
            let first = c[moved]
            print("keyboard motion \(what): the field's first move at \(first.ms - c.first!.ms) ms, the keyboard \(((first.keyboard! - k0) / (k1 - k0) * 100).rounded())% of its way")
            // The app draws no frame at the very start of the motion (its main thread is held up by the keyboard's own setup), so the field's first move may come late and its first drawn places may lag; from the third sample after it the field is where the keyboard's progress puts it.
            XCTAssertLessThanOrEqual(first.ms - c.first!.ms, 250, "\(what): the field's first move came \(first.ms - c.first!.ms) ms after the keyboard's motion began: \(log)")
            for s in c[moved...].dropFirst(3) {
                let off = abs(s.field! - (f0 + (f1 - f0) * (s.keyboard! - k0) / (k1 - k0)))
                if off > worst { worst = off; at = s.ms }
            }
        }
        XCTAssertLessThanOrEqual(worst, 8, "\(what): the field was \(worst) pt off the keyboard's motion at \(at) ms: \(log)")
        let places = Set(main.map { ($0.field! * 2).rounded() / 2 })
        XCTAssertGreaterThanOrEqual(places.count, 6, "\(what): the field took \(places.count) places on the way: \(log)")
        // The announced keyboard against the system's keyboard view, where that is on screen (for the report).
        let apart = all.compactMap { s in s.view.flatMap { v in s.keyboard.map { abs(v - $0) } } }.max() ?? -1
        print("keyboard motion \(what): announced and drawn keyboard at most \(f(apart)) pt apart")
    }

    /// The keyboard rises for a tap on the box's field and goes down for a tap on the conversation (the iPad: its own
    /// dismiss key); the field rides on its edge both ways.
    func riseAndFall(_ name: String) {
        let field = el("composer.field")
        field.tap()
        // An iPad plate not yet focused takes the first tap for the focus alone.
        if !waitFor(3, { self.app.keyboardShown }) { field.tap() }
        XCTAssertTrue(waitFor(5) { self.app.keyboardShown }, "\(name): the keyboard")
        Thread.sleep(forTimeInterval: 1.5)
        // A phone's keyboard is always docked (held wide, the foldable's inner screen gives its keys a frame narrower
        // than the window, which `keyboardFloats` reads as floating).
        if UIDevice.current.userInterfaceIdiom == .pad { XCTAssertFalse(app.keyboardFloats, "\(name): the keyboard is docked") }
        shot("\(name)-up")
        assertRides("\(name) rising")
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertTrue(app.putKeyboardAway(), "\(name): the keyboard put away")
        } else if plates {
            // A foldable's inner screen: its keyboard has no dismiss key; a tap on the conversation, as on the iPhone.
            let chat = app.webViews.firstMatch.exists ? app.webViews.firstMatch : el("pane.chat.zerokit")
            chat.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        } else {
            let top = app.windows.firstMatch.frame.minY
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 200, dy: top + 200)).tap()
        }
        XCTAssertTrue(waitFor(5) { !self.app.keyboardShown }, "\(name): the keyboard went")
        Thread.sleep(forTimeInterval: 1.5)
        shot("\(name)-down")
        assertRides("\(name) falling")
    }

    func testZeroKitBoxRidesTheKeyboard() {
        open(web: false)
        riseAndFall(UIDevice.current.userInterfaceIdiom == .pad ? "pad-zerokit" : "phone-zerokit")
    }

    func testWebChatBoxRidesTheKeyboard() {
        open(web: true)
        riseAndFall(UIDevice.current.userInterfaceIdiom == .pad ? "pad-web" : "phone-web")
    }

    /// A plate turned with the keyboard up (an iPad; a foldable's inner screen), and turned back: once each turn has
    /// ended the box is on the keyboard's edge again, as far above the keyboard as before the turn (a turn announces a
    /// keyboard change with no motion of its own).
    func testTheBoxStaysOnTheKeyboardThroughATurn() throws {
        open(web: false)
        try XCTSkipUnless(plates, "the window's layout only")
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        defer { if !pad { XCUIDevice.shared.orientation = .portrait } }
        let field = el("composer.field")
        field.tap()
        if !waitFor(3, { self.app.keyboardShown }) { field.tap() }
        XCTAssertTrue(waitFor(5) { self.app.keyboardShown }, "the keyboard")
        Thread.sleep(forTimeInterval: 1.5)
        let keys = app.keyboards.firstMatch
        let gap = { keys.frame.minY - field.frame.maxY }
        let before = gap()
        let window = app.windows.firstMatch.frame.size
        shot("turn-landscape")
        let turns: [(UIDeviceOrientation, String)] = pad ? [(.portrait, "portrait"), (.landscapeLeft, "landscape-again")]
            : [(.landscapeLeft, "turned"), (.portrait, "back")]
        for (orientation, name) in turns {
            XCUIDevice.shared.orientation = orientation
            Thread.sleep(forTimeInterval: 2)
            shot("turn-\(name)")
            // The foldable's inner screen, held wide or tall, is not turned by the test's device orientation.
            if !pad, name == "turned", app.windows.firstMatch.frame.size == window { throw XCTSkip("the screen did not turn") }
            XCTAssertTrue(app.keyboardShown, "\(name): the keyboard stays up")
            XCTAssertEqual(gap(), before, accuracy: 2, "\(name): the box's bottom \(field.frame.maxY), the keyboard's top \(keys.frame.minY)")
        }
    }
}
