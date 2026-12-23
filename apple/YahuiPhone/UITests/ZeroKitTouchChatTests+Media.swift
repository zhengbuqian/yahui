import UIKit
import XCTest

/// The ZeroKit touch chat's pictures, menus, sub-agents and settings, on the media demo turn
/// (`YAHUI_UITEST_DEMO_MEDIA`: two images, a link to a file and to a page, an image that cannot be read, a
/// sub-agent's row): the viewer (zoom, paging, drag down), the long-press menus of a link, an image and a selection,
/// the sub-agent's sheet, and Show message times reaching an open chat.
extension ZeroKitTouchChatTests {
    /// The window rect of the drawn region named `name` (`regions=` of the chat's reading).
    func region(_ name: String, in reading: [String: String]? = nil) -> CGRect? {
        for part in (reading ?? state())["regions", default: ""].split(separator: ";") {
            guard let at = part.lastIndex(of: "@"), part[..<at] == name else { continue }
            let n = part[part.index(after: at)...].split(separator: ",").compactMap { Double($0) }
            if n.count == 4 { return CGRect(x: n[0], y: n[1], width: n[2], height: n[3]) }
        }
        return nil
    }

    func point(_ p: CGPoint) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.x, dy: p.y))
    }

    func centre(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }

    /// The media demo open, its pictures loaded and drawn.
    @discardableResult
    func openMedia(theme: String = "light") -> XCUIElement {
        let chat = openChat(["YAHUI_UITEST_DEMO_MEDIA": "1"], theme: theme)
        XCTAssertTrue(waitFor(15) { self.region("img:ma1:3") != nil }, "the second image drawn")
        atRest(chat)
        return chat
    }

    func viewer() -> [String: String] {
        let value = wait(el("media.viewer.state"), 5, "the viewer's reading").value as? String ?? ""
        print("viewer state: \(value)")
        var d: [String: String] = [:]
        for part in value.split(separator: " ") {
            let kv = part.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { d[String(kv[0])] = String(kv[1]) }
        }
        return d
    }

    func copied(_ s: [String: String]) -> String {
        String(decoding: Data(base64Encoded: s["copied"] ?? "") ?? Data(), as: UTF8.self)
    }

    /// A menu item (a context menu's or the edit menu's) by its title.
    func menuItem(_ title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch
    }

    private func viewerPass(_ theme: String) {
        openMedia(theme: theme)
        // The second image: the viewer opens at it, among the turn's three (the third cannot be read).
        point(centre(region("img:ma1:3")!)).tap()
        wait(el("media.viewer"), 5, "the viewer")
        XCTAssertTrue(waitFor(3) { self.viewer()["shows"] == "image" })
        var v = viewer()
        XCTAssertEqual(v["index"], "1")
        XCTAssertEqual(v["count"], "3")
        XCTAssertEqual(v["zoom"], "1.00")
        Thread.sleep(forTimeInterval: 0.6)
        shot("viewer-fit-\(theme)")

        let picture = app.images.matching(identifier: "media.image").firstMatch
        wait(picture, 3, "the picture").pinch(withScale: 2.6, velocity: 3)
        XCTAssertTrue(waitFor(3) { (Double(self.viewer()["zoom"] ?? "") ?? 0) > 1.5 }, "zoomed by the pinch")
        Thread.sleep(forTimeInterval: 0.6)
        shot("viewer-zoomed-\(theme)")
        picture.doubleTap()
        XCTAssertTrue(waitFor(3) { self.viewer()["zoom"] == "1.00" }, "a double tap fits it again")
        picture.doubleTap()
        XCTAssertTrue(waitFor(3) { (Double(self.viewer()["zoom"] ?? "") ?? 0) > 2 }, "a double tap zooms in")
        picture.doubleTap()
        XCTAssertTrue(waitFor(3) { self.viewer()["zoom"] == "1.00" })

        // Sideways to the next: the image that could not be read says so, with Retry.
        el("media.viewer").swipeLeft()
        XCTAssertTrue(waitFor(3) { self.viewer()["index"] == "2" }, "paged to the next")
        v = viewer()
        XCTAssertEqual(v["shows"], "failed")
        XCTAssertTrue(el("media.retry").exists, "Retry")
        shot("viewer-failed-\(theme)")
        el("media.viewer").swipeRight()
        XCTAssertTrue(waitFor(3) { self.viewer()["index"] == "1" }, "back to the second")
        Thread.sleep(forTimeInterval: 0.5)

        // Dragged down at its fitted size it leaves.
        let mid = point(CGPoint(x: 200, y: 420))
        mid.press(forDuration: 0.05, thenDragTo: point(CGPoint(x: 220, y: 760)), withVelocity: .default, thenHoldForDuration: 0)
        XCTAssertTrue(el("media.viewer").waitForNonExistence(timeout: 3), "dragged down, the viewer goes")
        wait(el("pane.chat.zerokit"), 3, "the chat again")
    }

    func testMediaViewerZoomPageAndDragDown() { viewerPass("light") }
    func testMediaViewerDark() { viewerPass("dark") }

    private func menusPass(_ theme: String) {
        openMedia(theme: theme)
        // A link's long press: its menu; Copy Link Address copies the link.
        let link = region("link:https://relay.example.com/notes")!
        point(centre(link)).press(forDuration: 1.2)
        wait(menuItem("Copy Link Address"), 4, "the link's menu")
        Thread.sleep(forTimeInterval: 0.5)
        shot("link-menu-\(theme)")
        menuItem("Copy Link Address").tap()
        XCTAssertTrue(waitFor(3) { self.copied(self.state()) == "https://relay.example.com/notes" }, "the link's address copied")
        XCTAssertEqual(state()["sel"], "none", "the press selected nothing")

        // An image's long press: Copy and Share.
        point(centre(region("img:ma1:3")!)).press(forDuration: 1.2)
        wait(menuItem("Share"), 4, "the image's menu")
        Thread.sleep(forTimeInterval: 0.5)
        shot("image-menu-\(theme)")
        menuItem("Copy").tap()
        XCTAssertTrue(waitFor(3) { self.copied(self.state()) == "image" }, "the image copied")
    }

    func testLinkAndImageMenus() { menusPass("light") }
    func testLinkAndImageMenusDark() { menusPass("dark") }

    /// A long press on plain text still selects, and the selection's menu has Copy Message for its message.
    func testLongPressOnTextSelectsWithCopyMessage() {
        openMedia()
        let link = region("link:/Users/example/compaction/plan.swift")!
        point(CGPoint(x: link.minX - 30, y: link.midY)).press(forDuration: 1.0)
        XCTAssertTrue(waitFor(3) { self.state()["sel"] != "none" }, "a word selected")
        wait(menuItem("Copy as Plain Text"), 4, "the selection's menu")
        Thread.sleep(forTimeInterval: 0.6)
        shot("selection-menu-first")
        // Copy Message is on the edit menu's next page: its forward chevron first.
        if !menuItem("Copy Message").exists {
            let forward = app.descendants(matching: .any).matching(NSPredicate(
                format: "label IN %@ OR identifier CONTAINS[c] 'forward'", ["Forward", "Show more items", "More", "Next"])).firstMatch
            if !forward.exists { print(app.debugDescription) }
            wait(forward, 2, "the edit menu's forward chevron").tap()
        }
        wait(menuItem("Copy Message"), 4, "Copy Message in the selection's menu")
        Thread.sleep(forTimeInterval: 0.4)
        shot("selection-menu")
        menuItem("Copy Message").tap()
        XCTAssertTrue(waitFor(3) { self.copied(self.state()).contains("relay.example.com/notes") }, "the message copied")
    }

    private func subagentPass(_ theme: String) {
        openMedia(theme: theme)
        let open = region("subagent:mt1")!
        point(centre(open)).tap()
        wait(el("subagentSheet"), 5, "the sub-agent's sheet")
        // The sheet's chat is ZeroKit's (its reading's probe; the view's own identifier is the sheet's).
        wait(el("subagentSheet.zerokit.state"), 8, "the sub-agent drawn by ZeroKit")
        Thread.sleep(forTimeInterval: 1.0)
        shot("subagent-sheet-\(theme)")
        el("subagentSheet.done").tap()
        XCTAssertTrue(el("subagentSheet").waitForNonExistence(timeout: 4))
    }

    func testSubagentRowOpensItsSheet() { subagentPass("light") }
    func testSubagentSheetDark() { subagentPass("dark") }

    /// Show message times switched while the chat stays open (the debug bridge's `pref.set`: Settings is a tab of
    /// the home screen, which the pane screen covers): the open chat draws the times, and stops on switching back.
    private func timesPass(_ theme: String) {
        guard let dir = env["YAHUI_CTL"] else { return XCTFail("the setting is switched by the debug bridge: YAHUI_CTL") }
        let chat = openChat(["YAHUI_CTL": dir], theme: theme)
        let before = atRest(chat)
        let frames = num(state(), "frames")
        shot("times-off-\(theme)")
        func set(_ on: Bool) {
            FileManager.default.createFile(atPath: dir + "/pref.set", contents: Data("showMessageTimes=\(on ? 1 : 0)".utf8))
        }
        set(true)
        XCTAssertTrue(waitFor(5) { self.content(chat) != before }, "message times drawn in the open chat")
        let after = atRest(chat)
        XCTAssertNotEqual(before, after)
        XCTAssertTrue(chat.exists, "the same chat on screen")
        XCTAssertGreaterThan(num(state(), "frames"), frames, "the same chat's controller drew it")
        shot("times-on-\(theme)")
        set(false)
        XCTAssertTrue(waitFor(5) { self.content(chat) != after }, "the times gone again")
    }

    func testMessageTimesReachTheOpenChat() { timesPass("light") }
    func testMessageTimesDark() { timesPass("dark") }
}
