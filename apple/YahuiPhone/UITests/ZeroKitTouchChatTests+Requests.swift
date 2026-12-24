import UIKit
import XCTest

/// Requests the demo conversation waits on (`YAHUI_UITEST_DEMO_REQUESTS`), answered from the dock over the message
/// box and from its sheet; the answer the demo got is read from `answer.out` in `YAHUI_CTL`.
extension ZeroKitTouchChatTests {
    /// The chat with requests of `kinds` pending.
    @discardableResult
    func openRequests(_ kinds: String, theme: String = "light") -> XCUIElement {
        if let dir = env["YAHUI_CTL"] { FileManager.default.createFile(atPath: dir + "/answer.out", contents: Data()) }
        let chat = openChat(["YAHUI_UITEST_DEMO_REQUESTS": kinds, "YAHUI_CTL": env["YAHUI_CTL"] ?? ""], theme: theme)
        wait(el("request.dock"), 10, "the request dock")
        return chat
    }

    /// The answer the demo got, once it has one.
    func sentAnswer(_ timeout: TimeInterval = 5) -> [String: Any]? {
        guard let dir = env["YAHUI_CTL"] else { XCTFail("YAHUI_CTL is not set"); return nil }
        var got: [String: Any]?
        _ = waitFor(timeout) {
            guard let d = FileManager.default.contents(atPath: dir + "/answer.out"), !d.isEmpty else { return false }
            got = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
            return got != nil
        }
        return got
    }

    func testRequestOptionIsAnsweredFromTheDock() {
        openRequests("permission")
        XCTAssertTrue(el("request.option.o1").isHittable, "Yes")
        XCTAssertGreaterThanOrEqual(el("request.option.o3").frame.height, 44, "a finger-sized button")
        XCTAssertTrue(el("composer.box").exists, "the message box under the dock")
        XCTAssertLessThanOrEqual(el("request.dock").frame.maxY, el("composer.box").frame.minY + 1, "the dock over the message box")
        shot("request-permission-light")
        el("request.option.o3").tap()
        let a = sentAnswer()
        XCTAssertEqual(a?["request"] as? String, "permission")
        XCTAssertEqual(a?["option"] as? String, "o3")
        XCTAssertTrue(waitFor(5) { !self.el("request.dock").exists }, "the request left")
    }

    func testRequestFreeTextWithTheKeyboardUp() {
        openRequests("text")
        el("request.choice.c2").tap()
        let field = wait(el("request.text.c2"), 5, "the answer's entry")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard comes up for it")
        field.typeText("release-2")
        XCTAssertTrue(waitFor(3) { !self.el("composer.box").exists }, "the message box steps aside while the request takes text")
        let kb = app.keyboards.firstMatch.frame
        let dock = el("request.dock").frame
        XCTAssertLessThanOrEqual(dock.maxY, kb.minY + 1, "the dock above the keyboard")
        XCTAssertTrue(el("request.submit").isHittable, "Submit in reach with the keyboard up")
        shot("request-text-keyboard-light")
        // What is typed and what sends it are in the dock, not scrolled out of it; the chat shows above it.
        for (id, what) in [("request.text.c2", "the entry"), ("request.submit", "Submit")] {
            let f = el(id).frame
            XCTAssertTrue(f.minY >= dock.minY - 0.5 && f.maxY <= dock.maxY + 0.5, "\(what) in the dock with the keyboard up: \(f) in \(dock)")
        }
        XCTAssertGreaterThan(dock.minY, el("pane.chat.zerokit").frame.minY + 40, "the chat above the dock")
        el("request.submit").tap()
        let a = sentAnswer()
        XCTAssertEqual(a?["option"] as? String, "c2")
        XCTAssertEqual(a?["text"] as? String, "release-2")
        XCTAssertTrue(waitFor(5) { self.el("composer.box").exists }, "the message box is back")
    }

    func testRequestTwoQuestionsInTheSheet() {
        openRequests("questions")
        shot("request-questions-dock-light")
        el("request.open").tap()
        wait(el("request.sheet"), 5, "the sheet")
        el("request.q.q1.hot").tap()
        el("request.sheet.submit").tap()
        XCTAssertNil(sentAnswer(1), "Submit waits for every answer")
        el("request.q.q1.cold").tap()
        el("request.q.q2.night").tap()
        shot("request-questions-sheet-light")
        el("request.sheet.submit").tap()
        let a = sentAnswer()
        XCTAssertEqual(a?["option"] as? String, "submit")
        let answers = a?["answers"] as? [[String: Any]] ?? []
        XCTAssertEqual(answers.map { $0["question"] as? String }, ["q1", "q2"])
        XCTAssertEqual(answers.first?["options"] as? [String], ["hot", "cold"])
        XCTAssertEqual(answers.last?["options"] as? [String], ["night"])
        XCTAssertTrue(waitFor(5) { !self.el("request.sheet").exists }, "the sheet goes with the request")
    }

    func testRequestLongPlanIsReadAndAccepted() {
        openRequests("plan")
        shot("request-plan-dock-light")
        el("request.plan").tap()
        let doc = wait(el("request.plan.document"), 5, "the plan document")
        shot("request-plan-sheet-top-light")
        doc.swipeUp(velocity: .slow)
        doc.swipeUp(velocity: .slow)
        shot("request-plan-sheet-scrolled-light")
        XCTAssertTrue(el("request.option.p1").isHittable, "its answers under the plan")
        el("request.option.p1").tap()
        let a = sentAnswer()
        XCTAssertEqual(a?["request"] as? String, "plan")
        XCTAssertEqual(a?["option"] as? String, "p1")
    }

    func testRequestFoldedAndReopenedKeepsItsText() {
        openRequests("questions")
        el("request.open").tap()
        wait(el("request.sheet"), 5, "the sheet")
        el("request.q.q1.warm").tap()
        let other = wait(el("request.other.q2"), 5, "the second question's own answer")
        other.tap()
        other.typeText("after lunch")
        el("request.sheet.close").tap()
        XCTAssertTrue(waitFor(5) { !self.el("request.sheet").exists }, "the sheet put away")
        el("request.dock.fold").tap()
        wait(el("request.dock.folded"), 5, "the folded dock")
        shot("request-folded-light")
        el("request.dock.folded").tap()
        wait(el("request.open"), 5, "the dock again").tap()
        let again = wait(el("request.other.q2"), 5, "the entry again")
        XCTAssertEqual(again.value as? String, "after lunch", "the typed answer kept")
        el("request.sheet.submit").tap()
        let a = sentAnswer()
        let answers = a?["answers"] as? [[String: Any]] ?? []
        XCTAssertEqual(answers.first?["options"] as? [String], ["warm"])
        XCTAssertEqual(answers.last?["text"] as? String, "after lunch")
        XCTAssertEqual(answers.last?["options"] as? [String], [])
    }

    func testRequestLinkAndDeadline() {
        openRequests("url")
        XCTAssertTrue(el("request.url").isHittable, "the address, to open")
        XCTAssertTrue(el("request.deadline").exists, "the time left")
        shot("request-url-light")
    }

    /// A plan read by reference (Loading while the read is in flight, then a failed read with Retry), a sub-agent's
    /// request answered but not confirmed, and the dock over messages queued at the agent; light and dark.
    func testRequestPlanByReferenceNotConfirmedAndQueue() {
        for theme in ["light", "dark"] {
            openRequests("planref", theme: theme)
            wait(el("request.plan.loading"), 5, "Loading while the plan is read")
            shot("request-plan-loading-\(theme)")
            app.terminate()
            openRequests("planfail", theme: theme)
            wait(el("request.plan.failed"), 5, "the failed read")
            XCTAssertTrue(el("request.plan.retry").isHittable, "Retry")
            shot("request-plan-failed-\(theme)")
            app.terminate()
            openRequests("sticky", theme: theme)
            XCTAssertTrue(el("request.requester").exists, "from the sub-agent")
            shot("request-permission-\(theme)-subagent")
            el("request.option.o1").tap()
            wait(el("request.sending"), 3, "sent, waiting")
            wait(el("request.unconfirmed"), 8, "sent, not confirmed")
            XCTAssertTrue(el("request.option.o1").isEnabled, "answered again after the wait")
            shot("request-not-confirmed-\(theme)")
            app.terminate()
            _ = openChat(["YAHUI_UITEST_DEMO_REQUESTS": "permission", "YAHUI_UITEST_DEMO_QUEUE": "1", "YAHUI_CTL": env["YAHUI_CTL"] ?? ""], theme: theme)
            wait(el("request.dock"), 10, "the request dock")
            XCTAssertLessThanOrEqual(el("request.dock").frame.maxY, el("composer.box").frame.minY + 1, "the dock over the message box")
            el("request.dock.fold").tap()
            wait(el("request.dock.folded"), 5, "the folded dock")
            shot("request-queue-folded-\(theme)")
            el("request.dock.folded").tap()
            wait(el("request.option.o1"), 5, "the dock again")
            shot("request-queue-\(theme)")
            app.terminate()
        }
    }

    /// An agent being started, drawn in place of the conversation (`YAHUI_UITEST_DEMO_LAUNCH`): starting; its ask, with
    /// no dock, answered by a tap on the card's option; needing the terminal, its Details open; signed out. Light and dark.
    func testLaunchCardsAndTheAskAnsweredOnTheCard() {
        let ctl = env["YAHUI_CTL"] ?? ""
        for theme in ["light", "dark"] {
            openChat(["YAHUI_UITEST_DEMO_LAUNCH": "starting"], theme: theme)
            Thread.sleep(forTimeInterval: 0.5)
            shot("launch-starting-\(theme)")
            app.terminate()

            if !ctl.isEmpty { FileManager.default.createFile(atPath: ctl + "/answer.out", contents: Data()) }
            openChat(["YAHUI_UITEST_DEMO_LAUNCH": "asking", "YAHUI_CTL": ctl], theme: theme)
            let yes = wait(region("launch-opt:trust:yes"), 10, "the ask's option on its card")
            XCTAssertFalse(el("request.dock").exists, "no dock for a launch's ask")
            XCTAssertGreaterThanOrEqual(yes.frame.height, 43.5, "a finger-sized option")
            shot("launch-ask-\(theme)")
            // A region of the canvas: tapped where it is (XCTest finds no hit point of its own for it).
            point(yes.frame.midX, yes.frame.midY).tap()
            let a = sentAnswer()
            XCTAssertEqual(a?["request"] as? String, "trust")
            XCTAssertEqual(a?["option"] as? String, "yes")
            XCTAssertTrue(waitFor(5) { !self.region("launch-opt:").exists }, "the ask left; the launch starts on")
            app.terminate()

            openChat(["YAHUI_UITEST_DEMO_LAUNCH": "needs_terminal"], theme: theme)
            let details = wait(region("launch-details"), 10, "Details")
            point(details.frame.midX, details.frame.midY).tap()
            XCTAssertTrue(waitFor(3) { self.region("launch-details").label == "Hide details" }, "Details open")
            shot("launch-terminal-details-\(theme)")
            app.terminate()

            openChat(["YAHUI_UITEST_DEMO_LAUNCH": "signed_out"], theme: theme)
            Thread.sleep(forTimeInterval: 0.5)
            shot("launch-sign-in-\(theme)")
            app.terminate()
        }
    }

    // MARK: A request the agent dropped (`lapsed`): its sentence, Submit and Dismiss

    /// The sentence a lapsed card draws, as the element carrying it.
    func lapseSentence(in container: XCUIElement? = nil) -> XCUIElement {
        let all = app.descendants(matching: .any).matching(identifier: "request.lapsed").allElementsBoundByIndex
        guard let c = container?.frame else { return all.first ?? el("request.lapsed") }
        return all.first { c.contains($0.frame) } ?? el("request.lapsed")
    }

    /// `e` lies whole inside `box` (not cut by its edge or the screen's).
    func assertWhole(_ e: XCUIElement, in box: CGRect, _ what: String) {
        let f = e.frame
        XCTAssertTrue(box.insetBy(dx: -0.5, dy: -0.5).contains(f), "\(what) whole in its card: \(f) in \(box)")
        XCTAssertTrue(app.windows.firstMatch.frame.contains(f), "\(what) on the screen: \(f)")
    }

    func testRequestLapsedQuestionSubmittedFromTheDock() {
        openRequests("lapsed")
        let dock = el("request.dock").frame
        let sentence = wait(lapseSentence(), 5, "the lapsed sentence")
        XCTAssertTrue(sentence.label.hasSuffix("dropped this question when its turn ended. An answer is sent as a message."), sentence.label)
        XCTAssertTrue(app.staticTexts["Claude asked"].exists, "the kicker: the agent asked, it no longer asks")
        XCTAssertFalse(app.staticTexts["Claude is asking"].exists, "not \"is asking\"")
        assertWhole(sentence, in: dock, "the sentence")
        // Two lines at a phone's width: drawn whole, not cut to one with an ellipsis.
        XCTAssertGreaterThan(sentence.frame.height, 30, "the sentence wraps, not cut short")
        let dismiss = el("request.option.dismiss"), submit = el("request.submit")
        for (b, what) in [(dismiss, "Dismiss"), (submit, "Submit")] {
            XCTAssertTrue(b.isHittable, what)
            XCTAssertGreaterThanOrEqual(b.frame.height, 44, "\(what) finger sized")
            assertWhole(b, in: dock, what)
        }
        XCTAssertFalse(submit.isEnabled, "Submit waits for a choice")
        XCTAssertTrue(dismiss.isEnabled, "Dismiss is always there")
        XCTAssertLessThanOrEqual(dock.maxY, el("composer.box").frame.minY + 1, "the dock over the message box")
        shot("request-lapsed-dock-light")
        el("request.q.call_1/q1.o2").tap()
        XCTAssertTrue(waitFor(2) { submit.isEnabled }, "a choice enables Submit")
        shot("request-lapsed-chosen-light")
        submit.tap()
        let a = sentAnswer()
        XCTAssertEqual(a?["request"] as? String, "lapsed")
        XCTAssertEqual(a?["option"] as? String, "submit")
        let answers = a?["answers"] as? [[String: Any]] ?? []
        XCTAssertEqual(answers.map { $0["question"] as? String }, ["call_1/q1"])
        XCTAssertEqual(answers.first?["options"] as? [String], ["o2"])
        XCTAssertTrue(waitFor(5) { !self.el("request.dock").exists }, "the request left")
    }

    func testRequestLapsedQuestionDismissedFromTheDock() {
        openRequests("lapsed")
        el("request.option.dismiss").tap()
        let a = sentAnswer()
        XCTAssertEqual(a?["request"] as? String, "lapsed")
        XCTAssertEqual(a?["option"] as? String, "dismiss")
        XCTAssertEqual((a?["answers"] as? [Any])?.count, 0, "nothing answered")
        XCTAssertTrue(a?["text"] is NSNull, "no text")
        XCTAssertTrue(waitFor(5) { !self.el("request.dock").exists }, "the request left")
    }

    /// Four questions: the dock shows the sentence, the first question, Dismiss and Answer; the sheet shows the
    /// sentence; two of four answered (a choice, a typed note with the keyboard up) and sent: a lapsed form goes with
    /// the questions answered.
    func testRequestLapsedFormPartlyAnsweredInTheSheet() {
        openRequests("lapsedform")
        let dock = el("request.dock").frame
        let sentence = wait(lapseSentence(), 5, "the lapsed sentence")
        XCTAssertTrue(sentence.label.hasSuffix("dropped these questions when its turn ended. An answer is sent as a message."), sentence.label)
        assertWhole(sentence, in: dock, "the sentence")
        XCTAssertTrue(app.staticTexts["Which colour should the banner use?"].exists, "the first question")
        let dismiss = el("request.option.dismiss"), open = el("request.open")
        for (b, what) in [(dismiss, "Dismiss"), (open, "Answer")] {
            XCTAssertTrue(b.isHittable, what)
            XCTAssertGreaterThanOrEqual(b.frame.height, 44, "\(what) finger sized")
            assertWhole(b, in: dock, what)
        }
        XCTAssertEqual(open.label, "Answer")
        XCTAssertLessThanOrEqual(dock.maxY, el("composer.box").frame.minY + 1, "the dock over the message box")
        shot("request-lapsedform-dock-light")
        open.tap()
        let sheet = wait(el("request.sheet"), 5, "the sheet")
        Thread.sleep(forTimeInterval: 0.6)
        let inSheet = lapseSentence(in: sheet)
        XCTAssertTrue(sheet.frame.contains(inSheet.frame) && inSheet.isHittable, "the sentence in the sheet: \(inSheet.frame) in \(sheet.frame)")
        shot("request-lapsedform-sheet-light")
        el("request.q.call_2/q1.o2").tap()
        let note = wait(el("request.other.call_2/q4"), 5, "the note's entry")
        if !note.isHittable { sheet.swipeUp(velocity: .slow) }
        note.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard comes up for it")
        note.typeText("round corners")
        shot("request-lapsedform-sheet-keyboard-light")
        let submit = el("request.sheet.submit")
        XCTAssertTrue(submit.isHittable, "Submit in the bar with the keyboard up")
        // A lapsed form is sent with the questions answered: two of four.
        submit.tap()
        let a = sentAnswer()
        XCTAssertEqual(a?["request"] as? String, "lapsedform")
        XCTAssertEqual(a?["option"] as? String, "submit")
        let answers = a?["answers"] as? [[String: Any]] ?? []
        XCTAssertEqual(answers.map { $0["question"] as? String }, ["call_2/q1", "call_2/q4"])
        XCTAssertEqual(answers.first?["options"] as? [String], ["o2"])
        XCTAssertEqual(answers.last?["options"] as? [String], [])
        XCTAssertEqual(answers.last?["text"] as? String, "round corners")
        XCTAssertTrue(waitFor(5) { !self.el("request.sheet").exists && !self.el("request.dock").exists }, "the sheet and the dock leave")
    }

    // MARK: The sheet's form reached whole, with the keyboard up or down

    /// The sheet's element `id`, looked up inside the sheet: the dock under it has some of the same controls
    /// (Dismiss), and XCUITest may list them while the sheet is up.
    func sheetEl(_ id: String) -> XCUIElement {
        el("request.sheet").descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// The top of the keyboard host (`inputView`: the keyboard and its bar of typing predictions; the keyboard
    /// element starts under that bar), or the screen's bottom above the home indicator when the keyboard is down.
    var reachBottom: CGFloat {
        let input = app.otherElements["inputView"], kb = app.keyboards.firstMatch
        if input.exists { return min(input.frame.minY, kb.exists ? kb.frame.minY : .infinity) }
        return kb.exists ? kb.frame.minY : app.windows.firstMatch.frame.maxY - 34
    }

    /// The sheet's room for its form: from its bar's bottom to `reachBottom`.
    var sheetRoom: (top: CGFloat, bottom: CGFloat) { (sheetEl("request.sheet.close").frame.maxY, reachBottom) }

    /// A finger put down in the middle of the sheet's room and moved up by `by`: held at the end (no fling), or
    /// let go moving (`flick`).
    func dragSheet(_ by: CGFloat, flick: Bool = false) {
        let x = app.windows.firstMatch.frame.midX, room = sheetRoom, y = (room.top + room.bottom) / 2
        point(x, y).press(forDuration: 0.05, thenDragTo: point(x, y - by), withVelocity: flick ? .fast : .slow,
                          thenHoldForDuration: flick ? 0 : 0.2)
        Thread.sleep(forTimeInterval: flick ? 0.8 : 0.4)
    }

    /// The sheet's bar is near the screen's top: the sheet at full height.
    var sheetIsFull: Bool { sheetEl("request.sheet.close").frame.minY < app.windows.firstMatch.frame.height / 4 }

    /// Drags the sheet's content up a little at a time from the middle of its room until `last` stops moving: the
    /// form's end, whatever a swipe's length. Bounded.
    func scrollSheetToEnd(_ last: XCUIElement) {
        var y = last.frame.minY
        for _ in 0..<16 {
            let room = sheetRoom
            dragSheet(min(120, (room.bottom - room.top) / 3))
            let now = last.frame.minY
            if abs(now - y) < 0.5 { return }
            y = now
        }
    }

    /// `e` lies whole above the keyboard (or the home indicator) and takes a tap.
    func assertReachable(_ e: XCUIElement, _ what: String) {
        XCTAssertTrue(e.isHittable, "\(what) takes a tap")
        XCTAssertLessThanOrEqual(e.frame.maxY, reachBottom + 0.5, "\(what) whole above the keyboard or the home indicator: \(e.frame), bottom \(reachBottom)")
        XCTAssertGreaterThanOrEqual(e.frame.minY, sheetEl("request.sheet.close").frame.maxY, "\(what) under the sheet's bar: \(e.frame)")
    }

    /// The lapsed form's sheet opens at half height; a finger swiping up from the middle of its content pulls it to
    /// full height, and drags there scroll the form to its end (Dismiss and Submit); with the keyboard up for the
    /// note the end is reached again above the keyboard; Dismiss pressed there sends.
    func testRequestLapsedFormSheetEndWithTheKeyboardUp() {
        openRequests("lapsedform")
        el("request.open").tap()
        wait(el("request.sheet"), 5, "the sheet")
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertFalse(sheetIsFull, "the sheet opens at half height: \(sheetEl("request.sheet.close").frame)")
        dragSheet(240, flick: true)
        XCTAssertTrue(waitFor(2) { self.sheetIsFull }, "a swipe on its content pulls the sheet to full height: \(sheetEl("request.sheet.close").frame)")
        let dismiss = sheetEl("request.option.dismiss"), submit = sheetEl("request.submit")
        scrollSheetToEnd(dismiss)
        assertReachable(dismiss, "Dismiss")
        assertReachable(submit, "Submit")
        shot("request-lapsedform-sheet-end-light")
        let note = sheetEl("request.other.call_2/q4")
        note.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard comes up for the note")
        note.typeText("round corners")
        Thread.sleep(forTimeInterval: 0.6)
        scrollSheetToEnd(dismiss)
        shot("request-lapsedform-sheet-keyboard-end-light")
        assertReachable(dismiss, "Dismiss with the keyboard up")
        assertReachable(submit, "Submit with the keyboard up")
        dismiss.tap()
        let a = sentAnswer()
        XCTAssertEqual(a?["request"] as? String, "lapsedform")
        XCTAssertEqual(a?["option"] as? String, "dismiss")
    }

    /// A typed answer's entry that takes the keyboard ends with its whole row above the keyboard host, with room
    /// under it, and its question's text in view: the first question's Other tapped in the half-height sheet, and
    /// the note at the end of the lapsed form tapped after one swipe on the sheet, where it is in view but low (the
    /// system scrolls only the field's line of text into view, flush with the bar of typing predictions).
    func testRequestSheetEntryFocusedAboveTheKeyboard() {
        for (id, title, name) in [("request.other.call_2/q1", "Which colour should the banner use?", "first"),
                                  ("request.other.call_2/q4", "Anything to add?", "note")] {
            openRequests("lapsedform")
            el("request.open").tap()
            let sheet = wait(el("request.sheet"), 5, "the sheet")
            Thread.sleep(forTimeInterval: 0.6)
            if name == "note" {
                sheet.swipeUp(velocity: .slow)
                Thread.sleep(forTimeInterval: 0.6)
            }
            let field = sheetEl(id)
            field.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard comes up for the \(name) entry")
            Thread.sleep(forTimeInterval: 1)
            shot("request-lapsedform-sheet-focused-\(name)-light")
            let row = sheetEl(id + ".row").frame, bottom = reachBottom
            XCTAssertLessThanOrEqual(row.maxY, bottom - 8, "the \(name) entry's whole row above the keyboard host with room under it: \(row), host from \(bottom)")
            XCTAssertGreaterThanOrEqual(row.minY, sheetRoom.top, "the \(name) entry's row under the sheet's bar: \(row)")
            let t = app.staticTexts.matching(identifier: title).allElementsBoundByIndex.last ?? app.staticTexts[title]
            XCTAssertTrue(t.exists, "the \(name) question's text")
            XCTAssertGreaterThanOrEqual(t.frame.minY, sheetRoom.top, "the \(name) question's text in view: \(t.frame)")
            app.terminate()
        }
    }

    /// The screen's pixels (RGBA) and how many there are to a point.
    struct ScreenPixels {
        let bytes: [UInt8], width: Int, height: Int, scale: CGFloat
        init(_ shot: XCUIScreenshot, pointsWide: CGFloat) {
            let cg = shot.image.cgImage!
            width = cg.width; height = cg.height; scale = CGFloat(cg.width) / pointsWide
            var b = [UInt8](repeating: 0, count: width * height * 4)
            let ctx = CGContext(data: &b, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            bytes = b
        }
        /// The share of the pixels in `r` (points) whose blue stands clearly over their red: the link colour's tint.
        func blueShare(_ r: CGRect) -> Double {
            var n = 0, blue = 0
            for y in max(0, Int(r.minY * scale))..<min(height, Int(r.maxY * scale)) {
                for x in max(0, Int(r.minX * scale))..<min(width, Int(r.maxX * scale)) {
                    let i = (y * width + x) * 4
                    n += 1
                    if Int(bytes[i + 2]) - Int(bytes[i]) > 16 { blue += 1 }
                }
            }
            return n == 0 ? 0 : Double(blue) / Double(n)
        }
    }

    /// While the sheet is up at half height the dock's card under it is not drawn: on the screen, where the dock's
    /// Dismiss (drawn in the link colour) would show through the translucent sheet, no trace of its tint.
    func testRequestDockCardHiddenUnderItsSheet() {
        openRequests("lapsedform")
        let wide = app.windows.firstMatch.frame.width
        let dismiss = el("request.option.dismiss").frame.insetBy(dx: 4, dy: 6)
        let drawn = ScreenPixels(XCUIScreen.main.screenshot(), pointsWide: wide).blueShare(dismiss)
        el("request.open").tap()
        wait(el("request.sheet"), 5, "the sheet")
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertFalse(sheetIsFull, "the sheet at half height")
        XCTAssertLessThan(sheetEl("request.sheet.close").frame.maxY, dismiss.minY - 40, "the dock's Dismiss under the sheet")
        shot("request-lapsedform-sheet-over-dock-light")
        let under = ScreenPixels(XCUIScreen.main.screenshot(), pointsWide: wide).blueShare(dismiss)
        print("dock tint: drawn \(drawn), under the sheet \(under), at \(dismiss)")
        XCTAssertGreaterThan(drawn, 0.03, "the dock's Dismiss seen on the screen before the sheet: \(drawn)")
        XCTAssertLessThan(under, drawn / 10, "no trace of the dock's Dismiss under the sheet: \(under) of \(drawn)")
    }

    /// A form that counts down to one of its question's choices: the time left stands on that choice in the dock's
    /// card and in the sheet, and nowhere else on the card; the dock's summary of a form in a sheet has the time
    /// left in its kicker. Light and dark.
    func testRequestCountingChoiceInTheDockAndTheSheet() {
        let choice = "request.q.call_3/q1.call_3/q1.o2"
        func countsOn(_ row: XCUIElement, _ what: String) {
            let value = row.value as? String ?? ""
            XCTAssertTrue(value.hasPrefix("Square at ") && value.hasSuffix("unless you answer"), "\(what): the time left on the choice: \(value)")
        }
        openRequests("countform")
        countsOn(wait(el(choice), 5, "the choice taken at the deadline"), "dock")
        let row = el(choice).frame
        for d in el("request.dock").descendants(matching: .any).matching(identifier: "request.deadline").allElementsBoundByIndex {
            XCTAssertTrue(row.insetBy(dx: -1, dy: -1).contains(d.frame), "no countdown but the choice's on the card: \(d.frame) outside \(row)")
        }
        shot("request-countform-dock-light")
        for theme in ["light", "dark"] {
            openRequests("countsheet", theme: theme)
            XCTAssertTrue(el("request.dock").descendants(matching: .any).matching(identifier: "request.deadline").firstMatch.exists,
                          "the dock's summary: the kicker counts down")
            shot("request-countsheet-dock-\(theme)")
            el("request.open").tap()
            wait(el("request.sheet"), 5, "the sheet")
            countsOn(wait(sheetEl(choice), 5, "the choice in the sheet"), "sheet")
            // At rest a second: what still shows above the sheet's top edge.
            Thread.sleep(forTimeInterval: 1.2)
            shot("request-countsheet-sheet-\(theme)")
        }
    }

    /// The older form of several questions: with the keyboard up for the last question's Other, its last button
    /// (Submit, beside Chat about this) is reached by scrolling.
    func testRequestQuestionsSheetEndWithTheKeyboardUp() {
        openRequests("questions")
        el("request.open").tap()
        wait(el("request.sheet"), 5, "the sheet")
        Thread.sleep(forTimeInterval: 0.6)
        let other = sheetEl("request.other.q2")
        if !other.isHittable { scrollSheetToEnd(other) }
        other.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard comes up")
        other.typeText("after lunch")
        let submit = sheetEl("request.submit"), decline = sheetEl("request.option.decline")
        scrollSheetToEnd(submit)
        shot("request-questions-sheet-keyboard-end-light")
        assertReachable(submit, "Submit with the keyboard up")
        assertReachable(decline, "Chat about this with the keyboard up")
    }

    func testRequestLapsedFormDismissedFromTheDock() {
        openRequests("lapsedform")
        el("request.option.dismiss").tap()
        let a = sentAnswer()
        XCTAssertEqual(a?["request"] as? String, "lapsedform")
        XCTAssertEqual(a?["option"] as? String, "dismiss")
        XCTAssertEqual((a?["answers"] as? [Any])?.count, 0, "nothing answered")
        XCTAssertFalse(el("request.sheet").exists, "no sheet on the way")
        XCTAssertTrue(waitFor(5) { !self.el("request.dock").exists }, "the request left")
    }

    /// The lapsed cards in dark: the question in the dock, the form in the dock and in its sheet (half height over
    /// the dock, the note taking the keyboard, the end with the keyboard up).
    func testRequestLapsedPicturesDark() {
        openRequests("lapsed", theme: "dark")
        shot("request-lapsed-dock-dark")
        app.terminate()
        openRequests("lapsedform", theme: "dark")
        shot("request-lapsedform-dock-dark")
        el("request.open").tap()
        wait(el("request.sheet"), 5, "the sheet")
        Thread.sleep(forTimeInterval: 0.6)
        shot("request-lapsedform-sheet-dark")
        el("request.sheet").swipeUp(velocity: .slow)
        Thread.sleep(forTimeInterval: 0.6)
        sheetEl("request.other.call_2/q4").tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard comes up for the note")
        Thread.sleep(forTimeInterval: 1)
        shot("request-lapsedform-sheet-focused-note-dark")
        scrollSheetToEnd(sheetEl("request.option.dismiss"))
        shot("request-lapsedform-sheet-keyboard-end-dark")
    }

    /// Each kind in dark: the dock, the plan sheet, the questions sheet, the entry with the keyboard up, the address.
    func testRequestPicturesDark() {
        openRequests("plan,url", theme: "dark")
        shot("request-plan-dock-dark")
        el("request.plan").tap()
        wait(el("request.plan.document"), 5, "the plan document")
        shot("request-plan-sheet-dark")
        el("request.sheet.close").tap()
        app.terminate()
        openRequests("url,permission", theme: "dark")
        shot("request-url-dark")
        app.terminate()
        openRequests("questions,text", theme: "dark")
        el("request.open").tap()
        wait(el("request.sheet"), 5, "the sheet")
        el("request.q.q1.hot").tap()
        shot("request-questions-sheet-dark")
        el("request.sheet.close").tap()
        app.terminate()
        openRequests("text", theme: "dark")
        el("request.choice.c2").tap()
        wait(el("request.text.c2"), 5, "the answer's entry").typeText("release")
        shot("request-text-keyboard-dark")
    }
}
