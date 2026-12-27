import UIKit
import XCTest

/// Switching tabs by touch never brings the software keyboard up: with it up for a chat's message box or a terminal,
/// a tap on another tab in the tab strip takes it down once, and it stays down (no message box or terminal of the new
/// tab takes it); a tap on a box brings it up again. On the debug build's made-up fleet with kingfish's second tab
/// (`YAHUI_UITEST_DEMO_SECOND_TAB`: Plan, a chat), its first tab a chat, or (`YAHUI_UITEST_DEMO_TICKER`) two chats and
/// the Ticker shell, whose view opens. Needs the Simulator's software keyboard (its window open); without it the
/// tests are skipped.
final class PadTabKeyboardTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "iPad only")
        continueAfterFailure = false
        app = XCUIApplication()
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    func el(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    func hasFocus(_ e: XCUIElement) -> Bool { (e.value(forKey: "hasKeyboardFocus") as? Bool) ?? false }

    func waitFor(_ t: TimeInterval, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(t)
        while Date() < end { if cond() { return true }; RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        return cond()
    }

    @discardableResult
    func wait(_ e: XCUIElement, _ t: TimeInterval = 15, _ what: String) -> XCUIElement {
        XCTAssertTrue(e.waitForExistence(timeout: t), "missing \(what)")
        return e
    }

    /// kingfish's tabs (DemoClient: build-box's second workspace).
    let first = "m-build-w1-t0", second = "m-build-w1-t1"
    func tab(_ id: String) -> XCUIElement { el("tab.capsule.\(id)") }

    /// The software keyboard as drawn (a hardware keyboard's key bar alone is not it).
    var softwareKeyboard: Bool {
        let kb = app.keyboards.firstMatch
        return kb.exists && kb.frame.height > 150
    }

    var fields: [XCUIElement] { app.descendants(matching: .any).matching(identifier: "composer.field").allElementsBoundByIndex }
    var terminals: [XCUIElement] { app.descendants(matching: .any).matching(identifier: "terminal.surface").allElementsBoundByIndex }
    /// A message box's field or a terminal holds the keyboard.
    var somethingHolds: Bool { fields.contains { hasFocus($0) } || terminals.contains { hasFocus($0) } }

    /// The demo with kingfish's two tabs, its first one shown; `ticker`: two chats and Ticker's shell in it.
    func open(web: Bool = false, ticker: Bool = false) {
        app.launchArguments = ["-YahuiReset", "-appearanceTheme", "light"] + (web ? XCUIApplication.webRenderer : [])
        app.launchEnvironment["YAHUI_UITEST_DEMO"] = "1"
        app.launchEnvironment["YAHUI_UITEST_DEMO_SECOND_TAB"] = "1"
        if ticker {
            app.launchEnvironment["YAHUI_UITEST_DEMO_CHATS"] = "3"
            app.launchEnvironment["YAHUI_UITEST_DEMO_TICKER"] = "1"
        }
        app.launch()
        if !el("sidebar.settings").waitForExistence(timeout: 20), app.buttons["Show Sidebar"].exists { app.buttons["Show Sidebar"].tap() }
        let all = el("sidebar.tab.all")
        if all.waitForExistence(timeout: 10) { all.tap() }
        wait(el("home.row.kingfish"), 20, "kingfish on build-box").tap()
        // Three plates beside the sidebar do not all fit: without it.
        if ticker {
            sleep(2)
            if app.buttons["Hide Sidebar"].exists { app.buttons["Hide Sidebar"].tap(); sleep(2) }
        }
        wait(tab(second), 15, "kingfish's second tab in the tab strip")
        // Each tab shown once, so each has its chat (and its box) made before the keyboard is brought up.
        tab(second).tap()
        wait(el("composer.field"), 15, "Plan's message box")
        tab(first).tap()
        wait(el("composer.field"), 15, "the first tab's message box")
        sleep(1)
    }

    /// Taps `e` until the software keyboard is up (an iPad plate not yet focused takes the first tap for the focus).
    func raiseKeyboard(_ e: XCUIElement, _ what: String) throws {
        for _ in 0..<3 where !softwareKeyboard {
            e.tap()
            _ = waitFor(3) { self.softwareKeyboard }
        }
        guard softwareKeyboard else {
            // A Simulator run without its window may keep a hardware keyboard connected: nothing here can be seen.
            if !app.keyboards.firstMatch.exists || app.keyboards.firstMatch.frame.height <= 150 {
                throw XCTSkip("no software keyboard: the Simulator has a hardware keyboard connected (\(app.keyboards.firstMatch.frame))")
            }
            return XCTFail("\(what): the software keyboard up")
        }
        sleep(1)
    }

    /// After a tab switch: the keyboard goes down and stays down for two seconds, nothing of the new tab holds it.
    func assertKeyboardStaysDown(_ what: String) {
        XCTAssertTrue(waitFor(5) { !self.app.keyboardShown }, "\(what): the keyboard went down: \(app.keyboards.firstMatch.frame)")
        let back = waitFor(2) { self.app.keyboardShown || self.somethingHolds }
        XCTAssertFalse(back, "\(what): the keyboard stays down and no box or terminal holds it (keyboard \(app.keyboards.firstMatch.frame), "
                       + "boxes \(fields.map { hasFocus($0) }), terminals \(terminals.map { hasFocus($0) }))")
    }

    /// The keyboard up for the first tab's box; a tap on Plan's tab: down, and it stays down; a tap on Plan's box: up.
    func chatToChat(web: Bool) throws {
        open(web: web)
        try raiseKeyboard(el("composer.field"), "the first tab's box")
        XCTAssertTrue(fields.contains { hasFocus($0) }, "the first tab's box holds the keyboard")
        tab(second).tap()
        assertKeyboardStaysDown("from a chat's box to Plan's tab")
        let plan = wait(el("composer.field"), 5, "Plan's message box")
        plan.tap()
        XCTAssertTrue(waitFor(5) { self.softwareKeyboard && self.hasFocus(plan) }, "a tap on Plan's box brings the keyboard up")
        // And back to the first tab.
        tab(first).tap()
        assertKeyboardStaysDown("from Plan's box back to the first tab")
    }

    func testSwitchingTabsLeavesTheKeyboardDown() throws { try chatToChat(web: false) }

    func testSwitchingTabsLeavesTheKeyboardDownWebChat() throws { try chatToChat(web: true) }

    /// The keyboard up for Ticker's shell; a tap on Plan's tab: down, and it stays down. Plan's box brings it up; a tap
    /// on the first tab, whose focused pane is Ticker's shell: down, and the shell does not take it. A tap on the shell
    /// brings it up.
    func testSwitchingTabsLeavesTheKeyboardDownFromATerminal() throws {
        open(ticker: true)
        let term = wait(el("terminal.surface"), 20, "Ticker's shell")
        try raiseKeyboard(term, "Ticker's shell")
        tab(second).tap()
        assertKeyboardStaysDown("from the shell to Plan's tab")
        let plan = wait(el("composer.field"), 5, "Plan's message box")
        plan.tap()
        XCTAssertTrue(waitFor(5) { self.softwareKeyboard && self.hasFocus(plan) }, "a tap on Plan's box brings the keyboard up")
        tab(first).tap()
        assertKeyboardStaysDown("from Plan's box to the tab whose focused pane is the shell")
        let back = wait(el("terminal.surface"), 10, "Ticker's shell again")
        back.tap()
        XCTAssertTrue(waitFor(5) { self.softwareKeyboard }, "a tap on the focused shell brings the keyboard up")
    }
}
