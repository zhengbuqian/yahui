import UIKit
import XCTest

// The window where the system keeps its bar on the window's side (a foldable iPhone's inner screen, open and held
// wide): the sidebar button, Show Inspector and New Tab stand in that bar's room down from its top, Settings and New
// Workspace up from its bottom, and the tab row is the tab capsule alone. Each does there what it does in its old
// place. The bar's room comes from the debug bridge's geometry (YAHUI_CTL). On the debug build's made-up fleet
// (YAHUI_UITEST_DEMO). Skipped without the control directory, in a narrow window, and where the system has no bar
// on a side.

final class SideBarWindowTests: XCTestCase {
    let env = ProcessInfo.processInfo.environment
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    func el(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    func button(_ label: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch }

    func waitFor(_ t: TimeInterval = 15, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(t)
        while Date() < end { if cond() { return true }; RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        return cond()
    }

    func shot(_ name: String) {
        guard let dir = env["YAHUI_SHOTS"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }

    /// The debug bridge's geometry (YAHUI_CTL).
    func geometry(_ dir: String) -> [String: Any]? {
        let out = dir + "/geometry.out"
        try? FileManager.default.removeItem(atPath: out)
        FileManager.default.createFile(atPath: dir + "/geometry", contents: Data())
        guard waitFor(10, { FileManager.default.fileExists(atPath: out) }), let data = FileManager.default.contents(atPath: out) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// The system's bar on a side as the app read it, in the window's coordinates (nil where it read none), and
    /// whether the system says it stands its bar on a side at all.
    func sideBar(_ dir: String) -> (frame: CGRect?, systemBar: Bool) {
        guard let duo = geometry(dir)?["duo"] as? [String: Any] else { return (nil, false) }
        let systemBar = duo["system_bar_right"] != nil
        guard let bar = duo["side_bar"] as? [String: Any], let f = bar["frame"] as? [Double], f.count == 4 else { return (nil, systemBar) }
        return (CGRect(x: f[0], y: f[1], width: f[2], height: f[3]), systemBar)
    }

    /// Launches the demo fleet on the inner screen held wide; the bar's room, or a skip where there is none.
    func launchWide(_ dark: Bool = false) throws -> CGRect {
        guard let dir = env["YAHUI_CTL"] else { throw XCTSkip("no control directory (YAHUI_CTL)") }
        app.launchArguments = ["-YahuiReset", "-appearanceTheme", dark ? "dark" : "light"]
        app.launchEnvironment["YAHUI_UITEST_DEMO"] = "1"
        app.launchEnvironment["YAHUI_CTL"] = dir
        app.launch()
        XCTAssertTrue(el("home.row.meadow").waitForExistence(timeout: 20), "the demo workspace")
        try XCTSkipUnless(button("Hide Sidebar").exists || button("Show Sidebar").exists, "a narrow window: the iPhone's screens")
        let read = sideBar(dir)
        guard let bar = read.frame else {
            XCTAssertFalse(read.systemBar, "the system stands its bar on a side of this window, and no room was read for it")
            throw XCTSkip("the system has no bar on a side of this window")
        }
        return bar
    }

    func inBar(_ name: String, _ f: CGRect, _ bar: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(f.minX >= bar.minX - 1 && f.maxX <= bar.maxX + 1 && f.minY >= bar.minY - 1 && f.maxY <= bar.maxY + 1,
                      "\(name) in the bar's room: \(f), \(bar)", file: file, line: line)
        XCTAssertGreaterThanOrEqual(min(f.width, f.height), 44, "\(name) 44 pt", file: file, line: line)
    }

    func count(_ label: String) -> Int { app.buttons.matching(NSPredicate(format: "label == %@", label)).count }

    /// The bar's inspector button both ways from the slot it keeps: Show Inspector brings the panel in and the same
    /// button, in the same slot, reads Hide Inspector (the panel's header has none), New Tab where it was; a tap on it
    /// hides the panel and Show Inspector is back. The panel's placement (`inspector.column` or `inspector.slideOver`).
    func inspectorBothWays(_ bar: CGRect, shot name: String? = nil, file: StaticString = #filePath, line: UInt = #line) -> String {
        let show = button("Show Inspector"), hide = button("Hide Inspector"), newTab = button("New Tab")
        XCTAssertTrue(show.waitForExistence(timeout: 5), "Show Inspector", file: file, line: line)
        let slot = show.frame, newTabAt = newTab.frame
        inBar("Show Inspector", slot, bar, file: file, line: line)
        show.tap()
        let panel = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'inspector.column' OR identifier == 'inspector.slideOver'")).firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 5) && hide.waitForExistence(timeout: 5), "the inspector, and Hide Inspector", file: file, line: line)
        let placement = panel.identifier
        XCTContext.runActivity(named: "the inspector shows as \(placement)") { _ in }
        if let name { shot(name) }
        XCTAssertEqual(count("Hide Inspector"), 1, "one Hide Inspector, the bar's: none in the panel's header", file: file, line: line)
        XCTAssertEqual(hide.frame, slot, "Hide Inspector in Show Inspector's slot", file: file, line: line)
        XCTAssertEqual(newTab.frame, newTabAt, "New Tab where it was", file: file, line: line)
        hide.tap()
        XCTAssertTrue(waitFor(5) { !panel.exists && show.exists && show.frame == slot }, "the inspector hidden, Show Inspector back in its slot",
                      file: file, line: line)
        return placement
    }

    /// Held wide: the sidebar button, Show Inspector and New Tab down from the bar's top, Settings at its bottom and New
    /// Workspace over it, each once (not in the tab row or the sidebar's foot), and each does what it does there.
    func test1TheWindowsButtonsStandInTheBarOnTheSide() throws {
        let bar = try launchWide()
        el("home.row.meadow").tap()
        let toggle = button("Hide Sidebar"), inspector = button("Show Inspector"), newTab = button("New Tab")
        let newWorkspace = el("home.newWorkspace"), settings = el("sidebar.settings")
        XCTAssertTrue(newTab.waitForExistence(timeout: 15) && inspector.waitForExistence(timeout: 5), "New Tab and Show Inspector")
        XCTAssertTrue(newWorkspace.waitForExistence(timeout: 5) && settings.exists && toggle.exists, "New Workspace, Settings, Hide Sidebar")
        shot("sidebar-window-1")
        let top = [("Hide Sidebar", toggle.frame), ("Show Inspector", inspector.frame), ("New Tab", newTab.frame)]
        let bottom = [("Settings", settings.frame), ("New Workspace", newWorkspace.frame)]
        for (name, f) in top + bottom { inBar(name, f, bar) }
        for (name, f) in top.dropFirst() + bottom.dropFirst() { XCTAssertEqual(f.midX, toggle.frame.midX, accuracy: 0.5, "\(name) in one column") }
        XCTAssertLessThanOrEqual(toggle.frame.minY - bar.minY, 8, "from the bar's top: \(toggle.frame), \(bar)")
        for (a, b) in zip(top, top.dropFirst()) { XCTAssertEqual(b.1.midY - a.1.midY, 52, accuracy: 1, "\(a.0) over \(b.0)") }
        XCTAssertLessThanOrEqual(bar.maxY - settings.frame.maxY, 8, "Settings at the bar's bottom: \(settings.frame), \(bar)")
        XCTAssertEqual(settings.frame.midY - newWorkspace.frame.midY, 52, accuracy: 1, "New Workspace over Settings")
        // Each once: not also in the tab row or the sidebar's foot.
        for label in ["Hide Sidebar", "Show Inspector", "New Tab"] { XCTAssertEqual(count(label), 1, "one \(label)") }
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "home.newWorkspace").count, 1, "one New Workspace")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "sidebar.settings").count, 1, "one Settings")
        // The tab row has the content's width: it starts at the plates' left edge, no button before the capsule.
        let capsule = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'tab.capsule.'"))
        XCTAssertFalse(capsule.allElementsBoundByIndex.isEmpty, "the workspace's tabs")

        // The inspector's button, with the sidebar shown.
        _ = inspectorBothWays(bar, shot: "sidebar-window-2-inspector")

        // New Tab: one more tab in the row.
        let before = capsule.count
        newTab.tap()
        XCTAssertTrue(waitFor(10) { capsule.count == before + 1 }, "a new tab: \(capsule.count) of \(before + 1)")

        // The sidebar button hides the sidebar; Settings and New Workspace stay in the bar.
        toggle.tap()
        let show = button("Show Sidebar")
        XCTAssertTrue(show.waitForExistence(timeout: 5), "the sidebar hidden, Show Sidebar")
        XCTAssertTrue(waitFor(3) { !self.el("sidebar.search").isHittable }, "the sidebar card gone")
        inBar("Show Sidebar", show.frame, bar)
        inBar("Settings", settings.frame, bar)
        inBar("New Workspace", newWorkspace.frame, bar)
        shot("sidebar-window-3-hidden")
        // The inspector's button again with the sidebar hidden (the panel may take the other placement); the sidebar's
        // button stays in the bar.
        _ = inspectorBothWays(bar, shot: "sidebar-window-3-hidden-inspector")
        inBar("Show Sidebar", show.frame, bar)
        newWorkspace.tap()
        XCTAssertTrue(el("newWorkspace.form").waitForExistence(timeout: 5), "the New Workspace sheet")
    }

    /// Settings over the window held wide: Done in the bar's first place, the sidebar's button in the second, neither in
    /// Settings' top bars; the button hides and shows the pages' list.
    func test3SettingsHasDoneAndItsSidebarButtonInTheBar() throws {
        let bar = try launchWide()
        let settings = el("sidebar.settings")
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "Settings")
        settings.tap()
        let done = el("settings.done"), sidebar = el("settings.sidebar")
        XCTAssertTrue(done.waitForExistence(timeout: 5) && sidebar.waitForExistence(timeout: 5), "Done and the sidebar button")
        shot("sidebar-window-4-settings")
        inBar("Done", done.frame, bar)
        inBar("Settings' sidebar button", sidebar.frame, bar)
        XCTAssertLessThanOrEqual(done.frame.minY - bar.minY, 8, "Done first: \(done.frame)")
        XCTAssertEqual(sidebar.frame.midY - done.frame.midY, 52, accuracy: 1, "the sidebar button under Done")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "settings.done").count, 1, "one Done")
        // The window's own stays in the accessibility tree under Settings' cover: the one that can be touched.
        let toggles = app.buttons.matching(NSPredicate(format: "label == 'Hide Sidebar' OR label == 'Show Sidebar'")).allElementsBoundByIndex
        XCTAssertEqual(toggles.filter { $0.isHittable }.count, 1, "one sidebar button: \(toggles.map { "\($0.identifier) \($0.frame) \($0.isHittable)" })")
        let list = el("settings.machines")
        XCTAssertTrue(list.exists && list.isHittable, "the pages' list")
        sidebar.tap()
        XCTAssertTrue(waitFor(5) { !list.isHittable }, "the pages' list hidden")
        sidebar.tap()
        XCTAssertTrue(waitFor(5) { list.isHittable }, "the pages' list back")
        done.tap()
        XCTAssertTrue(waitFor(5) { !done.exists }, "Settings closed")
    }

    /// Hiding the inspector held wide (by the bar's button): the panel slides out past the window's right edge, the
    /// system's bar included, in one motion; it never comes to rest over the bar.
    func test4TheInspectorLeavesPastTheBar() throws {
        let bar = try launchWide()
        el("home.row.meadow").tap()
        let show = button("Show Inspector")
        XCTAssertTrue(show.waitForExistence(timeout: 15), "Show Inspector")
        show.tap()
        let hide = button("Hide Inspector")
        XCTAssertTrue(hide.waitForExistence(timeout: 5), "the inspector")
        let hideAt = hide.frame
        let panel = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'inspector.column' OR identifier == 'inspector.slideOver'")).firstMatch
        XCTAssertTrue(waitFor(3) { panel.exists && panel.frame.maxX < bar.minX }, "the panel at rest, clear of the bar: \(panel.frame)")
        let rest = panel.frame
        hide.tap()
        XCTAssertTrue(waitFor(5) { !panel.exists }, "the panel gone")
        // A tap returns once the app is idle, after the slide, so where the panel was last drawn before it went away comes
        // from the app's events: past the bar, with at most a sliver at the window's edge (it used to stop at the safe
        // area's edge, short of the bar, over the bar).
        let events = (geometry(env["YAHUI_CTL"] ?? "")?["events"] as? [String]) ?? []
        let left = events.last { $0.hasPrefix("inspector left ") }.flatMap { Double($0.dropFirst("inspector left ".count)) }
        XCTAssertNotNil(left, "the slide's end among the app's events: \(events)")
        XCTAssertGreaterThan(rest.minX + (left ?? 0), bar.maxX, "last drawn past the bar: \(rest) moved \(left ?? 0)")
        inBar("the Hide Inspector it was hidden with", hideAt, bar)
    }

    /// The window held wide in the dark appearance, for its picture: the bar's two groups over the dark window, and the
    /// inspector's button both ways.
    func test5TheWindowHeldWideInTheDark() throws {
        let bar = try launchWide(true)
        el("home.row.meadow").tap()
        let newTab = button("New Tab"), settings = el("sidebar.settings")
        XCTAssertTrue(newTab.waitForExistence(timeout: 15) && settings.waitForExistence(timeout: 5), "New Tab and Settings")
        shot("sidebar-window-dark")
        inBar("New Tab", newTab.frame, bar)
        inBar("Settings", settings.frame, bar)
        _ = inspectorBothWays(bar)
    }

    /// The window held tall on the inner screen, where the status items stand at the top's right end and leave a band
    /// to their left: the app reads that band, and the sidebar card's search field stands in it, level with the status
    /// items (its middle on the band's middle), inside the band's ends. Skipped on a window held wide, an iPad and a
    /// narrow window.
    func test6HeldTallTheSidebarsSearchFieldIsInTheBandBesideTheStatusItems() throws {
        guard let dir = env["YAHUI_CTL"] else { throw XCTSkip("no control directory (YAHUI_CTL)") }
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone, "iPhone only: the iPad's status items span the top")
        app.launchArguments = ["-YahuiReset", "-appearanceTheme", "light"]
        app.launchEnvironment["YAHUI_UITEST_DEMO"] = "1"
        app.launchEnvironment["YAHUI_CTL"] = dir
        app.launch()
        XCTAssertTrue(el("home.row.meadow").waitForExistence(timeout: 20), "the demo workspace")
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'sidebar.over' OR identifier == 'sidebar.beside'")).firstMatch
        try XCTSkipUnless(card.exists, "a narrow window: the iPhone's screens")
        let window = app.windows.firstMatch.frame
        try XCTSkipUnless(window.height > window.width, "held wide")
        let duo = geometry(dir)?["duo"] as? [String: Any]
        guard let b = duo?["top_band"] as? [Double], b.count == 4 else { return XCTFail("the band beside the status items: \(duo ?? [:])") }
        let band = CGRect(x: b[0], y: b[1], width: b[2], height: b[3])
        let field = el("sidebar.search")
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the sidebar's search field")
        shot("sidebar-window-tall")
        let f = field.frame
        XCTAssertEqual(f.midY, band.midY, accuracy: 2, "level with the status items: \(f) in \(band)")
        XCTAssertTrue(f.minX >= band.minX && f.maxX <= band.maxX, "inside the band's ends: \(f) in \(band)")
    }

    /// The sidebar card on an iPhone wide enough for the window's layout: the search field is the first thing in the
    /// card, no empty row over it, and what is typed in it searches.
    func test2TheSidebarsSearchFieldIsAtTheCardsTop() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone, "iPhone only: the iPad's sidebar has the field in its bar")
        app.launchArguments = ["-YahuiReset", "-appearanceTheme", "light"]
        app.launchEnvironment["YAHUI_UITEST_DEMO"] = "1"
        app.launch()
        XCTAssertTrue(el("home.row.meadow").waitForExistence(timeout: 20), "the demo workspace")
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'sidebar.over' OR identifier == 'sidebar.beside'")).firstMatch
        try XCTSkipUnless(card.exists, "a narrow window: the iPhone's screens")
        let field = el("sidebar.search")
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the sidebar's search field")
        XCTAssertLessThanOrEqual(field.frame.minY - card.frame.minY, 40, "at the card's top: \(field.frame) in \(card.frame)")
        XCTAssertGreaterThanOrEqual(field.frame.minY, card.frame.minY, "inside the card")
        field.tap()
        field.typeText("sync")
        let hit = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'home.hit.'")).firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 10), "a hit for what was typed")
        shot("sidebar-window-3-search")
    }
}
