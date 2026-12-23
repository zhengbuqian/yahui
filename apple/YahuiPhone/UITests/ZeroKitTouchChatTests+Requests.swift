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
