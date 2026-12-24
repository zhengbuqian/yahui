import AppState
import Foundation
import Testing
@testable import ChatHost

/// Pending requests as the live state carries them → the answer form: its mode, what a press, Submit and a key
/// send, the time left, the plan document, and a refused answer.
@Suite("Request forms")
@MainActor
struct ZeroKitRequestFormTests {
    typealias Form = ZeroKitRequestForm

    /// A chat whose live state holds `requests` (JSON objects), answerable from here.
    static func chat(_ requests: [String], answerable: Bool = true, upserts: [String] = [],
                     prepare: (ZeroKitChatController) -> Void = { _ in }) -> ZeroKitChatController {
        let c = ZeroKitChatController(machineId: "machine-a", paneId: "p1", model: nil)
        prepare(c)
        let caps = answerable ? #"{"available":["request.answer"],"unavailable":{}}"# : #"{"available":[],"unavailable":{"request.answer":"answer_in_terminal"}}"#
        c.applyPush(.apply(headerJSON: #"{"info":{"title":"Requests"},"capabilities":"# + caps + #","live":{"requests":["#
                           + requests.joined(separator: ",") + "]}}", upserts: upserts, removed: []))
        return c
    }

    static let permission = #"{"id":"r1","kind":"permission","title":"Run a command","subject":{"command":"make","url":"https://relay.example.com/a"},"options":[{"id":"o1","label":"Yes","kind":"allow_once"},{"id":"o2","label":"Always","kind":"allow_always"},{"id":"o3","label":"No","kind":"reject_once"},{"id":"o4","label":"Settings","kind":"other","in_terminal":true}]}"#
    static let text = #"{"id":"r2","kind":"question","types_text":true,"questions":[{"id":"q1","text":"Which branch?","allows_text":true,"options":[{"id":"c1","label":"main"},{"id":"c2","label":"Other"}]}],"options":[{"id":"c1","label":"main","kind":"submit"},{"id":"c2","label":"Other","kind":"other","takes_text":true},{"id":"esc","label":"Cancel","kind":"cancel"}]}"#
    static let questions = #"{"id":"r3","kind":"question","answer_by":"questions","types_text":true,"questions":[{"id":"q1","text":"Which?","multi_select":true,"allows_text":true,"options":[{"id":"a","label":"A"},{"id":"b","label":"B"}]},{"id":"q2","text":"When?","allows_text":true,"options":[{"id":"now","label":"Now"},{"id":"later","label":"Later"}]}],"options":[{"id":"submit","label":"Submit answers","kind":"submit"},{"id":"decline","label":"Chat about this","kind":"decline"}]}"#
    static let plan = ##"{"id":"r4","kind":"plan_approval","title":"Ready?","types_text":true,"deadline":"2026-12-01T10:05:00Z","default_option":"p2","subject":{"plan":{"text":"# Plan\n\n1. First step\n2. Second step\n"}},"options":[{"id":"p1","label":"Yes","kind":"allow_once"},{"id":"p2","label":"Keep planning","kind":"reject_once","takes_text":true}]}"##

    /// Waits (up to 10 s) until `done` holds: other suites draw on the main actor meanwhile.
    static func until(_ done: () -> Bool) async {
        for _ in 0..<500 where !done() { try? await Task.sleep(for: .milliseconds(20)) }
    }

    static func request(_ c: ZeroKitChatController, _ id: String) throws -> Form.Request {
        try #require(c.requests.pending.first { $0.id == id })
    }

    @Test func liveRequestCarriesItsAddressPlanAndDeadline() throws {
        let c = Self.chat([Self.permission, Self.plan])
        let p = try Self.request(c, "r1"), r = try Self.request(c, "r4")
        #expect(p.url == "https://relay.example.com/a")
        #expect(r.plan?.text == "# Plan\n\n1. First step\n2. Second step\n")
        #expect(r.deadline == ISO8601DateFormatter().date(from: "2026-12-01T10:05:00Z"))
        #expect(r.defaultOption == "p2")
        #expect(Form.deadlineOption(r, .options) == Form.DeadlineOption(question: nil, option: "p2"))
        #expect(Form.deadlineOption(p, .options) == nil)
        #expect(Form.planSteps(r.plan!.text!) == 2)
    }

    @Test func modesFollowTheRequest() throws {
        let c = Self.chat([Self.permission, Self.text, Self.questions])
        #expect(c.requests.mode(try Self.request(c, "r1")) == .options)
        #expect(c.requests.mode(try Self.request(c, "r2")) == .question)
        #expect(c.requests.mode(try Self.request(c, "r3")) == .questions)
        let flat = Self.chat([Self.text], answerable: false)
        guard case .read = flat.requests.mode(try Self.request(flat, "r2")) else { Issue.record("answered in the terminal: read only"); return }
    }

    @Test func buttonsSendTheirOptionAndTheTerminalOnesSendNothing() throws {
        let r = try Self.request(Self.chat([Self.permission]), "r1")
        var d = Form.Draft()
        #expect(Form.press(r, r.options[1], &d) == .send(Form.Answer(requestId: "r1", optionId: "o2")))
        #expect(Form.press(r, r.options[3], &d) == .terminal)
    }

    @Test func anOptionThatTakesTextOpensItsEntryThenSendsTheText() throws {
        let r = try Self.request(Self.chat([Self.plan]), "r4")
        var d = Form.Draft()
        #expect(Form.press(r, r.options[1], &d) == .none)
        #expect(d.typing == "p2")
        #expect(Form.submit(r, .options, &d) == .none, "no text yet")
        d.texts["p2"] = "Split step 2"
        #expect(Form.submit(r, .options, &d) == .send(Form.Answer(requestId: "r4", optionId: "p2", text: "Split step 2")))
    }

    @Test func oneQuestionSubmitsTheChoiceAndItsText() throws {
        let r = try Self.request(Self.chat([Self.text]), "r2")
        var d = Form.Draft()
        #expect(Form.choices(r).map(\.id) == ["c1", "c2"])
        #expect(Form.foot(r, .question).map(\.id) == ["esc"])
        #expect(Form.submit(r, .question, &d) == .none, "nothing chosen")
        d.choice = "c2"
        #expect(!Form.canSubmit(r, .question, d), "its text is blank")
        d.texts["c2"] = "release"
        #expect(Form.submit(r, .question, &d) == .send(Form.Answer(requestId: "r2", optionId: "c2", text: "release")))
        d.choice = "c1"
        #expect(Form.submit(r, .question, &d) == .send(Form.Answer(requestId: "r2", optionId: "c1")))
    }

    @Test func questionsTogetherSendOneEntryEachAndTheDeclineAlone() throws {
        let r = try Self.request(Self.chat([Self.questions]), "r3")
        let q1 = r.questions[0], q2 = r.questions[1]
        var d = Form.Draft()
        Form.toggle(q1, "a", &d)
        Form.setOther(q1, "C too", &d)
        #expect(!Form.isComplete(r, d))
        Form.toggle(q2, "now", &d)
        Form.setOther(q2, "at noon", &d)
        #expect(Form.chosen(r, q2, d).isEmpty, "the typed answer replaces the choice of a question of one choice")
        #expect(Form.submit(r, .questions, &d) == .send(Form.Answer(requestId: "r3", optionId: "submit", answers: [
            QuestionAnswerValue(questionId: "q1", optionIds: ["a"], text: "C too"),
            QuestionAnswerValue(questionId: "q2", optionIds: [], text: "at noon"),
        ])))
        Form.toggle(q2, "later", &d)
        #expect(Form.answer(r, q2, d) == QuestionAnswerValue(questionId: "q2", optionIds: ["later"]))
        #expect(Form.foot(r, .questions).map(\.id) == ["decline"])
        #expect(Form.press(r, r.options[1], &d) == .send(Form.Answer(requestId: "r3", optionId: "decline")))
    }

    /// Questions the agent dropped when its turn ended (`lapsed`), still offered, with the option that puts the card
    /// away; `n` questions.
    static func lapsed(_ n: Int, code: String? = "turn_ended") -> String {
        let qs = [#"{"id":"call_1/q1","header":"Colour","text":"Pick a colour","options":[{"id":"o1","label":"Red"},{"id":"o2","label":"Blue"}],"allows_text":true}"#,
                  #"{"id":"call_1/q2","header":"Note","text":"Anything to add?","allows_text":true}"#,
                  #"{"id":"call_1/q3","header":"Shape","text":"Pick a shape","options":[{"id":"o1","label":"Circle"},{"id":"o2","label":"Square"}]}"#,
                  #"{"id":"call_1/q4","header":"Border","text":"Pick a border","options":[{"id":"o1","label":"Thin"},{"id":"o2","label":"Wide"}]}"#]
        let lapse = code.map { #""lapsed":"\#($0)","# } ?? ""
        let dismiss = code == nil ? "" : #",{"id":"dismiss","label":"Dismiss","kind":"dismiss"}"#
        return #"{"id":"rq_1","kind":"question","answer_by":"questions","types_text":true,"blocking":false,"# + lapse
            + #""options":[{"id":"submit","label":"Submit","kind":"submit"}"# + dismiss + #"],"questions":["# + qs.prefix(n).joined(separator: ",") + "]}"
    }

    /// A lapsed request says why in one sentence (the agent's name, "these questions" for several, a general
    /// sentence for a code without words of its own); one the agent holds says nothing.
    @Test func aLapsedRequestSaysWhy() throws {
        let one = try Self.request(Self.chat([Self.lapsed(1)]), "rq_1"), two = try Self.request(Self.chat([Self.lapsed(2)]), "rq_1")
        #expect(one.lapsed == "turn_ended")
        #expect(Form.lapse(one, agentName: "Codex") == "Codex dropped this question when its turn ended. An answer is sent as a message.")
        #expect(Form.lapse(two, agentName: "Codex") == "Codex dropped these questions when its turn ended. An answer is sent as a message.")
        let other = try Self.request(Self.chat([Self.lapsed(1, code: "brand_new_reason")]), "rq_1")
        #expect(Form.lapse(other, agentName: "Codex") == "Codex no longer holds this question. An answer is sent as a message.")
        let held = try Self.request(Self.chat([Self.lapsed(2, code: nil)]), "rq_1")
        #expect(held.lapsed == nil && Form.lapse(held, agentName: "Codex") == nil)
        #expect(Form.dismissOptions(held).isEmpty && Form.foot(held, .questions).isEmpty)
        // The agent no longer asks: the kicker says it asked.
        #expect(Form.kicker(two, agentName: "Codex") == "Codex asked")
        #expect(Form.kicker(held, agentName: "Codex") == "Codex is asking")
    }

    /// Dismiss sits beside Submit (the form's other options), quiet, pressed with nothing chosen: `request.answer`
    /// with its option alone. Submit, on a lapsed request, is on once any question has an answer.
    @Test func dismissSendsItsOptionAlone() throws {
        let r = try Self.request(Self.chat([Self.lapsed(2)]), "rq_1")
        #expect(Form.mode(r, capabilities: Self.chat([Self.lapsed(2)]).requests.capabilities, agentName: "Codex") == .questions)
        let dismiss = try #require(Form.dismissOptions(r).first)
        #expect(Form.foot(r, .questions).map(\.id) == ["dismiss"])
        #expect(Form.tone(r, dismiss) == .plain)
        #expect(Form.sender(r, .questions, Form.Draft(), optionId: "dismiss") == .option("dismiss"))
        var d = Form.Draft()
        #expect(!Form.canSubmit(r, .questions, d), "nothing chosen: Submit is off")
        #expect(Form.press(r, dismiss, &d) == .send(Form.Answer(requestId: "rq_1", optionId: "dismiss")))
        Form.toggle(r.questions[0], "o2", &d)
        Form.setOther(r.questions[1], "Soon", &d)
        #expect(Form.submit(r, .questions, &d) == .send(Form.Answer(requestId: "rq_1", optionId: "submit", answers: [
            QuestionAnswerValue(questionId: "call_1/q1", optionIds: ["o2"]),
            QuestionAnswerValue(questionId: "call_1/q2", optionIds: [], text: "Soon"),
        ])))
    }

    /// A lapsed form of four questions is sent with the ones answered (the source sends them as one message): Submit
    /// is on with two answered and the answer holds exactly those two; with none it is off. The same form the agent
    /// still holds waits for every question.
    @Test func aLapsedFormIsSentWithTheQuestionsAnswered() throws {
        let r = try Self.request(Self.chat([Self.lapsed(4)]), "rq_1")
        var d = Form.Draft()
        #expect(!Form.canSubmit(r, .questions, d), "none answered: Submit is off")
        #expect(Form.incompleteTip(r) == "Answer a question")
        Form.toggle(r.questions[0], "o2", &d)
        Form.setOther(r.questions[1], "Round corners", &d)
        #expect(Form.canSubmit(r, .questions, d), "two of four answered")
        #expect(Form.submit(r, .questions, &d) == .send(Form.Answer(requestId: "rq_1", optionId: "submit", answers: [
            QuestionAnswerValue(questionId: "call_1/q1", optionIds: ["o2"]),
            QuestionAnswerValue(questionId: "call_1/q2", optionIds: [], text: "Round corners"),
        ])))
        let held = try Self.request(Self.chat([Self.lapsed(4, code: nil)]), "rq_1")
        #expect(!Form.canSubmit(held, .questions, d), "held by the agent: two of four is not enough")
        #expect(Form.incompleteTip(held) == "Answer every question")
    }

    @Test func keysSendWhatAClickSends() throws {
        let c = Self.chat([Self.permission, Self.text, Self.questions])
        let p = try Self.request(c, "r1"), t = try Self.request(c, "r2"), qs = try Self.request(c, "r3")
        // A card of buttons: 2 marks the second option, Return presses it.
        var d = Form.Draft(), click = Form.Draft()
        #expect(Form.key(.number(2), p, .options, &d) == Form.Intent.none)
        #expect(Form.key(.confirm, p, .options, &d) == Form.press(p, p.options[1], &click))
        #expect(Form.key(.number(9), p, .options, &d) == nil)
        #expect(Form.key(.escape, p, .options, &d) == nil)
        // One question: 1 chooses the first choice, Return submits as Submit does.
        d = Form.Draft()
        _ = Form.key(.number(1), t, .question, &d)
        click = Form.Draft(); click.choice = "c1"
        #expect(Form.key(.confirm, t, .question, &d) == Form.submit(t, .question, &click))
        // Questions together: numbers answer the question in turn, Return goes on, then submits.
        d = Form.Draft()
        _ = Form.key(.number(2), qs, .questions, &d)
        #expect(d.chosen["q1"] == ["b"])
        #expect(Form.key(.confirm, qs, .questions, &d) == Form.Intent.none)
        #expect(d.keyedQuestion == "q2")
        _ = Form.key(.number(1), qs, .questions, &d)
        #expect(d.chosen["q2"] == ["now"])
        click = Form.Draft()
        Form.toggle(qs.questions[0], "b", &click)
        Form.toggle(qs.questions[1], "now", &click)
        #expect(Form.key(.confirm, qs, .questions, &d) == Form.submit(qs, .questions, &click))
    }

    /// A form answered whole that counts down to a choice of its question (`default_option` names a question's option;
    /// its only option is Submit).
    static func counting(deadline: Bool = true, choices: Int = 3) -> String {
        let labels = ["Circle", "Square (recommended)", "Triangle", "Hexagon", "Star", "Diamond"]
        let opts = (1...choices).map { #"{"id":"q1.o\#($0)","label":"\#(labels[$0 - 1])"}"# }.joined(separator: ",")
        return #"{"id":"r6","kind":"question","answer_by":"questions","types_text":true,"#
            + (deadline ? #""deadline":"2026-12-01T10:05:00Z","# : "")
            + #""default_option":"q1.o2","options":[{"id":"submit","label":"Submit","kind":"submit"}],"questions":[{"id":"q1","header":"Shape","text":"Which shape should the badge have?","options":["# + opts + "]}]}"
    }

    /// The countdown stands on the question's choice taken at the deadline, and the kicker then has none; where the
    /// card draws no choices (read only, a summary) the kicker counts down. A default without a deadline draws
    /// nothing. Before: the question's choice was never the countdown's option, so the kicker always carried it.
    @Test func aQuestionsDefaultCountsDownOnItsChoice() throws {
        let c = Self.chat([Self.counting()])
        let r = try Self.request(c, "r6")
        #expect(r.defaultOption == "q1.o2")
        let mode = c.requests.mode(r)
        #expect(mode == .questions)
        #expect(Form.deadlineOption(r, mode) == Form.DeadlineOption(question: "q1", option: "q1.o2"))
        #expect(!Form.kickerCounts(r, mode, optionsDrawn: true), "no second countdown in the kicker")
        #expect(Form.kickerCounts(r, mode, optionsDrawn: false), "a summary of the form: the kicker counts down")
        #expect(Form.deadlineTip(r)?.hasPrefix("Square (recommended) at ") == true)

        let flat = Self.chat([Self.counting()], answerable: false)
        let ro = try Self.request(flat, "r6")
        let roMode = flat.requests.mode(ro)
        #expect(Form.deadlineOption(ro, roMode) == nil, "a card read only draws no choice to carry it")
        #expect(Form.kickerCounts(ro, roMode, optionsDrawn: true))

        let none = try Self.request(Self.chat([Self.counting(deadline: false)]), "r6")
        #expect(Form.deadlineOption(none, .questions) == nil)
        #expect(!Form.kickerCounts(none, .questions, optionsDrawn: true) && !Form.kickerCounts(none, .questions, optionsDrawn: false))
        #expect(Form.deadlineTip(none) == nil)
    }

    @Test func countdownCountsToTheDeadline() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        #expect(Form.countdown(until: t0.addingTimeInterval(299.5), now: t0) == "4:59")
        #expect(Form.countdown(until: t0.addingTimeInterval(3605), now: t0) == "1:00:05")
        #expect(Form.countdown(until: t0.addingTimeInterval(-5), now: t0) == "0:00")
    }

    @Test func refusedAnswerKeepsTheFormAndSaysWhy() async throws {
        let c = Self.chat([Self.text])
        let r = try Self.request(c, "r2")
        var sent: [Form.Answer] = []
        c.requests.send = { a in sent.append(a); return ("refused", "request_changed", nil, nil) }
        c.requests.edit("r2") { $0.choice = "c2"; $0.texts["c2"] = "release" }
        var d = c.requests.draft("r2")
        await c.requests.perform(Form.submit(r, .question, &d))
        #expect(sent == [Form.Answer(requestId: "r2", optionId: "c2", text: "release")])
        #expect(c.requests.draft("r2").texts["c2"] == "release")
        #expect(c.requests.refusals["r2"] == ZeroKitCommandCatalog.reasonDescription("request_changed", agentName: "The agent").text)
        #expect(c.requests.inflight == nil && !c.requests.busy)
        #expect(c.requests.status(r) == .refused(c.requests.refusals["r2"]!))
        // The request leaves: its form goes with it.
        c.applyPush(.apply(headerJSON: #"{"live":{"requests":[]}}"#, upserts: [], removed: []))
        #expect(c.requests.drafts.isEmpty && c.requests.refusals.isEmpty)
    }

    /// Sent: the form waits for the agent's record to take the request away; still there after the wait, it says
    /// so and can be answered again; the request leaving ends it.
    @Test func sentAnswerWaitsForTheRecordThenSaysNotConfirmed() async throws {
        let c = Self.chat([Self.permission])
        let r = try Self.request(c, "r1")
        c.requests.confirmWait = 0.05
        c.requests.send = { _ in ("delivered", nil, nil, "cmd-1") }
        var d = Form.Draft()
        await c.requests.perform(Form.press(r, r.options[0], &d))
        #expect(c.requests.status(r) == .waiting("Yes · sent, waiting for The agent…"))
        #expect(c.requests.busy)
        await Self.until { !c.requests.busy }
        #expect(c.requests.status(r) == .notConfirmed("Yes · sent, not confirmed: the request is still open"))
        #expect(!c.requests.busy, "it can be answered again")
        c.applyPush(.apply(headerJSON: #"{"live":{"requests":[]}}"#, upserts: [], removed: []))
        #expect(c.requests.inflight == nil)
    }

    /// A sub-agent's request says who asks; a request without a title has no second part in its kicker line.
    @Test func kickerLineSaysWhoAsksAndNoDefaultTitle() throws {
        let sub = #"{"id":"s1","kind":"permission","title":"Run a command","requester":{"name":"reviewer"},"options":[{"id":"o1","label":"Yes","kind":"allow_once"}]}"#
        let bare = #"{"id":"b1","kind":"permission","options":[{"id":"o1","label":"Yes","kind":"allow_once"}]}"#
        let c = Self.chat([sub, bare])
        let s = try Self.request(c, "s1"), b = try Self.request(c, "b1")
        #expect(s.requester == "reviewer")
        #expect(Form.heading(s, agentName: "The agent") == "Needs permission · Run a command · from reviewer")
        #expect(b.title.isEmpty)
        #expect(Form.heading(b, agentName: "The agent") == "Needs permission")
    }

    /// One primary per card: the first affirmative option; the other affirmative ones are quiet, a refusal is
    /// distinct, and an option chosen in the terminal is plain.
    @Test func optionsHaveOnePrimary() throws {
        let r = try Self.request(Self.chat([Self.permission]), "r1")
        #expect(r.options.map { Form.tone(r, $0) } == [.primary, .secondary, .deny, .plain])
    }

    /// A plan held by reference is read (Loading only while the read is in flight; failed, Retry reads again); a
    /// plan review without a plan of its own takes the plan of the tool call it is about.
    @Test func planByReferenceIsReadAndFallsBackToTheToolCall() async throws {
        let ref = #"{"content":{"id":"doc-1","version":"v1","size":24}}"#
        let byRef = #"{"id":"p1","kind":"plan_approval","subject":{"plan":"# + ref + #"},"options":[{"id":"y","label":"Yes","kind":"allow_once"}]}"#
        var fail = true
        var reads = 0
        let c = Self.chat([byRef]) { c in
            c.requests.readText = { r in
                reads += 1
                try await Task.sleep(for: .milliseconds(60))
                if fail { throw ChatSendError(code: "busy", message: "") }
                return r.id == "doc-1" ? "# Read plan\n\n1. One\n" : ""
            }
        }
        let r = try Self.request(c, "p1")
        #expect(c.requests.planState(r) == .loading)
        await Self.until { c.requests.planState(r) != .loading }
        #expect(c.requests.planState(r) == .failed)
        fail = false
        c.requests.retryPlan(r)
        #expect(c.requests.planState(r) == .loading)
        await Self.until { c.requests.planState(r) != .loading }
        #expect(c.requests.planState(r) == .text("# Read plan\n\n1. One\n"))
        #expect(c.requests.planDocument(r) != nil)
        #expect(reads == 2)

        let tool = ##"{"id":"tc-plan","position":"100","revision":"1","kind":"tool_call","call_id":"call-1","name":"ExitPlanMode","tool_kind":"plan","state":"running","display":{"type":"plan","body":{"text":"# Tool plan\n\n1. Two\n"}}}"##
        let toolRef = #"{"id":"tc-ref","position":"200","revision":"1","kind":"tool_call","call_id":"call-2","name":"ExitPlanMode","tool_kind":"plan","state":"running","display":{"type":"plan","body":"# + ref + #"}}"#
        let viaTool = #"{"id":"t1","kind":"plan_approval","tool_call":"tc-plan","options":[{"id":"y","label":"Yes","kind":"allow_once"}]}"#
        let viaToolRef = #"{"id":"t2","kind":"plan_approval","tool_call":"tc-ref","options":[{"id":"y","label":"Yes","kind":"allow_once"}]}"#
        let d = Self.chat([viaTool, viaToolRef], upserts: [tool, toolRef]) { c in c.requests.readText = { _ in "# Read plan\n" } }
        #expect(d.requests.planState(try Self.request(d, "t1")) == .text("# Tool plan\n\n1. Two\n"))
        let t2 = try Self.request(d, "t2")
        await Self.until { d.requests.planState(t2) != .loading }
        #expect(d.requests.planState(try Self.request(d, "t2")) == .text("# Read plan\n"))
        #expect(d.requests.planState(try Self.request(Self.chat([Self.permission]), "r1")) == .none)
    }

    @Test func planDocumentIsAChatOfOneMessage() throws {
        let c = Self.chat([Self.plan])
        let doc = try #require(c.requests.planDocument(try Self.request(c, "r4")))
        guard case .assistantMessage(let blocks, _, _, _, _)? = doc.timeline.itemsById["plan"]?.kind else {
            Issue.record("the plan is an assistant message"); return
        }
        #expect(!blocks.isEmpty)
        #expect(c.requests.planDocument(try Self.request(c, "r4")) === doc, "one document per request")
    }
}

#if os(macOS)
import AppKit
import DesignSystem
import SwiftUI
import ZeroKitMac

/// Pictures of the Mac's dock and the plan document, light and dark, written to `YAHUI_REQUEST_SHOTS_DIR` when set.
@Suite("Request dock pictures", .serialized)
@MainActor
struct ZeroKitRequestPictureTests {
    static var dir: String? { ProcessInfo.processInfo.environment["YAHUI_REQUEST_SHOTS_DIR"].flatMap { $0.isEmpty ? nil : $0 } }

    /// `image` over the window's ground of `scheme`.
    static func write(_ image: CGImage?, _ name: String, dark: Bool) {
        guard let dir, let image,
              let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(dark ? CGColor(red: 0.12, green: 0.12, blue: 0.13, alpha: 1) : CGColor(red: 0.97, green: 0.97, blue: 0.97, alpha: 1))
        ctx.fill(rect)
        ctx.draw(image, in: rect)
        guard let flat = ctx.makeImage(), let png = ZeroKitRichBlockRasterizer.encodePNG(flat) else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }

    static func dock(_ requests: [String], _ appearance: ColorScheme, _ name: String,
                     prepare: (ZeroKitChatController) -> Void = { _ in }, after: (ZeroKitChatController) async -> Void = { _ in }) async throws {
        let c = ZeroKitRequestFormTests.chat(requests, prepare: prepare)
        await after(c)
        let theme = Theme.system(for: appearance)
        let view = ZeroKitRequestDockView(requests: c.requests, theme: theme, preferences: AppPreferences(storage: MemoryStorage()),
                                          autoFocus: false, onLeave: {})
            .padding(16)
            .frame(width: 640)
            .environment(\.theme, theme)
            .environment(\.colorScheme, theme.appearance.colorScheme)
        // In a window, as the pane hosts it. Drawn by `cacheDisplay`, away from the screen and from an active app, the
        // controls inside the card's glass come out as white plates without their symbols, and a filled or tinted
        // button looks as in a window in the background: their colours in these pictures are not the app's.
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 640, height: 10)
        host.frame.size.height = host.fittingSize.height
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let image = try #require(rep.cgImage)
        #expect(image.height > 100)
        write(image, name, dark: appearance == .dark)
    }

    static let due = ISO8601DateFormatter().string(from: Date().addingTimeInterval(272))

    @Test func dockPictures() async throws {
        let link = #"{"id":"u1","kind":"url","title":"Sign in to the registry","deadline":""# + Self.due + #"","subject":{"url":"https://relay.example.com/device"},"options":[{"id":"o1","label":"Done","kind":"allow_once"},{"id":"o2","label":"Skip","kind":"skip"}]}"#
        let plan = #"{"id":"p1","kind":"plan_approval","title":"Ready to code?","types_text":true,"deadline":""# + Self.due + ##"","default_option":"n","subject":{"plan":{"text":"# Compaction plan\n\n1. List the sealed segments\n2. Merge the small ones\n3. Swap the index\n"}},"options":[{"id":"y","label":"Yes, start","kind":"allow_once"},{"id":"n","label":"Keep planning","kind":"reject_once","takes_text":true}]}"##
        for a in [ColorScheme.light, .dark] {
            let s = a == .light ? "light" : "dark"
            try await Self.dock([link, plan], a, "mac-dock-url-plan-\(s)")
            try await Self.dock([ZeroKitRequestFormTests.questions], a, "mac-dock-questions-\(s)")
            try await Self.dock([ZeroKitRequestFormTests.text, ZeroKitRequestFormTests.permission], a, "mac-dock-question-\(s)")
            try await Self.dock([ZeroKitRequestFormTests.permission.replacingOccurrences(of: #""title":"Run a command""#, with: #""title":"Run a command","requester":{"name":"reviewer"}"#)],
                                a, "mac-dock-not-confirmed-\(s)", after: { c in
                c.requests.confirmWait = 0
                c.requests.send = { _ in ("delivered", nil, nil, "cmd-1") }
                var d = ZeroKitRequestForm.Draft()
                let r = c.requests.pending[0]
                await c.requests.perform(ZeroKitRequestForm.press(r, r.options[0], &d))
                await ZeroKitRequestFormTests.until { !c.requests.busy }
            })
            let byRef = #"{"id":"p2","kind":"plan_approval","title":"Ready to code?","subject":{"plan":{"content":{"id":"doc","version":"1","size":10}}},"options":[{"id":"y","label":"Yes, start","kind":"allow_once"},{"id":"n","label":"Keep planning","kind":"reject_once"}]}"#
            try await Self.dock([byRef], a, "mac-dock-plan-loading-\(s)", prepare: { c in
                c.requests.readText = { _ in try await Task.sleep(for: .seconds(30)); return "" }
            })
            try await Self.dock([byRef], a, "mac-dock-plan-failed-\(s)", prepare: { c in
                c.requests.readText = { _ in throw ChatSendError(code: "busy", message: "") }
            }, after: { c in await ZeroKitRequestFormTests.until { c.requests.planState(c.requests.pending[0]) == .failed } })
        }
    }

    /// A form that counts down to a choice of its question, light and dark; the same read only.
    @Test func countingFormPictures() async throws {
        let form = ZeroKitRequestFormTests.counting().replacingOccurrences(of: "2026-12-01T10:05:00Z", with: Self.due)
        for a in [ColorScheme.light, .dark] {
            let s = a == .light ? "light" : "dark"
            try await Self.dock([form], a, "mac-dock-counting-form-\(s)")
            try await Self.dock([form.replacingOccurrences(of: #""types_text":true,"#, with: #""types_text":true,"unavailable":"answer_in_terminal","#)],
                                a, "mac-dock-counting-form-read-\(s)")
        }
    }

    /// A plan longer than its sheet opens at its start, with no Latest pill.
    @Test func aLongPlanOpensAtItsStart() throws {
        let steps = (1...40).map { "\($0). Step \($0)" }.joined(separator: "\\n")
        let c = ZeroKitRequestFormTests.chat([##"{"id":"r9","kind":"plan_approval","subject":{"plan":{"text":"# Plan\n\n"## + steps
            + #""}},"options":[{"id":"y","label":"Yes","kind":"allow_once"}]}"#])
        let doc = try #require(c.requests.planDocument(try ZeroKitRequestFormTests.request(c, "r9")))
        let canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: CGSize(width: 600, height: 300)))
        canvas.controller = doc
        doc.canvasView = canvas
        canvas.layoutSubtreeIfNeeded()
        _ = try canvas.captureHeadlessSnapshot(scaleOverride: 1.0)
        let snap = try canvas.captureHeadlessSnapshot(scaleOverride: 1.0)
        #expect(doc.scroll.maxOffset > 300)
        #expect(doc.scroll.offset == 0)
        #expect(!snap.scene.hitRegions.contains { $0.id == "latest-pill" }, "a document has no Latest pill")
        doc.canvasView = nil
    }

    @Test func planDocumentPictures() throws {
        let c = ZeroKitRequestFormTests.chat([ZeroKitRequestFormTests.plan.replacingOccurrences(
            of: #"# Plan\n\n1. First step\n2. Second step\n"#,
            with: #"# Compaction plan\n\nThe old segments stay **until the swap**.\n\n1. List the sealed segments of each partition\n2. Merge the small segments into groups\n3. Build the new index\n4. Swap the index and keep the old one for a day\n\n```sh\nkingfish compact --dry-run\n```\n"#)])
        let doc = try #require(c.requests.planDocument(try ZeroKitRequestFormTests.request(c, "r4")))
        for a in [ColorScheme.light, .dark] {
            doc.theme = Theme.system(for: a)
            let canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: CGSize(width: 720, height: 520)))
            canvas.isLightMode = a == .light
            canvas.controller = doc
            doc.canvasView = canvas
            canvas.layoutSubtreeIfNeeded()
            _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
            for t in 0..<60 { _ = doc.step(dt: 1.0 / 60.0, viewportPt: CGSize(width: 720, height: 520), now: 10 + Double(t) / 60) }
            let snap = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
            Self.write(snap.image, "mac-plan-document-\(a == .light ? "light" : "dark")", dark: a == .dark)
            doc.canvasView = nil
        }
    }
}
#endif
