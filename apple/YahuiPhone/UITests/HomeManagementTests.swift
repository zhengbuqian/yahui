import UIKit
import XCTest

// Workspace management from the iPhone's Home on the debug build's made-up fleet (YAHUI_UITEST_DEMO,
// DemoClient): New Workspace… from the navigation bar's "+" (Machines and Projects only) lands in the
// new workspace; a row's long-press Rename asks in an alert filled in with the current name; a left
// swipe's Close asks first; a repository's New Worktree… and Open Worktree… open their sheets; a
// linked worktree swipes Remove and Close.

final class HomeManagementTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "iPhone only")
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-YahuiReset", "-appearanceTheme", "light"]
        app.launchEnvironment["YAHUI_UITEST_DEMO"] = "1"
        app.launch()
    }

    func el(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    func label(_ prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    @discardableResult
    func wait(_ e: XCUIElement, _ t: TimeInterval, _ what: String) -> XCUIElement {
        XCTAssertTrue(e.waitForExistence(timeout: t), "missing \(what)")
        return e
    }

    func waitFor(_ t: TimeInterval = 10, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(t)
        while Date() < end { if cond() { return true }; RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        return cond()
    }

    /// A row's long-press menu, then its item starting `title`.
    func rowMenu(_ row: String, _ title: String) {
        wait(el("home.row.\(row)"), 10, "the row \(row)").press(forDuration: 1.2)
        wait(label(title), 5, "\(title) in \(row)'s menu").tap()
    }

    /// The confirmation answered with Cancel (a dialog drawn as a popover at the touch has none: a tap outside).
    func cancelConfirmation() {
        let cancel = el("confirm.cancel"), outside = app.otherElements["PopoverDismissRegion"]
        if cancel.exists && cancel.isHittable { cancel.tap() } else if outside.exists { outside.tap() } else {
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        }
        XCTAssertTrue(waitFor(5) { !self.el("confirm.primary").exists }, "the confirmation went")
    }

    /// "+" over Machines opens New Workspace…; the workspace it makes opens (its pane screen, its one
    /// tab) and its row is in the list Back leads to. No "+" over Needs you.
    func test1NewWorkspaceLandsInIt() {
        app.showHomeTab("Machines")
        wait(el("home.row.meadow"), 15, "the Machines list")
        let plus = wait(el("home.newWorkspace"), 5, "New Workspace… in the navigation bar")
        app.showHomeTab("Needs you")
        wait(el("home.row.Tab bar · review"), 10, "the Needs you list")
        XCTAssertFalse(el("home.newWorkspace").exists, "no New Workspace… over Needs you")
        app.showHomeTab("Machines")
        plus.tap()
        let form = wait(el("newWorkspace.form"), 5, "the New Workspace sheet")
        let folder = wait(el("newWorkspace.folder"), 5, "the folder field")
        folder.tap()
        folder.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40) + "~/scratch")
        app.navigationBars.buttons["Create"].tap()
        XCTAssertTrue(waitFor(10) { !form.exists }, "the sheet closed")
        let capsule = wait(el("pane.tabCapsule"), 10, "the new workspace's pane screen")
        XCTAssertEqual(capsule.value as? String, "1", "its one tab")
        el("pane.back").tap()
        wait(el("home.row.scratch"), 10, "its row in the Machines list")
    }

    /// Rename… asks in an alert filled in with the name; the row takes the new name. The left swipe holds
    /// Close alone (no More); Close asks first: Cancel keeps the workspace, the confirmation closes it.
    func test2RenameAndClose() {
        app.showHomeTab("Machines")
        rowMenu("meadow", "Rename")
        let alert = app.alerts.firstMatch
        let field = wait(alert.textFields.firstMatch, 5, "the rename alert's field")
        XCTAssertEqual(field.value as? String, "meadow", "filled in with the current name")
        if !((field.value(forKey: "hasKeyboardFocus") as? Bool) ?? false) { field.tap() }
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + "pasture")
        alert.buttons["Rename"].tap()
        let row = wait(el("home.row.pasture"), 10, "the row under its new name")
        XCTAssertFalse(el("home.row.meadow").exists, "the old name gone")

        row.swipeLeft()
        wait(el("home.swipe.close"), 5, "Close in the swipe actions").tap()
        wait(el("confirm.primary"), 5, "the close confirmation")
        cancelConfirmation()
        XCTAssertTrue(row.exists, "Cancel keeps the workspace")
        row.swipeLeft()
        let close = wait(el("home.swipe.close"), 5, "Close in the swipe actions again")
        XCTAssertFalse(el("home.swipe.more").exists, "no More on iPhone")
        XCTAssertFalse(el("home.swipe.remove").exists, "Remove only on a linked worktree")
        close.tap()
        wait(el("confirm.primary"), 5, "the close confirmation").tap()
        XCTAssertTrue(waitFor(10) { !self.el("home.row.pasture").exists }, "closed: the row goes")
    }

    /// A repository's long-press menu opens New Worktree… and Open Worktree…; a linked worktree's left
    /// swipe holds Remove, then Close at the edge, and Remove asks first.
    func test3WorktreeSheetsAndSwipe() {
        app.showHomeTab("Machines")
        rowMenu("yahui", "New Worktree")
        let form = wait(el("newWorktree.form"), 5, "the New Worktree sheet")
        el("newWorktree.cancel").tap()
        XCTAssertTrue(waitFor(5) { !form.exists }, "Cancel closes New Worktree")
        rowMenu("yahui", "Open Worktree")
        let list = wait(el("openWorktree.list"), 5, "the Open Worktree sheet")
        wait(el("openWorktree.row.tab-bar"), 5, "the repository's checkouts")
        el("openWorktree.cancel").tap()
        XCTAssertTrue(waitFor(5) { !list.exists }, "Cancel closes Open Worktree")

        let tabBar = el("home.row.tab-bar")
        if !tabBar.waitForExistence(timeout: 3) { el("home.row.yahui").tap() }
        wait(tabBar, 5, "the linked worktree's row").swipeLeft()
        let remove = wait(el("home.swipe.remove"), 5, "Remove in the swipe actions")
        let close = wait(el("home.swipe.close"), 5, "Close in the swipe actions")
        XCTAssertFalse(el("home.swipe.more").exists, "no More on iPhone")
        XCTAssertLessThan(remove.frame.midX, close.frame.midX, "Remove, then Close at the edge")
        remove.tap()
        wait(el("confirm.primary"), 5, "the remove confirmation")
        cancelConfirmation()
        XCTAssertTrue(tabBar.exists, "Cancel keeps the worktree")
    }
}
