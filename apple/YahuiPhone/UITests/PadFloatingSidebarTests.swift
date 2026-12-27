import UIKit
import XCTest

// The iPad's floating sidebar (Settings › Appearance › Sidebar › Floating sidebar) on the debug build's made-up fleet
// (YAHUI_UITEST_DEMO, DemoClient: no hub), workspace meadow's notes (a shell plate, then a chat plate), held wide.
// - On: the card lies over the plates, which keep their frames shown and hidden (by its button and by a swipe to the
//   left); the tab row starts where it ends.
// - It stays while the user works in it: rows picked, its list scrolled, a chip, the chips scrolled sideways at a large
//   text size, the search field typed in, a row's menu.
// - A touch that begins on the window's content hides it and still acts: a plate tapped is focused, a tab tapped is
//   selected. A key typed into a terminal that holds the keyboard hides it, and the terminal keeps the keyboard.
// - Off: the plates make room beside it, as without the setting.
// - Switched in Settings while the card shows: the other form at once, the card where it was.
// The views' frames come from the debug bridge (YAHUI_CTL `geometry` with YAHUI_UITEST_FRAMES). Pictures (YAHUI_SHOTS,
// YAHUI_THEME): floating-open-<theme>, floating-search-<theme>.

final class PadFloatingSidebarTests: XCTestCase {
    let env = ProcessInfo.processInfo.environment
    var app: XCUIApplication!
    var theme: String { env["YAHUI_THEME"] ?? "light" }

    override func setUpWithError() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "iPad only")
        continueAfterFailure = false
        app = XCUIApplication()
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    func el(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    var win: CGRect { app.windows.firstMatch.frame }
    func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x - win.minX, dy: y - win.minY))
    }
    func waitFor(_ t: TimeInterval = 10, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(t)
        while Date() < end { if cond() { return true }; RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        return cond()
    }
    @discardableResult
    func wait(_ e: XCUIElement, _ t: TimeInterval = 15, _ what: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        XCTAssertTrue(e.waitForExistence(timeout: t), "missing \(what)", file: file, line: line)
        return e
    }
    func hasFocus(_ e: XCUIElement) -> Bool { (e.value(forKey: "hasKeyboardFocus") as? Bool) ?? false }

    var sidebarButton: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == 'Hide Sidebar' OR label == 'Show Sidebar'")).firstMatch
    }
    var floatingCard: XCUIElement { el("sidebar.floating") }
    /// meadow's tabs (DemoClient: studio's fifth workspace): bench, logs, notes, deploy, docs.
    func meadowTab(_ n: Int) -> XCUIElement { el("tab.capsule.m-studio-w4-t\(n)") }

    /// The screen as the user sees it, its pixels upright, into `$YAHUI_SHOTS/<name>-<theme>.png`.
    func shot(_ name: String) {
        guard let dir = env["YAHUI_SHOTS"] else { return }
        let image = XCUIScreen.main.screenshot().image
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        let (w, h) = (image.size.width, image.size.height)
        let turn = (w > h) != XCUIDevice.shared.orientation.isLandscape
        let out = UIGraphicsImageRenderer(size: turn ? CGSize(width: h, height: w) : image.size, format: format).image { c in
            let g = c.cgContext
            if turn, XCUIDevice.shared.orientation == .landscapeRight { g.translateBy(x: h, y: 0); g.rotate(by: .pi / 2) }
            else if turn { g.translateBy(x: 0, y: w); g.rotate(by: -.pi / 2) }
            image.draw(at: .zero)
        }
        try? out.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(theme).png"))
    }

    /// The app's state as the debug bridge reports it (`geometry`), asked now: its answer is newer than the ask.
    func geometry() -> [String: Any] {
        guard let dir = env["YAHUI_CTL"] else { return [:] }
        let fm = FileManager.default
        let asked = Date()
        fm.createFile(atPath: dir + "/geometry", contents: Data())
        var answer: Data?
        _ = waitFor(10) {
            guard !fm.fileExists(atPath: dir + "/geometry"),
                  let at = (try? fm.attributesOfItem(atPath: dir + "/geometry.out"))?[.modificationDate] as? Date, at > asked
            else { return false }
            answer = fm.contents(atPath: dir + "/geometry.out")
            return answer != nil
        }
        return answer.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    /// The plates' frames by pane (`debugFrame` "plate:…"), in the window's coordinates.
    func plates(file: StaticString = #filePath, line: UInt = #line) throws -> [String: CGRect] {
        guard env["YAHUI_CTL"] != nil else { throw XCTSkip("the plates' frames come from the debug bridge: YAHUI_CTL") }
        let raw = geometry()["frames"] as? [String: [Double]] ?? [:]
        let p = raw.filter { $0.key.hasPrefix("plate:") }.mapValues { CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) }
        XCTAssertFalse(p.isEmpty, "the plates' frames", file: file, line: line)
        return p
    }

    func same(_ a: [String: CGRect], _ b: [String: CGRect]) -> Bool {
        Set(a.keys) == Set(b.keys) && a.allSatisfy { k, r in
            guard let s = b[k] else { return false }
            return abs(r.minX - s.minX) < 0.5 && abs(r.minY - s.minY) < 0.5 && abs(r.width - s.width) < 0.5 && abs(r.height - s.height) < 0.5
        }
    }

    /// The plate `frame` (its header at the top) is the focused one: its title is marked selected (only the focused
    /// plate's is).
    func focused(_ frame: CGRect) -> Bool {
        app.staticTexts.matching(NSPredicate(format: "selected == true")).allElementsBoundByIndex.contains {
            let f = $0.frame
            return f.midX > frame.minX && f.midX < frame.maxX && f.midY > frame.minY && f.midY < frame.minY + 50
        }
    }

    /// Launched with the setting `floating`, the sidebar shown, meadow picked and its notes tab tapped. Floating, the
    /// tap on the tab hides the card; otherwise the card is hidden by its button.
    func open(floating: Bool, extraArgs: [String] = [], extraEnv: [String: String] = [:]) {
        app.launchArguments = ["-YahuiReset", "-appearanceTheme", theme] + XCUIApplication.appearance(floatingSidebar: floating) + extraArgs
        app.launchEnvironment["YAHUI_UITEST_DEMO"] = "1"
        app.launchEnvironment["YAHUI_UITEST_FRAMES"] = "1"
        for (k, v) in extraEnv { app.launchEnvironment[k] = v }
        if let ctl = env["YAHUI_CTL"] { app.launchEnvironment["YAHUI_CTL"] = ctl }
        app.launch()
        let all = el("sidebar.tab.all")
        if !all.waitForExistence(timeout: 20), sidebarButton.exists { sidebarButton.tap() }
        if all.waitForExistence(timeout: 10) { all.tap() }
        // The simulator drops the first key the runner types after a launch: a key that does nothing (nothing holds
        // the keyboard yet).
        app.typeKey(XCUIKeyboardKey.F1, modifierFlags: [])
        if floating { wait(floatingCard, 10, "the floating card") }
        wait(el("home.row.meadow"), 20, "meadow in the sidebar").tap()
        wait(meadowTab(2), 15, "meadow's notes tab")
        if floating { XCTAssertTrue(floatingCard.exists, "a workspace picked keeps the floating card") }
        meadowTab(2).tap()
        XCTAssertTrue(waitFor(5) { self.meadowTab(2).isSelected }, "notes selected")
        if floating {
            XCTAssertTrue(waitFor(5) { !self.floatingCard.exists }, "a tap on a tab hides the floating card")
        } else {
            sidebar(false)
        }
        sleep(1)
    }

    func sidebar(_ shown: Bool, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(sidebarButton.waitForExistence(timeout: 5), "the sidebar button", file: file, line: line)
        if (sidebarButton.label == "Hide Sidebar") != shown { sidebarButton.tap() }
        XCTAssertTrue(waitFor(5) { (self.sidebarButton.label == "Hide Sidebar") == shown }, "the sidebar \(shown ? "shown" : "hidden")",
                      file: file, line: line)
        sleep(1)
    }

    /// The card is still floating where it was.
    func stays(_ card: CGRect, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        sleep(1)
        XCTAssertTrue(floatingCard.exists, "\(what) keeps the floating card", file: file, line: line)
        let f = floatingCard.frame
        XCTAssertTrue(abs(f.minX - card.minX) < 1 && abs(f.width - card.width) < 1, "\(what): the card where it was: \(f) vs \(card)",
                      file: file, line: line)
    }

    // MARK: - Tests

    /// Floating: shown and hidden, the plates keep their frames; the card lies over the first plate, and the tab row
    /// starts where the card ends (the sidebar button beside it). (Before: no such setting; the card beside the plates
    /// moved them.)
    func test1FloatingThePlatesStayWhereTheyAre() throws {
        open(floating: true)
        let hidden = try plates()
        sidebar(true)
        let card = wait(floatingCard, 5, "the floating card").frame
        let shown = try plates()
        print("PADFLOAT card=\(card) button=\(sidebarButton.frame) hidden=\(hidden) shown=\(shown)")
        XCTAssertTrue(same(hidden, shown), "the plates keep their frames with the card shown: \(hidden) vs \(shown)")
        let first = hidden.values.min { $0.minX < $1.minX } ?? .zero
        XCTAssertTrue(card.intersects(first), "the card lies over the first plate: \(card) \(first)")
        XCTAssertGreaterThanOrEqual(sidebarButton.frame.minX, card.maxX - 1, "the sidebar button beside the card")
        shot("floating-open")
        sidebar(false)
        XCTAssertTrue(same(hidden, try plates()), "the plates keep their frames with the card hidden again")
        // A swipe to the left on the card below its rows hides it too (a row's own swipe shows its actions).
        sidebar(true)
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'home.row.'")).allElementsBoundByIndex
            .map { $0.frame }.filter { card.intersects($0) }
        let foot = [el("sidebar.usage"), el("sidebar.settings")].filter { $0.exists }.map { $0.frame.minY }.min() ?? card.maxY
        guard let lowest = rows.map(\.maxY).max(), foot - lowest > 24 else {
            return XCTFail("room below the rows: rows end \(rows.map(\.maxY).max() ?? -1), the foot at \(foot)")
        }
        let start = at(card.midX, (lowest + foot) / 2)
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -card.width * 0.8, dy: 0)), withVelocity: 600, thenHoldForDuration: 0)
        XCTAssertTrue(waitFor(5) { !self.floatingCard.exists }, "a swipe to the left hides it")
        XCTAssertTrue(same(hidden, try plates()), "the plates keep their frames after the swipe")
    }

    /// At a large text size the chips do not fit the card and scroll sideways under the finger: a swipe to the left on
    /// them scrolls them and keeps the card. (Before: the card's own swipe took it and hid the card.)
    func test7TheChipsScrollSidewaysInTheCard() throws {
        open(floating: true, extraArgs: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        sidebar(true)
        let card = wait(floatingCard, 5, "the floating card").frame
        let all = wait(el("sidebar.tab.all"), 5, "the All chip")
        let chips = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'sidebar.tab.'")).allElementsBoundByIndex
            .filter { !$0.frame.isEmpty }
        print("PADFLOAT large chips card=\(card) \(chips.map { "\($0.identifier) \($0.frame)" })")
        XCTAssertTrue(chips.contains { $0.frame.maxX > card.maxX - 8 }, "the chips do not fit the card at this size")
        let first = all.frame.minX
        let c = at(card.midX, all.frame.midY)
        c.press(forDuration: 0.05, thenDragTo: c.withOffset(CGVector(dx: -150, dy: 0)), withVelocity: 600, thenHoldForDuration: 0.2)
        stays(card, "the chips scrolled sideways")
        XCTAssertLessThan(el("sidebar.tab.all").frame.minX, first - 20, "the chips scrolled: \(el("sidebar.tab.all").frame) from \(first)")
    }

    /// Work in the card keeps it: a workspace picked (another, then meadow again), the list scrolled, a chip tapped,
    /// the chips scrolled sideways where they do not fit, the search field typed in, a row's menu shown and closed.
    func test2WorkInTheCardKeepsIt() throws {
        open(floating: true)
        sidebar(true)
        let card = wait(floatingCard, 5, "the floating card").frame
        wait(el("home.row.kingfish"), 5, "kingfish in the sidebar").tap()
        stays(card, "kingfish picked")
        el("home.row.meadow").tap()
        stays(card, "meadow picked")
        let from = at(card.midX, card.minY + card.height * 0.65)
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -220)), withVelocity: 800, thenHoldForDuration: 0.1)
        stays(card, "the list scrolled")
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 220)), withVelocity: 800, thenHoldForDuration: 0.1)
        stays(card, "the list scrolled back")
        let chips = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'sidebar.tab.'")).allElementsBoundByIndex
            .filter { !$0.frame.isEmpty }
        print("PADFLOAT chips \(chips.map { "\($0.identifier) \($0.frame)" })")
        if let other = chips.first(where: { $0.identifier != "sidebar.tab.all" && $0.frame.maxX < card.maxX && $0.isHittable }) {
            other.tap()
            stays(card, "the \(other.identifier) chip")
        }
        el("sidebar.tab.all").tap()
        stays(card, "the All chip")
        let all = el("sidebar.tab.all").frame
        if chips.contains(where: { $0.frame.maxX > card.maxX - 8 }) {
            let c = at(card.midX, all.midY)
            c.press(forDuration: 0.05, thenDragTo: c.withOffset(CGVector(dx: -120, dy: 0)), withVelocity: 600, thenHoldForDuration: 0.1)
            stays(card, "the chips scrolled sideways")
        } else {
            print("PADFLOAT the chips fit the card: no sideways scroll")
        }
        // A row's menu, and a tap away from it that closes it.
        let row = wait(el("home.row.kingfish"), 5, "kingfish in the sidebar")
        func labels() -> Set<String> { Set(app.buttons.allElementsBoundByIndex.map { $0.label }) }
        let before = labels()
        row.press(forDuration: 1.2)
        XCTAssertTrue(waitFor(5) { !labels().subtracting(before).isEmpty }, "the row's menu")
        stays(card, "the row's menu")
        at(win.maxX - 40, win.maxY - 40).tap()
        XCTAssertTrue(waitFor(5) { labels().subtracting(before).isEmpty }, "the menu closed")
        stays(card, "the row's menu closed by a tap away from it")
        // The search field with the keyboard, and a hit opened from it with Enter.
        let field = wait(el("sidebar.search"), 5, "the search field")
        field.tap()
        XCTAssertTrue(waitFor(5) { self.hasFocus(field) || self.app.keyboards.firstMatch.exists }, "the search field takes the keyboard")
        app.typeText("mea")
        stays(card, "the search field typed in")
        shot("floating-search")
        app.typeKey(XCUIKeyboardKey.return, modifierFlags: [])
        stays(card, "a hit opened with Enter")
    }

    /// A touch that begins on the content hides the card and acts: a tap on the chat plate's header focuses it; with the
    /// card shown again, a tap on the shell plate where the card leaves it focuses that one; a tap on a tab selects it.
    func test3ATouchOnTheContentHidesItAndActs() throws {
        open(floating: true)
        let p = try plates().values.sorted { $0.minX < $1.minX }
        guard p.count == 2 else { return XCTFail("notes' two plates: \(p)") }
        let (shell, chat) = (p[0], p[1])
        XCTAssertTrue(focused(shell), "notes is focused on its shell plate at first")
        sidebar(true)
        let card = wait(floatingCard, 5, "the floating card").frame
        at(chat.minX + 120, chat.minY + 16).tap()
        XCTAssertTrue(waitFor(5) { !self.floatingCard.exists }, "a tap on the chat plate hides the card")
        XCTAssertTrue(waitFor(5) { self.focused(chat) }, "and focuses the chat plate")
        sidebar(true)
        XCTAssertGreaterThan(shell.maxX - card.maxX, 80, "the shell plate shows beside the card: \(shell) \(card)")
        at(card.maxX + 50, shell.minY + 16).tap()
        XCTAssertTrue(waitFor(5) { !self.floatingCard.exists }, "a tap on the shell plate beside the card hides it")
        XCTAssertTrue(waitFor(5) { self.focused(shell) }, "and focuses the shell plate")
        sidebar(true)
        wait(meadowTab(3), 5, "meadow's deploy tab").tap()
        XCTAssertTrue(waitFor(5) { !self.floatingCard.exists }, "a tap on a tab hides the card")
        XCTAssertTrue(waitFor(5) { self.meadowTab(3).isSelected }, "and selects the tab")
    }

    /// A key typed into a terminal that holds the keyboard hides the card; the terminal keeps the keyboard. On kingfish
    /// with two chats and the Ticker shell, whose view opens (YAHUI_UITEST_DEMO_CHATS, YAHUI_UITEST_DEMO_TICKER).
    func test4AKeyTypedIntoATerminalHidesIt() throws {
        app.launchArguments = ["-YahuiReset", "-appearanceTheme", theme] + XCUIApplication.appearance(floatingSidebar: true)
        app.launchEnvironment["YAHUI_UITEST_DEMO"] = "1"
        app.launchEnvironment["YAHUI_UITEST_DEMO_CHATS"] = "3"
        app.launchEnvironment["YAHUI_UITEST_DEMO_TICKER"] = "1"
        app.launch()
        let all = el("sidebar.tab.all")
        if !all.waitForExistence(timeout: 20), sidebarButton.exists { sidebarButton.tap() }
        if all.waitForExistence(timeout: 10) { all.tap() }
        app.typeKey(XCUIKeyboardKey.F1, modifierFlags: [])
        wait(floatingCard, 10, "the floating card")
        wait(el("home.row.kingfish"), 20, "kingfish on build-box").tap()
        sidebar(false)
        let term = wait(el("terminal.surface"), 20, "Ticker's shell")
        for _ in 0..<3 where !hasFocus(term) {
            term.tap()
            _ = waitFor(3) { self.hasFocus(term) }
        }
        XCTAssertTrue(hasFocus(term), "Ticker's shell holds the keyboard")
        sidebar(true)
        wait(floatingCard, 5, "the floating card")
        XCTAssertTrue(hasFocus(term), "the shell keeps the keyboard while the card floats")
        app.typeKey("a", modifierFlags: [])
        if !waitFor(3, { !self.floatingCard.exists }) { app.typeKey("a", modifierFlags: []) }
        XCTAssertTrue(waitFor(5) { !self.floatingCard.exists }, "a key typed into the shell hides the card")
        XCTAssertTrue(hasFocus(term), "the shell still holds the keyboard")
    }

    /// Off (the default): the card beside the plates, which make room for it, as without the setting.
    func test5OffThePlatesMakeRoom() throws {
        open(floating: false)
        let hidden = try plates()
        sidebar(true)
        let card = wait(el("sidebar.beside"), 5, "the card beside the plates").frame
        let shown = try plates()
        print("PADFLOAT off card=\(card) hidden=\(hidden) shown=\(shown)")
        let first = { (p: [String: CGRect]) in p.values.map(\.minX).min() ?? 0 }
        XCTAssertGreaterThanOrEqual(first(shown), card.maxX, "the plates start after the card")
        XCTAssertGreaterThan(first(shown) - first(hidden), 200, "the plates made room")
        XCTAssertFalse(floatingCard.exists)
    }

    /// Switched in Settings while the card shows beside the plates: floating at once, the card where it was and the
    /// plates back at their full frames; switched back off (the debug bridge's `pref.set`): beside again, the plates as
    /// they were beside it.
    func test6SwitchedWhileShown() throws {
        open(floating: false)
        let hidden = try plates()
        sidebar(true)
        let card = wait(el("sidebar.beside"), 5, "the card beside the plates").frame
        let beside = try plates()
        el("sidebar.settings").tap()
        wait(el("settings.done"), 10, "Settings")
        wait(el("settings.appearance"), 5, "Settings › Appearance").tap()
        let toggle = el("settings.floatingSidebar")
        for _ in 0..<6 where !toggle.waitForExistence(timeout: 1) || !toggle.isHittable { app.swipeUp() }
        wait(toggle, 5, "Floating sidebar")
        XCTAssertEqual(toggle.value as? String, "0", "off by default")
        if toggle.switches.firstMatch.exists { toggle.switches.firstMatch.tap() } else { toggle.tap() }
        XCTAssertTrue(waitFor(5) { (toggle.value as? String) == "1" }, "switched on")
        el("settings.done").tap()
        XCTAssertTrue(waitFor(5) { !self.el("settings.done").exists }, "Settings closed")
        wait(floatingCard, 5, "the card floating after the switch")
        let f = floatingCard.frame
        XCTAssertTrue(abs(f.minX - card.minX) < 1 && abs(f.width - card.width) < 1, "the card where it was: \(f) vs \(card)")
        XCTAssertTrue(same(hidden, try plates()), "the plates at their full frames")
        guard let dir = env["YAHUI_CTL"] else { return }
        FileManager.default.createFile(atPath: dir + "/pref.set", contents: Data("floatingSidebar=0".utf8))
        let back = wait(el("sidebar.beside"), 5, "the card beside the plates again")
        XCTAssertTrue(abs(back.frame.minX - card.minX) < 1, "the card where it was")
        sleep(1)
        XCTAssertTrue(same(beside, try plates()), "the plates beside it again")
    }
}
