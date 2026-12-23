import UIKit
import XCTest

/// Find in the ZeroKit touch chat (the pane menu's Find in Chat) on the long demo, whose last six answers each say
/// "stuck on a lock" once: the count as the text is typed, previous and next wrapping with the current match drawn
/// between the top bar and the find bar, no matches, the keyboard put away and brought back, a finger scroll, and
/// Done and a swipe down giving the message box back with its draft.
extension ZeroKitTouchChatTests {
    /// The find of the chat's reading: the current match (1-based; 0: none), the count, and the current match's
    /// highlight in the window (nil: not drawn).
    func findState() -> (current: Int, total: Int, rect: CGRect?) {
        let s = state()
        let n = (s["find"] ?? "").split(separator: "/").compactMap { Int($0) }
        let r = (s["findRect"] ?? "none").split(separator: ",").compactMap { Double($0) }
        return (n.first ?? -1, n.last ?? -1, r.count == 4 ? CGRect(x: r[0], y: r[1], width: r[2], height: r[3]) : nil)
    }

    var findCount: String { el("find.count").exists ? el("find.count").label : "-" }

    func openFind() {
        el("pane.map").tap()
        wait(el("pane.menu.find"), 4, "Find in Chat in the pane menu").tap()
        wait(el("find.bar"), 4, "the find bar")
        let keyboard = waitFor(3) { self.app.keyboards.firstMatch.exists }
        if !keyboard { shot("find-opened-without-keyboard") }
        XCTAssertTrue(keyboard, "the find field holds the keyboard")
    }

    func typeFind(_ text: String) {
        let field = el("find.field")
        // The caret at the end of what is there (a tap on the field put it where the tap was).
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        let old = field.value as? String ?? ""
        if !old.isEmpty && old != "Find in Chat" {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
        }
        field.typeText(text)
    }

    /// The count reads `count`, and the current match is drawn between the top bar and the find bar, above the Latest
    /// pill.
    func expectMatch(_ count: String, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(waitFor(3) { self.findCount == count }, "\(what): the count \(findCount), not \(count)", file: file, line: line)
        let top = el("pane.tabCapsule").frame.maxY
        let pill = el("latest-pill")
        let bottom = min(el("find.bar").frame.minY, pill.exists ? pill.frame.minY : .infinity)
        var r: CGRect?
        let between = waitFor(3) {
            r = self.findState().rect
            guard let r else { return false }
            return r.minY >= top && r.maxY <= bottom
        }
        XCTAssertTrue(between, "\(what): the current match at \(r.map { "\($0)" } ?? "none"), not between \(top) and \(bottom)",
                      file: file, line: line)
    }

    private func findPass(_ theme: String, full: Bool) {
        let chat = openChat(theme: theme)
        atRest(chat)
        // A draft in the box: find leaves it as it is.
        el("composer.field").tap()
        el("composer.field").typeText("draft kept")
        openFind()
        XCTAssertFalse(el("composer.box").exists, "the box hidden while find is open")

        typeFind("stuck on a lock")
        expectMatch("1 of 6", "typed")
        XCTAssertEqual(findState().total, 6)
        if full {
            el("find.next").tap()
            el("find.next").tap()
            expectMatch("3 of 6", "next twice")
            for _ in 0..<3 { el("find.previous").tap() }
            expectMatch("6 of 6", "previous wraps from the first to the last")
            el("find.next").tap()
            expectMatch("1 of 6", "next wraps from the last to the first")
            el("find.next").tap()
            expectMatch("2 of 6", "next")
        }
        Thread.sleep(forTimeInterval: 0.6)
        shot("find-keyboard-\(theme)")

        // The keyboard's Search puts it away: the bar at the bottom, the current match kept and between the bars.
        let current = findCount
        app.typeText("\n")
        XCTAssertTrue(waitFor(3) { !self.app.keyboards.firstMatch.exists }, "the keyboard down")
        XCTAssertGreaterThan(el("find.bar").frame.maxY, app.frame.height - 50, "the bar at the bottom")
        expectMatch(current, "keyboard down")
        Thread.sleep(forTimeInterval: 0.6)
        shot("find-open-\(theme)")

        if full {
            // The keyboard back: the same match, still between the bars.
            el("find.field").tap()
            XCTAssertTrue(waitFor(3) { self.app.keyboards.firstMatch.exists }, "the keyboard up")
            XCTAssertLessThan(el("find.bar").frame.maxY, app.frame.height - 200, "the bar above the keyboard")
            expectMatch(current, "keyboard up")
            // The screen turned and back: the same match.
            app.typeText("\n")
            XCUIDevice.shared.orientation = .landscapeLeft
            Thread.sleep(forTimeInterval: 1.5)
            expectMatch(current, "turned")
            XCUIDevice.shared.orientation = .portrait
            Thread.sleep(forTimeInterval: 1.5)
            expectMatch(current, "turned back")
            // A finger scroll leaves find open, and the chat where the finger left it: the keyboard coming does not
            // bring the match back (it was not between the bars before).
            chat.swipeDown()
            atRest(chat)
            XCTAssertTrue(el("find.bar").exists, "find open after a finger scroll")
            XCTAssertEqual(findCount, current)
            let away = num(state(), "y")
            el("find.field").tap()
            XCTAssertTrue(waitFor(3) { self.app.keyboards.firstMatch.exists }, "the keyboard up again")
            atRest(chat)
            XCTAssertEqual(num(state(), "y"), away, accuracy: 1, "the chat where the finger left it")
        }

        // No matches says so in the count's place; previous and next do nothing.
        if !app.keyboards.firstMatch.exists { el("find.field").tap() }
        typeFind("zebra quartz")
        XCTAssertTrue(waitFor(3) { self.findCount == "No matches" }, "no matches: \(findCount)")
        XCTAssertFalse(el("find.next").isEnabled)
        XCTAssertEqual(findState().total, 0)
        Thread.sleep(forTimeInterval: 0.6)
        shot("find-none-\(theme)")
        guard full else { return }

        // Done: the bar goes, the highlights with it, the conversation where it is, the box back with its draft.
        typeFind("stuck on a lock")
        expectMatch("1 of 6", "typed again")
        app.typeText("\n")
        atRest(chat)
        let y = num(state(), "y")
        el("find.done").tap()
        XCTAssertTrue(el("find.bar").waitForNonExistence(timeout: 3), "Done closes the bar")
        XCTAssertTrue(waitFor(3) { self.el("composer.box").isHittable }, "the box back")
        XCTAssertEqual(el("composer.field").value as? String, "draft kept", "its draft untouched")
        let s = state()
        XCTAssertEqual(s["find"], "0/0", "no search left")
        XCTAssertEqual(s["findRect"], "none", "no highlight drawn")
        XCTAssertEqual(num(s, "y"), y, accuracy: 1, "the conversation where the reader was")

        // A swipe down on the bar closes it too, from its edge and from its text field.
        for (i, from) in [CGVector(dx: 0.05, dy: 0.5), CGVector(dx: 0.35, dy: 0.5)].enumerated() {
            openFind()
            typeFind("partition")
            XCTAssertTrue(waitFor(3) { self.findState().total > 0 })
            let bar = el("find.bar")
            let start = bar.coordinate(withNormalizedOffset: from)
            if i == 1 { XCTAssertTrue(el("find.field").frame.contains(start.screenPoint), "the drag starts on the text field") }
            start.press(forDuration: 0.05, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: from.dx, dy: 4)))
            XCTAssertTrue(bar.waitForNonExistence(timeout: 3), "swiped down (\(i == 0 ? "its edge" : "its field")), the bar goes")
            XCTAssertTrue(waitFor(3) { self.el("composer.box").isHittable }, "the box back")
            XCTAssertEqual(state()["findRect"], "none")
        }
    }

    func testFindInChat() { findPass("light", full: true) }
    func testFindInChatDark() { findPass("dark", full: false) }
}
