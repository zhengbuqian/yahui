import AppState
import Foundation
import Observation

/// The answer form of a pending request (03.03 §6), the same on the Mac's dock and on the touch dock: the form it
/// takes, what the user chose and typed, the answer that sends, the time left, and what a key does. Pure rules;
/// `ZeroKitRequests` keeps each request's state and sends.
public enum ZeroKitRequestForm {
    public typealias Request = ZeroKitChatTimeline.PendingRequest
    public typealias Option = ZeroKitChatTimeline.PendingRequestOption
    public typealias Question = ZeroKitChatTimeline.PendingRequestQuestion

    /// How a request is answered here.
    public enum Mode: Equatable, Sendable {
        /// Not from here (view only, or only in the terminal): its questions to read, the reason, and whether
        /// the terminal helps.
        case read(reason: String, terminal: Bool)
        /// Every question at once (`answer_by: questions`), one submit option.
        case questions
        /// One question: a choice, then Submit.
        case question
        /// The source's options as buttons.
        case options
    }

    /// The user's part of one request's form. It outlives the card drawn again and a sheet put away.
    public struct Draft: Equatable, Sendable {
        /// One question: the chosen option.
        public var choice: String?
        /// The text typed for an option that takes text, by option id.
        public var texts: [String: String] = [:]
        /// A card of buttons: the option that takes text whose entry is open (its press sends the text).
        public var typing: String?
        /// Questions answered together, by question id: the chosen ids, the typed answer, and whether the typed
        /// answer is the answer of a question of one choice.
        public var chosen: [String: [String]] = [:]
        public var other: [String: String] = [:]
        public var otherOn: [String: Bool] = [:]
        /// The option a number key marked on a card of buttons (Return presses it).
        public var keyed: String?
        /// Questions answered together: the question the keys answer (nil: the first without an answer).
        public var keyedQuestion: String?

        public init() {}
    }

    /// One `request.answer`: the option, its text, and one entry per question (03.03 §9).
    public struct Answer: Equatable, Sendable {
        public let requestId: String
        public let optionId: String
        public var text: String?
        public var answers: [QuestionAnswerValue]

        public init(requestId: String, optionId: String, text: String? = nil, answers: [QuestionAnswerValue] = []) {
            self.requestId = requestId; self.optionId = optionId; self.text = text; self.answers = answers
        }
    }

    /// What a press or a key does.
    public enum Intent: Equatable, Sendable {
        case send(Answer)
        /// Answered only in the terminal: it opens, nothing is sent.
        case terminal
        /// The form changed (a choice, an entry opened); nothing is sent.
        case none
    }

    /// The keys a card answers to: a number chooses the option or choice of that number, Return confirms,
    /// Esc leaves the card for the message box.
    public enum Key: Equatable, Sendable { case number(Int), confirm, escape }

    public static func mode(_ r: Request, capabilities: ZeroKitChatTimeline.CapabilitiesState, agentName: String) -> Mode {
        if let why = readReason(r, capabilities: capabilities, agentName: agentName) {
            return .read(reason: why.text, terminal: why.terminal)
        }
        if r.answerBy == "questions" && !r.questions.isEmpty { return .questions }
        if r.kind == "question" && r.questions.count == 1 { return .question }
        return .options
    }

    /// Why `r` is not answered here, in one sentence, and whether the terminal answers it (its line offers Open
    /// Terminal); nil: it is answered here. The request's own reason comes first (`unavailable`; one answered only
    /// in the terminal says why by its `unavailable_detail`), then `request.answer`'s. A code without words of its
    /// own gets a general sentence, never the code.
    public static func readReason(_ r: Request, capabilities c: ZeroKitChatTimeline.CapabilitiesState,
                                  agentName: String) -> (text: String, terminal: Bool)? {
        let code: String
        if let u = r.unavailable, !u.isEmpty {
            if u == "answer_in_terminal" { return (inTerminal(r.unavailableDetail, agentName: agentName), true) }
            code = u
        } else if c.canAnswerRequest {
            return nil
        } else if let u = c.unavailable["request.answer"], !u.isEmpty {
            code = u
        } else {
            return ("\(agentName) can't be answered from here: answer in the terminal", true)
        }
        let words = ZeroKitCommandCatalog.reasonDescription(code, agentName: agentName, fallback: "").text
        // Neither the card nor the terminal answers on a device that only views, or that cannot reach the machine.
        return (words.isEmpty ? generalInTerminal : words, code != "view_only" && code != "unreachable")
    }

    /// The sentence of a request answered in the terminal whose reason has no words of its own.
    static let generalInTerminal = "Answer this in the terminal"

    /// Why a request is answered only in the terminal (`unavailable_detail`, every code the source sets), in the
    /// user's terms.
    public static func inTerminal(_ detail: String?, agentName: String) -> String {
        let words: String? = switch detail {
        case "multiple_questions": "Answer in the terminal: {agent} asks these one at a time there"
        case "multi_select": "Answer in the terminal: Yahui can't pick several choices in this dialog"
        case "selection_unreadable": "Answer in the terminal: Yahui can't see which choice is selected there"
        case "unknown_dialog": "Answer in the terminal: Yahui doesn't know this dialog"
        case "no_options": "Answer in the terminal: this asks for a typed answer, which Yahui doesn't type"
        case "open_key_unknown": "Answer in the terminal: Yahui doesn't know the key that opens this question"
        case "menu_open": "Answer in the terminal: a menu is open over {agent}'s input box"
        case "question_not_in_record": "Answer in the terminal: {agent} hasn't recorded this question yet"
        case "draft_in_input": "Answer in the terminal: {agent}'s input box has text you haven't sent"
        case "input_unreadable": "Answer in the terminal: Yahui can't tell whether {agent}'s input box is empty"
        default: nil
        }
        return (words ?? generalInTerminal).replacingOccurrences(of: "{agent}", with: agentName)
    }

    /// Why the agent no longer holds `r` (`lapsed`), in one sentence above its questions; nil: it holds it. A code
    /// without words of its own gets a general sentence, never the code.
    public static func lapse(_ r: Request, agentName: String) -> String? {
        guard let code = r.lapsed else { return nil }
        let what = r.questions.count > 1 ? "these questions" : "this question"
        let words = switch code {
        case "turn_ended": "{agent} dropped \(what) when its turn ended."
        default: "{agent} no longer holds \(what)."
        }
        return words.replacingOccurrences(of: "{agent}", with: agentName) + " An answer is sent as a message."
    }

    /// The options that put the card away (`kind: dismiss`): nothing reaches the agent.
    public static func dismissOptions(_ r: Request) -> [Option] { r.options.filter { $0.kind == "dismiss" } }

    /// Touch: the whole form wants a sheet (several questions, or more choices than the dock shows); the dock
    /// draws what it asks and the button that opens it.
    public static func wantsSheet(_ r: Request, _ mode: Mode) -> Bool {
        switch mode {
        case .questions: r.questions.count > 1 || r.questions.contains { $0.options.count > 4 }
        case .question: choices(r).count > 4
        case .options, .read: false
        }
    }

    /// Where a card draws its answer on its way: in place of the option button pressed, or of Submit (on a card
    /// of buttons, the Send of an open entry) when the form sent it.
    public enum Sender: Equatable, Sendable { case option(String), submit }

    public static func sender(_ r: Request, _ mode: Mode, _ d: Draft, optionId: String) -> Sender {
        switch mode {
        case .options: d.typing == optionId ? .submit : .option(optionId)
        case .question, .questions: foot(r, mode).contains { $0.id == optionId } ? .option(optionId) : .submit
        case .read: .submit
        }
    }

    /// The kicker: what kind of thing the agent waits on.
    public static func kicker(_ r: Request, agentName: String) -> String {
        switch r.kind {
        case "permission": "Needs permission"
        // The agent no longer asks a question it dropped (`lapsed`).
        case "question": r.lapsed != nil ? "\(agentName) asked" : "\(agentName) is asking"
        case "plan_approval": "Plan approval"
        case "mode_exit": "Mode change"
        case "form": "Needs input"
        case "url": "Open a link"
        default: r.kind.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    /// The kicker's line: the kicker, the title when there is one, and the sub-agent that asks.
    public static func heading(_ r: Request, agentName: String) -> String {
        let k = kicker(r, agentName: agentName)
        return [k, r.title.isEmpty || r.title == k ? nil : r.title, r.requester.map { "from \($0)" }].compactMap { $0 }.joined(separator: " · ")
    }

    /// How loud an option's button is: one primary per card (its first affirmative option), the other affirmative
    /// ones quiet and tinted, a refusal in the danger tint (never louder than the primary), the rest plain.
    public enum Tone: Equatable, Sendable { case primary, secondary, deny, plain }

    public static func affirmative(_ o: Option) -> Bool { o.kind?.contains("allow") == true && !o.inTerminal }

    public static func tone(_ r: Request, _ o: Option) -> Tone {
        if affirmative(o) { return r.options.first(where: affirmative)?.id == o.id ? .primary : .secondary }
        if (o.kind?.hasPrefix("reject") == true || o.kind?.hasPrefix("decline") == true) && r.kind != "question" { return .deny }
        return .plain
    }

    /// What the form says about its answer: on its way, sent and waiting for the agent's record to take the
    /// request away, sent but the request still open after `confirmWait`, or refused (with the reason).
    public enum Status: Equatable, Sendable {
        case answering(String), waiting(String), notConfirmed(String), refused(String)
        public var text: String {
            switch self { case .answering(let t), .waiting(let t), .notConfirmed(let t), .refused(let t): t }
        }
        /// Drawn with a spinner: the answer is still on its way.
        public var inFlight: Bool {
            switch self { case .answering, .waiting: true; case .notConfirmed, .refused: false }
        }
    }

    /// How long a delivered answer waits for its request to leave before it says "not confirmed".
    public static let confirmWait: TimeInterval = 4

    /// A plan to read: none, its Markdown, being read, or a read that failed (Retry reads it again).
    public enum PlanState: Equatable, Sendable { case none, text(String), loading, failed }

    /// Chosen only in the terminal (`in_terminal`), or text the source cannot type (`takes_text` without
    /// `types_text`): a press opens the terminal and answers nothing.
    public static func opensTerminal(_ r: Request, _ o: Option) -> Bool { o.inTerminal || (o.takesText && !r.typesText) }

    /// The text of an option that takes text is typed here.
    public static func typedHere(_ r: Request, _ o: Option) -> Bool { o.takesText && r.typesText && !o.inTerminal }

    /// One question: the request's options the question lists (its choices, chosen then submitted).
    public static func choices(_ r: Request) -> [Option] {
        guard let q = r.questions.first, r.questions.count == 1 else { return [] }
        let ids = Set(q.options.map(\.id))
        return r.options.filter { ids.contains($0.id) }
    }

    /// The buttons beside Submit (a question's Cancel, a form's decline), or every option of a card of buttons.
    public static func foot(_ r: Request, _ mode: Mode) -> [Option] {
        switch mode {
        case .questions: let sub = submitOption(r); return r.options.filter { $0.id != sub?.id }
        case .question: let ids = Set(choices(r).map(\.id)); return r.options.filter { !ids.contains($0.id) }
        case .options, .read: return r.options
        }
    }

    /// Questions answered together: the option the answers are sent with.
    public static func submitOption(_ r: Request) -> Option? { r.options.first { $0.kind == "submit" } ?? r.options.first }

    private static func blank(_ s: String?) -> Bool { (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// A question's typed answer is drawn as an entry (the source types it).
    public static func typesAnswer(_ r: Request, _ q: Question) -> Bool { r.typesText && q.allowsText }

    /// The typed answer counts: on a question of several choices while it holds text, on one of one choice once
    /// chosen (its mark, or typing into it).
    public static func otherOn(_ r: Request, _ q: Question, _ d: Draft) -> Bool {
        guard typesAnswer(r, q) else { return false }
        return q.multiSelect ? !blank(d.other[q.id]) : (d.otherOn[q.id] ?? false)
    }

    /// The choices of question `q` that count.
    public static func chosen(_ r: Request, _ q: Question, _ d: Draft) -> [String] {
        let valid = (d.chosen[q.id] ?? []).filter { id in q.options.contains { $0.id == id } }
        if q.multiSelect { return valid }
        return otherOn(r, q, d) ? [] : Array(valid.prefix(1))
    }

    /// Question `q`'s entry of the answer, nil while it has none.
    public static func answer(_ r: Request, _ q: Question, _ d: Draft) -> QuestionAnswerValue? {
        let ids = chosen(r, q, d)
        let text = otherOn(r, q, d) && !blank(d.other[q.id]) ? d.other[q.id] : nil
        guard !ids.isEmpty || text != nil else { return nil }
        return QuestionAnswerValue(questionId: q.id, optionIds: ids, text: text)
    }

    /// The answers can be sent: every question has one; on a request the agent dropped (`lapsed`), any one does (the
    /// source sends the answered questions as one message and leaves the others out).
    public static func isComplete(_ r: Request, _ d: Draft) -> Bool {
        let answered = r.questions.filter { answer(r, $0, d) != nil }.count
        return answered > 0 && (r.lapsed != nil || answered == r.questions.count)
    }

    /// Why Submit is off on a form of questions answered together.
    public static func incompleteTip(_ r: Request) -> String { r.lapsed != nil ? "Answer a question" : "Answer every question" }

    /// Choice `id` of question `q` pressed: ticked or unticked on a question of several choices, else the answer.
    public static func toggle(_ q: Question, _ id: String, _ d: inout Draft) {
        var cur = d.chosen[q.id] ?? []
        if q.multiSelect {
            if let i = cur.firstIndex(of: id) { cur.remove(at: i) } else { cur.append(id) }
        } else {
            cur = [id]
            d.otherOn[q.id] = false
        }
        d.chosen[q.id] = cur
    }

    /// Text typed into question `q`'s entry: on a question of one choice, typing makes it the answer.
    public static func setOther(_ q: Question, _ text: String, _ d: inout Draft) {
        d.other[q.id] = text
        if !q.multiSelect && !blank(text) { d.otherOn[q.id] = true }
    }

    /// The typed answer chosen (its mark or its row pressed, its field taking the keyboard) on a question of one
    /// choice.
    public static func chooseOther(_ q: Question, _ d: inout Draft) {
        guard !q.multiSelect else { return }
        d.otherOn[q.id] = true
    }

    /// Option `o` pressed (a button: on a card of buttons, or beside Submit). One that takes text typed here opens
    /// its entry first; pressed again with text, it sends the text.
    public static func press(_ r: Request, _ o: Option, _ d: inout Draft) -> Intent {
        if opensTerminal(r, o) { return .terminal }
        if typedHere(r, o) {
            if d.typing == o.id, !blank(d.texts[o.id]) { return .send(Answer(requestId: r.id, optionId: o.id, text: d.texts[o.id])) }
            d.typing = o.id
            return .none
        }
        return .send(Answer(requestId: r.id, optionId: o.id))
    }

    /// Submit (or Return): the answer the form holds, if it is whole.
    public static func submit(_ r: Request, _ mode: Mode, _ d: inout Draft) -> Intent {
        switch mode {
        case .read: return .none
        case .questions:
            guard isComplete(r, d), let sub = submitOption(r) else { return .none }
            return .send(Answer(requestId: r.id, optionId: sub.id, answers: r.questions.compactMap { answer(r, $0, d) }))
        case .question:
            guard let c = choices(r).first(where: { $0.id == d.choice }) else { return .none }
            if opensTerminal(r, c) { return .terminal }
            if typedHere(r, c) {
                guard !blank(d.texts[c.id]) else { return .none }
                return .send(Answer(requestId: r.id, optionId: c.id, text: d.texts[c.id]))
            }
            return .send(Answer(requestId: r.id, optionId: c.id))
        case .options:
            if let t = d.typing, let o = r.options.first(where: { $0.id == t }) { return press(r, o, &d) }
            if let k = d.keyed, let o = r.options.first(where: { $0.id == k }) { return press(r, o, &d) }
            return .none
        }
    }

    /// Submit can be pressed.
    public static func canSubmit(_ r: Request, _ mode: Mode, _ d: Draft) -> Bool {
        var copy = d
        if case .none = submit(r, mode, &copy) { return false }
        return true
    }

    /// The question the keys answer on a card of questions: the one they last moved to, else the first without
    /// an answer, else the last.
    public static func keyedQuestion(_ r: Request, _ d: Draft) -> Question? {
        if let id = d.keyedQuestion, let q = r.questions.first(where: { $0.id == id }) { return q }
        return r.questions.first { answer(r, $0, d) == nil } ?? r.questions.last
    }

    private static func nextUnanswered(after q: Question, _ r: Request, _ d: Draft) -> String? {
        guard let i = r.questions.firstIndex(where: { $0.id == q.id }) else { return nil }
        return (r.questions[(i + 1)...] + r.questions[..<i]).first { answer(r, $0, d) == nil }?.id
    }

    /// Key `k` on the card of `r`: nil when the card does not take it (Esc: the view moves the keyboard to the
    /// message box). A number chooses (a question's choice, the keyed question's on a card of questions) or marks
    /// an option of a card of buttons; Return sends what a click on Submit, or on the marked option, sends.
    public static func key(_ k: Key, _ r: Request, _ mode: Mode, _ d: inout Draft) -> Intent? {
        switch (k, mode) {
        case (.escape, _), (_, .read): return nil
        case (.number(let n), .question):
            let cs = choices(r)
            guard n >= 1, n <= cs.count else { return nil }
            d.choice = cs[n - 1].id
            return Intent.none
        case (.number(let n), .options):
            guard n >= 1, n <= r.options.count else { return nil }
            d.keyed = r.options[n - 1].id
            return Intent.none
        case (.number(let n), .questions):
            guard let q = keyedQuestion(r, d), n >= 1, n <= q.options.count else { return nil }
            toggle(q, q.options[n - 1].id, &d)
            // One choice answers the question and goes on; one of several stays for more.
            d.keyedQuestion = q.multiSelect ? q.id : nextUnanswered(after: q, r, d) ?? q.id
            return Intent.none
        case (.confirm, .questions):
            if isComplete(r, d) { return submit(r, mode, &d) }
            if let q = keyedQuestion(r, d) { d.keyedQuestion = nextUnanswered(after: q, r, d) }
            return Intent.none
        case (.confirm, _):
            return submit(r, mode, &d)
        }
    }

    /// The time left until `deadline`: m:ss, h:mm:ss from an hour; 0:00 once it has passed.
    public static func countdown(until deadline: Date, now: Date) -> String {
        let s = max(0, Int(deadline.timeIntervalSince(now).rounded(.down)))
        let ss = String(format: "%02d", s % 60)
        return s < 3600 ? "\(s / 60):\(ss)" : "\(s / 3600):\(String(format: "%02d", (s / 60) % 60)):\(ss)"
    }

    /// The deadline's tooltip: the time it falls due, and the option chosen then.
    public static func deadlineTip(_ r: Request) -> String? {
        guard let at = r.deadline else { return nil }
        let t = at.formatted(date: .omitted, time: .shortened)
        let all = r.options.map { ($0.id, $0.label) } + r.questions.flatMap { $0.options.map { ($0.id, $0.label) } }
        if let id = r.defaultOption, let o = all.first(where: { $0.0 == id }) { return "\(o.1) at \(t) unless you answer" }
        return "Until \(t)"
    }

    /// The option the source takes by itself at the deadline, where the card draws it as a control: one of the
    /// request's options (`question` nil), or a choice of a question of a form answered whole (`question` names the
    /// first that lists it). The countdown is drawn on it; nil: in the kicker. A card read only draws no control.
    public struct DeadlineOption: Equatable, Sendable {
        public let question: String?
        public let option: String
    }

    public static func deadlineOption(_ r: Request, _ mode: Mode) -> DeadlineOption? {
        guard r.deadline != nil, let id = r.defaultOption else { return nil }
        switch mode {
        case .read: return nil
        case .options, .question:
            return r.options.contains { $0.id == id } ? DeadlineOption(question: nil, option: id) : nil
        case .questions:
            if r.options.contains(where: { $0.id == id }) { return DeadlineOption(question: nil, option: id) }
            return r.questions.first { $0.options.contains { $0.id == id } }.map { DeadlineOption(question: $0.id, option: id) }
        }
    }

    /// The kicker counts down: the request has a deadline and no control of the card carries it (`optionsDrawn`:
    /// the card draws its options and choices; the touch dock's summary of a form in a sheet does not).
    public static func kickerCounts(_ r: Request, _ mode: Mode, optionsDrawn: Bool) -> Bool {
        r.deadline != nil && (!optionsDrawn || deadlineOption(r, mode) == nil)
    }

    /// Steps of a plan: its numbered lines.
    public static func planSteps(_ text: String) -> Int {
        text.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
            let t = line.drop { $0 == " " || $0 == "\t" }
            guard let dot = t.firstIndex(of: "."), dot > t.startIndex else { return false }
            return t[t.startIndex..<dot].allSatisfy(\.isNumber) && t[t.index(after: dot)...].first == " "
        }.count
    }
}

/// A chat's pending requests and their forms: what the dock draws, the user's choices and text per request (kept
/// until the request leaves the live state), the answer on its way and the reason of a refused one.
@MainActor @Observable public final class ZeroKitRequests {
    public typealias Form = ZeroKitRequestForm

    /// The requests as the live state carries them.
    public private(set) var live: [Form.Request] = []
    /// The requests the dock draws: the live state's, but for the one whose answer from here is on its way, drawn
    /// as it was at the click whatever the live state carries under its id meanwhile (fewer questions as the agent
    /// takes them, other options): its card changes once, when it leaves or its form comes back (03.03 §6).
    public var pending: [Form.Request] {
        guard let f = inflight, !f.late, let held = f.request else { return live }
        return live.map { $0.id == held.id ? held : $0 }
    }
    public private(set) var capabilities = ZeroKitChatTimeline.CapabilitiesState()
    public private(set) var agentName = "The agent"
    public private(set) var drafts: [String: Form.Draft] = [:]
    /// The message box's state, as the conversation gives it.
    public private(set) var box = ComposerState(mode: "send")

    /// The answer on its way: sent (`delivered`), it waits until its request leaves; still there after
    /// `confirmWait`, it is `late` and the form can be answered again. Until then its card keeps what it was at the
    /// click (03.03 §6): the request, its form, the control that sent it (where the answer on its way is drawn), and
    /// the message box's line.
    public struct Inflight: Equatable, Sendable {
        public let requestId: String
        /// The request as it was at the click.
        public let request: Form.Request?
        public let optionId: String
        public let label: String
        public let mode: Form.Mode
        public let sender: Form.Sender
        public let box: ComposerState
        /// The answer's command, once its receipt names it.
        public var commandId: String?
        public var delivered = false
        public var late = false
    }
    public private(set) var inflight: Inflight?
    /// The last answer sent from here whose receipt named its command: while `gate_command` names it, the gate is
    /// this answer's (also once it is no longer on its way, and for a request that left and is read again).
    private struct Answered: Equatable { let requestId: String; let commandId: String }
    private var answered: Answered?
    /// The Mac: the request whose card holds the keyboard (its keys), as the dock last set it.
    @ObservationIgnored public var keyboardCard: String?
    /// The forms wait for the answer on its way.
    public var busy: Bool { inflight.map { !$0.late } ?? false }
    @ObservationIgnored public var confirmWait: TimeInterval = Form.confirmWait
    /// A refused answer's reason, by request: the form stays as it was.
    public private(set) var refusals: [String: String] = [:]
    /// Touch: the dock folded to one line (the conversation shows; nothing chosen or typed is lost).
    public var collapsed = false
    /// Touch: the request whose whole form is open in a sheet.
    public var sheet: String?

    /// Sends an answer; the receipt, the reason and the message of a refusal, and the answer's command.
    @ObservationIgnored public var send: ((Form.Answer) async -> (receipt: String, reason: String?, message: String?, commandId: String?))?
    @ObservationIgnored public var onTerminal: (() -> Void)?
    @ObservationIgnored public var onOpenURL: ((String) -> Void)?
    @ObservationIgnored private var planDocs: [String: ZeroKitChatController] = [:]
    /// Each request's plan: its own, else the plan of the tool call it is about.
    public private(set) var plans: [String: ZeroKitChatTimeline.PlanBody] = [:]
    /// Plans read by reference, by request: the reference read and how far the read is.
    private struct PlanRead { let ref: ZeroKitChatTimeline.ContentRef; var text: String?; var failed = false }
    private var planReads: [String: PlanRead] = [:]
    /// Reads a body by reference whole, as text.
    @ObservationIgnored public var readText: ((ZeroKitChatTimeline.ContentRef) async throws -> String)?

    public init() {}

    /// The conversation's header changed: its requests, capabilities and agent (and `box`, the message box's
    /// state). A request that left takes its form along, but for the one whose answer is on its way or holds the
    /// gate (read again with the same id, its card is as it was). `toolPlan`: the plan of a tool call, when the
    /// conversation holds it.
    public func update(_ header: ZeroKitChatTimeline.HeaderState, box: ComposerState? = nil,
                       toolPlan: (String) -> ZeroKitChatTimeline.PlanBody? = { _ in nil }) {
        if live != header.requests { live = header.requests }
        if capabilities != header.capabilities { capabilities = header.capabilities }
        if let box, self.box != box { self.box = box }
        let name = (header.agentName ?? "").isEmpty ? "The agent" : header.agentName!
        if agentName != name { agentName = name }
        let ids = Set(live.map(\.id))
        if let a = answered, !ids.contains(a.requestId), capabilities.gateCommand != a.commandId { answered = nil }
        let kept = ids.union([inflight?.requestId, answered?.requestId].compactMap { $0 })
        if drafts.keys.contains(where: { !kept.contains($0) }) { drafts = drafts.filter { kept.contains($0.key) } }
        if refusals.keys.contains(where: { !ids.contains($0) }) { refusals = refusals.filter { ids.contains($0.key) } }
        planDocs = planDocs.filter { ids.contains($0.key) }
        if let s = sheet, !ids.contains(s) { sheet = nil }
        if let k = keyboardCard, !ids.contains(k) { keyboardCard = nil }
        // Answered: the request left. An answer not sent yet stays on its way until its receipt.
        if let f = inflight, f.delivered, !ids.contains(f.requestId) { inflight = nil }
        if live.isEmpty && collapsed { collapsed = false }
        var found: [String: ZeroKitChatTimeline.PlanBody] = [:]
        for r in live where r.kind == "plan_approval" || r.kind == "mode_exit" {
            if let p = r.plan ?? r.toolCallId.flatMap(toolPlan) { found[r.id] = p }
        }
        if plans != found { plans = found }
        if planReads.keys.contains(where: { found[$0]?.content != planReads[$0]?.ref }) {
            planReads = planReads.filter { found[$0.key]?.content == $0.value.ref }
        }
        for (id, p) in found where p.text == nil && planReads[id] == nil {
            if let ref = p.content { readPlan(id, ref) }
        }
    }

    /// The plan of `r` to read: carried as text, else read by its reference (Loading only while the read is in
    /// flight; failed, Retry).
    public func planState(_ r: Form.Request) -> Form.PlanState {
        guard let p = plans[r.id] else { return .none }
        if let t = p.text { return .text(t) }
        guard let read = planReads[r.id] else { return p.content == nil ? .none : .loading }
        if let t = read.text { return .text(t) }
        return read.failed ? .failed : .loading
    }

    public func planText(_ r: Form.Request) -> String? {
        if case .text(let t) = planState(r) { return t }
        return nil
    }

    public func retryPlan(_ r: Form.Request) {
        guard let read = planReads[r.id], read.failed else { return }
        readPlan(r.id, read.ref)
    }

    private func readPlan(_ id: String, _ ref: ZeroKitChatTimeline.ContentRef) {
        planReads[id] = PlanRead(ref: ref)
        guard let readText else { planReads[id]?.failed = true; return }
        Task { @MainActor [weak self] in
            let text = try? await readText(ref)
            guard let self, self.planReads[id]?.ref == ref else { return }
            if let text { self.planReads[id]?.text = text } else { self.planReads[id]?.failed = true }
        }
    }

    /// What the form of `r` says about its answer.
    public func status(_ r: Form.Request) -> Form.Status? {
        if let f = inflight, f.requestId == r.id {
            if f.late { return .notConfirmed("\(f.label) · sent, not confirmed: the request is still open") }
            return f.delivered ? .waiting("\(f.label) · sent, waiting for \(agentName)…") : .answering("Answering · \(f.label)…")
        }
        return refusals[r.id].map(Form.Status.refused)
    }

    /// The form of `r`. From the click until its card leaves, the one it had at the click; a refusal or a late
    /// answer gives it back to the request and the capabilities. The gate this client's own answer holds is never a
    /// reason to draw the card read-only.
    public func mode(_ r: Form.Request) -> Form.Mode {
        if let f = inflight, f.requestId == r.id, !f.late { return f.mode }
        var caps = capabilities
        if ownGate(r) { caps.available.insert("request.answer") }
        return Form.mode(r, capabilities: caps, agentName: agentName)
    }

    /// The terminal's write gate is held for this client's answer to `r`: `request.answer` unavailable for
    /// `input_busy` or `outcome_unknown` while `gate_command` is that answer's command, or, while the answer is on
    /// its way, a command whose id is not known here yet, or none (03.03 §7.3).
    public func ownGate(_ r: Form.Request) -> Bool {
        guard let why = capabilities.unavailable["request.answer"], why == "input_busy" || why == "outcome_unknown" else { return false }
        let g = capabilities.gateCommand
        if let f = inflight, f.requestId == r.id, !f.delivered, g == nil || f.commandId == nil || f.commandId == g { return true }
        if let a = answered, a.requestId == r.id, a.commandId == g { return true }
        return false
    }

    /// Where the card of `r` draws its answer on its way (in place of the control that sent it); nil: none.
    public func sending(_ r: Form.Request) -> Form.Sender? {
        guard let f = inflight, f.requestId == r.id, !f.late else { return nil }
        return f.sender
    }

    /// The message box's state as the line above the box draws it: while this client's answer is on its way and its
    /// card is up, the one it had at the click (the gate that answer holds neither brings a line nor takes one away).
    public func line(_ box: ComposerState) -> ComposerState {
        guard let f = inflight, !f.late, pending.contains(where: { $0.id == f.requestId }) else { return box }
        return f.box
    }

    public func draft(_ id: String) -> Form.Draft { drafts[id] ?? Form.Draft() }
    public func edit(_ id: String, _ change: (inout Form.Draft) -> Void) {
        var d = draft(id)
        change(&d)
        if drafts[id] != d { drafts[id] = d }
    }

    public func press(_ r: Form.Request, _ o: Form.Option) {
        var d = draft(r.id)
        let i = Form.press(r, o, &d)
        drafts[r.id] = d
        run(i)
    }

    public func submit(_ r: Form.Request) {
        var d = draft(r.id)
        let i = Form.submit(r, mode(r), &d)
        drafts[r.id] = d
        run(i)
    }

    /// A key on the card of `r`; false: not taken.
    @discardableResult public func key(_ k: Form.Key, _ r: Form.Request) -> Bool {
        var d = draft(r.id)
        guard let i = Form.key(k, r, mode(r), &d) else { return false }
        drafts[r.id] = d
        run(i)
        return true
    }

    public func openURL(_ url: String) { onOpenURL?(url) }

    public func run(_ i: Form.Intent) { Task { await perform(i) } }

    public func perform(_ i: Form.Intent) async {
        switch i {
        case .none: return
        case .terminal: onTerminal?()
        case .send(let a):
            guard !busy, let send else { return }
            let req = pending.first { $0.id == a.requestId }
            let label = req?.options.first { $0.id == a.optionId }?.label ?? a.optionId
            let form = req.map { self.mode($0) } ?? .options
            let sender = req.map { Form.sender($0, form, draft($0.id), optionId: a.optionId) } ?? .submit
            inflight = Inflight(requestId: a.requestId, request: req, optionId: a.optionId, label: label, mode: form,
                                sender: sender, box: line(box))
            refusals[a.requestId] = nil
            let r = await send(a)
            guard inflight?.requestId == a.requestId else { return }
            // Its keys may have been pressed: the gate it holds is this answer's while `gate_command` names it.
            if let id = r.commandId, r.receipt != "refused" { answered = Answered(requestId: a.requestId, commandId: id) }
            switch r.receipt {
            case "delivered", "pending":
                if let req {
                    // A typed answer whose secrecy cannot be read is not kept once it went (03.03 §6, `secret_unknown`).
                    edit(req.id) { d in for q in req.questions where q.secretUnknown { d.other[q.id] = nil } }
                }
                guard live.contains(where: { $0.id == a.requestId }) else { inflight = nil; return }
                inflight?.commandId = r.commandId
                inflight?.delivered = true
                let wait = confirmWait
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(wait))
                    guard let self, self.inflight?.requestId == a.requestId, self.inflight?.delivered == true else { return }
                    self.inflight?.late = true
                }
            default:
                inflight = nil
                let reason = r.receipt == "unknown" ? "outcome_unknown" : r.reason
                refusals[a.requestId] = ZeroKitCommandCatalog.reasonDescription(reason, agentName: agentName, fallback: r.message).text
            }
        }
    }

    /// The plan of `r` as a document of its own, drawn by the chat's Markdown drawing: a chat of one message.
    public func planDocument(_ r: Form.Request) -> ZeroKitChatController? {
        guard let text = planText(r) else { return nil }
        if let c = planDocs[r.id] { return c }
        let c = ZeroKitChatController(machineId: "plan", paneId: "plan:\(r.id)", model: nil)
        c.showsRequestsInNativeDock = true
        let item: [String: Any] = ["id": "plan", "position": "1", "revision": "1", "kind": "assistant_message", "phase": "answer",
                                   "blocks": [["type": "text", "body": ["text": text]]]]
        if let data = try? JSONSerialization.data(withJSONObject: item) {
            c.applyPush(.apply(headerJSON: #"{"info":{"title":"Plan"}}"#, upserts: [String(decoding: data, as: UTF8.self)], removed: []))
        }
        // A document opens at its start, not at its end as a conversation does.
        c.isDocument = true
        c.isAutoFollow = false
        planDocs[r.id] = c
        return c
    }
}
