import AppState
import DesignSystem
import SwiftUI

/// Sizes of a request's form: under a pointer (the Mac's dock), or under a finger (rows and buttons of 44 pt).
struct ZeroKitRequestMetrics {
    let touch: Bool
    var row: CGFloat { touch ? 44 : 0 }
    var body: Font { touch ? .body : .callout }
    var small: Font { touch ? .subheadline : .caption }
    var tiny: Font { touch ? .footnote : .caption2 }
    var control: ControlSize { touch ? .large : .small }
    var gap: CGFloat { touch ? 10 : 8 }
}

/// A request's kicker: the dot (quiet when the agent does not wait), what it waits on, the title, the time left
/// (when no option drawn on the card carries it) and "1 of 2".
struct ZeroKitRequestKicker: View {
    let request: ZeroKitRequestForm.Request
    let mode: ZeroKitRequestForm.Mode
    /// The card draws the request's options and choices under the kicker (not a summary of them).
    var optionsDrawn = true
    let agentName: String
    let index: Int
    let total: Int
    let theme: Theme
    let metrics: ZeroKitRequestMetrics

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(request.blocking ? theme.color(.link) : theme.color(.secondary))
                .frame(width: 7, height: 7)
            ZeroKitRequestHeading(request: request, agentName: agentName, theme: theme, font: metrics.small)
            Spacer(minLength: 4)
            if let at = request.deadline, ZeroKitRequestForm.kickerCounts(request, mode, optionsDrawn: optionsDrawn) {
                ZeroKitRequestCountdown(deadline: at, tip: ZeroKitRequestForm.deadlineTip(request), theme: theme, font: metrics.tiny)
            }
            if total > 1 {
                Text("\(index + 1) of \(total)")
                    .font(metrics.tiny.monospacedDigit())
                    .foregroundStyle(theme.color(.secondary))
            }
        }
    }
}

/// What a request waits on, its title and the sub-agent that asks, in one line: where the line is too narrow the
/// title goes first (the subject under it says the same), then who asks; never a word cut short.
struct ZeroKitRequestHeading: View {
    let request: ZeroKitRequestForm.Request
    let agentName: String
    let theme: Theme
    let font: Font

    var body: some View {
        let kicker = ZeroKitRequestForm.kicker(request, agentName: agentName)
        let title = request.title.isEmpty || request.title == kicker ? nil : request.title
        ViewThatFits(in: .horizontal) {
            line(kicker, title: title, who: request.requester)
            if title != nil, request.requester != nil { line(kicker, title: nil, who: request.requester) }
            line(kicker, title: nil, who: nil)
        }
    }

    private func line(_ kicker: String, title: String?, who: String?) -> some View {
        HStack(spacing: 6) {
            Text(kicker).font(font.weight(.semibold)).foregroundStyle(theme.color(.text)).lineLimit(1)
            if let title { Text("· \(title)").font(font).foregroundStyle(theme.color(.secondary)).lineLimit(1) }
            if let who {
                Text("· from \(who)").font(font).foregroundStyle(theme.color(.secondary)).lineLimit(1)
                    .accessibilityIdentifier("request.requester")
            }
        }
    }
}

/// The time left until a request's deadline, counting down each second.
struct ZeroKitRequestCountdown: View {
    let deadline: Date
    let tip: String?
    let theme: Theme
    let font: Font

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            HStack(spacing: 3) {
                Image(systemName: "clock")
                Text(ZeroKitRequestForm.countdown(until: deadline, now: ctx.date)).monospacedDigit()
            }
            .font(font)
            .foregroundStyle(theme.color(.secondary))
        }
        .help(tip ?? "")
        .accessibilityLabel(tip ?? "")
        .accessibilityIdentifier("request.deadline")
    }
}

/// What a request is about: its command, paths or address (an address opens), its text, its diff, and its plan
/// (a press on "Read full plan" opens the document).
struct ZeroKitRequestSubject: View {
    let request: ZeroKitRequestForm.Request
    let requests: ZeroKitRequests
    let theme: Theme
    let metrics: ZeroKitRequestMetrics
    /// Lines of the request's text before it is cut (the touch dock); nil: all.
    var messageLines: Int?
    let onOpenPlan: (() -> Void)?
    @State private var showDiff = false

    /// The subject has something to show (`plan`: its plan row is drawn); a card leaves its place out otherwise, so
    /// no empty band stands above the form (a question's own text is in its form).
    static func shows(_ r: ZeroKitRequestForm.Request, _ requests: ZeroKitRequests, plan: Bool) -> Bool {
        r.lapsed != nil || !(r.command ?? "").isEmpty || !r.paths.isEmpty || r.url != nil
            || (!(r.messageText ?? "").isEmpty && r.kind != "question") || !r.diffLines.isEmpty
            || (plan && requests.planState(r) != .none)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.gap) {
            // The agent no longer holds the request: said first, whole, as the card's other sentences are.
            if let lapse = ZeroKitRequestForm.lapse(request, agentName: requests.agentName) {
                Text(lapse)
                    .font(metrics.small)
                    .foregroundStyle(theme.color(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("request.lapsed")
            }
            if let cmd = request.command, !cmd.isEmpty {
                code {
                    Text(cmd).font(.system(size: metrics.touch ? 14 : 12, design: .monospaced)).foregroundStyle(theme.color(.text))
                        .textSelection(.enabled)
                        .lineLimit(metrics.touch ? 4 : nil)
                    if let cwd = request.cwd, !cwd.isEmpty {
                        Text("in \(cwd)").font(metrics.tiny.monospaced()).foregroundStyle(theme.color(.secondary)).lineLimit(1)
                    }
                }
            } else if !request.paths.isEmpty {
                code {
                    ForEach(request.paths, id: \.self) { path in
                        Text(path).font(.system(size: metrics.touch ? 13 : 11.5, design: .monospaced)).foregroundStyle(theme.color(.text))
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            if let url = request.url { urlRow(url) }
            if let msg = request.messageText, !msg.isEmpty, request.kind != "question" {
                Text(msg)
                    .font(metrics.small)
                    .foregroundStyle(theme.color(.secondary))
                    .lineLimit(messageLines)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !request.diffLines.isEmpty { diff }
            if let onOpenPlan {
                switch requests.planState(request) {
                case .none: EmptyView()
                case .text(let plan): planRow(plan, open: onOpenPlan)
                case .loading: planWait(failed: false)
                case .failed: planWait(failed: true)
                }
            }
        }
    }

    private func code<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 2) { content() }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.color(.code), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func urlRow(_ url: String) -> some View {
        Button { requests.openURL(url) } label: {
            HStack(spacing: 6) {
                Image(systemName: "link").font(metrics.tiny)
                Text(url).font(.system(size: metrics.touch ? 14 : 12, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.right.square").font(metrics.small)
            }
            .foregroundStyle(theme.color(.link))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: metrics.row, alignment: .leading)
            .background(theme.color(.code), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open \(url)")
        .accessibilityLabel("Open \(url)")
        .accessibilityIdentifier("request.url")
    }

    private var diff: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { showDiff.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: showDiff ? "chevron.down" : "chevron.right").font(metrics.tiny)
                    Text("Diff preview (\(request.diffLines.count) lines)").font(metrics.small.weight(.medium))
                }
                .foregroundStyle(theme.color(.link))
                .frame(minHeight: metrics.row)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showDiff {
                ScrollView(.horizontal, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(request.diffLines.prefix(16).enumerated()), id: \.offset) { _, line in
                            let add = line.hasPrefix("+") && !line.hasPrefix("+++")
                            let del = line.hasPrefix("-") && !line.hasPrefix("---")
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(add ? theme.color(.diffAddText) : del ? theme.color(.diffRemoveText) : theme.color(.secondary))
                        }
                    }
                }
                .padding(6)
                .background(theme.color(.code), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    /// A plan held by reference: Loading while it is read; failed, Couldn't load the plan and Retry.
    private func planWait(failed: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checklist").font(metrics.small).foregroundStyle(theme.color(.secondary))
            Text("Plan").font(metrics.small.weight(.medium)).foregroundStyle(theme.color(.text))
            if failed {
                Text("· Couldn't load the plan").font(metrics.small).foregroundStyle(theme.color(.secondary)).lineLimit(1)
                Spacer(minLength: 6)
                Button("Retry") { requests.retryPlan(request) }
                    .buttonStyle(.plain)
                    .font(metrics.small.weight(.medium))
                    .foregroundStyle(theme.color(.link))
                    .frame(minWidth: metrics.row, minHeight: metrics.row)
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("request.plan.retry")
            } else {
                Text("· Loading…").font(metrics.small).foregroundStyle(theme.color(.secondary))
                Spacer(minLength: 6)
                ProgressView().controlSize(.small)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, minHeight: metrics.row, alignment: .leading)
        .background(theme.color(.code), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(failed ? "request.plan.failed" : "request.plan.loading")
    }

    private func planRow(_ plan: String, open: @escaping () -> Void) -> some View {
        let steps = ZeroKitRequestForm.planSteps(plan)
        let first = plan.split(separator: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ").union(.whitespaces)) } ?? ""
        return Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: "checklist").font(metrics.small).foregroundStyle(theme.color(.secondary))
                VStack(alignment: .leading, spacing: 1) {
                    Text(first.isEmpty ? "Plan" : first).font(metrics.small.weight(.medium)).foregroundStyle(theme.color(.text)).lineLimit(1)
                    if steps > 0 {
                        Text("\(steps) steps").font(metrics.tiny).foregroundStyle(theme.color(.secondary))
                    }
                }
                Spacer(minLength: 6)
                Text("Read full plan").font(metrics.small.weight(.medium)).foregroundStyle(theme.color(.link))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: metrics.row, alignment: .leading)
            .background(theme.color(.code), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Read full plan")
        .accessibilityIdentifier("request.plan")
    }
}

/// A request's answering part: its questions to read and the reason (not answered here), the questions answered
/// together, one question's choices, or the source's buttons; then the buttons and a refusal's reason. Every choice
/// and every letter typed lives in `requests` (by request). An answer changes the card once: from the click until
/// the card leaves, it keeps its rows and its height, nothing in it can be pressed, and the control that sent the
/// answer shows it on its way in its place.
struct ZeroKitRequestControls: View {
    typealias Form = ZeroKitRequestForm
    let request: Form.Request
    let requests: ZeroKitRequests
    let theme: Theme
    let metrics: ZeroKitRequestMetrics
    /// Questions answered together scroll inside the card when it is given less height than they need (the Mac's
    /// dock); else they take what they need (the sheet's own scroll, the touch dock's).
    var scrolls = false
    /// A text entry of the form holds the keyboard.
    var editing: Binding<Bool>?
    /// The question whose typed answer took the keyboard (nil: none holds it), for the scroll view around the form
    /// to bring it into view (`questionAnchor`).
    var reveal: ((String?) -> Void)?
    @FocusState private var entry: String?

    /// The scroll id of a question of a form answered together: the strip of `revealMargin` under it.
    static func questionAnchor(_ question: String) -> String { "request.question." + question }
    /// The room left under a question brought into view, so its entry does not sit flush against the keyboard.
    static let revealMargin: CGFloat = 12

    private var mode: Form.Mode { requests.mode(request) }
    private var draft: Form.Draft { requests.draft(request.id) }
    private var busy: Bool { requests.busy }

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.gap) {
            switch mode {
            case .read(let reason, let terminal): readBody(reason: reason, terminal: terminal)
            case .questions: questionsBody
            case .question: questionBody
            case .options: optionsBody
            }
            if let status = requests.status(request), !status.inFlight {
                ZeroKitRequestStatusLine(status: status, theme: theme, metrics: metrics)
            }
        }
        .onChange(of: entry) { _, e in
            editing?.wrappedValue = e != nil
            reveal?(e.flatMap { $0.hasPrefix("q:") ? String($0.dropFirst(2)) : nil })
        }
    }

    /// `control` (Submit, Send) as it is, or, while the answer it sent is on its way, the answer's mark in its place.
    @ViewBuilder private func inPlace<C: View>(_ control: C) -> some View {
        if requests.sending(request) == .submit, let status = requests.status(request) {
            control.opacity(0).allowsHitTesting(false).accessibilityHidden(true)
                .overlay(alignment: .trailing) {
                    ZeroKitRequestPendingMark(words: true, label: status.text, theme: theme, metrics: metrics)
                }
        } else {
            control
        }
    }

    // MARK: Not answered here

    @ViewBuilder private func readBody(reason: String, terminal: Bool) -> some View {
        if !request.questions.isEmpty {
            VStack(alignment: .leading, spacing: questionGap) {
                ForEach(request.questions) { q in
                    VStack(alignment: .leading, spacing: 1) {
                        if let h = q.header, !h.isEmpty { Text(h).font(metrics.tiny.weight(.semibold)).foregroundStyle(theme.color(.secondary)) }
                        Text(q.text).font(metrics.body).foregroundStyle(theme.color(.text)).fixedSize(horizontal: false, vertical: true)
                        // Its choices to read, not to pick: one line, not a list of rows.
                        if !q.options.isEmpty {
                            Text(q.options.map(\.label).joined(separator: " · ")).font(metrics.small).foregroundStyle(theme.color(.secondary))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        if request.questions.isEmpty && !request.options.isEmpty {
            Text(request.options.map { o in o.scope.map { "\(o.label) (\($0))" } ?? o.label }.joined(separator: " · "))
                .font(metrics.small).foregroundStyle(theme.color(.secondary))
        }
        HStack(spacing: 8) {
            Image(systemName: "terminal").font(metrics.small)
            Text(reason).font(metrics.small).foregroundStyle(theme.color(.secondary)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if terminal {
                Button("Open Terminal") { requests.run(.terminal) }
                    .buttonStyle(.bordered).controlSize(metrics.control)
                    .accessibilityIdentifier("request.terminal")
            }
        }
    }

    // MARK: Questions answered together

    /// The space between two questions; a question's choices sit right under its text.
    private var questionGap: CGFloat { metrics.touch ? 12 : 8 }

    @ViewBuilder private var questionsBody: some View {
        // Brought into view by a scroll view around the form: under each question an empty strip of `revealMargin`,
        // its scroll target, laid in the gap to what follows (the spacing and the end give it back).
        let margin = reveal == nil ? 0 : Self.revealMargin
        let blocks = VStack(alignment: .leading, spacing: max(0, questionGap - margin)) {
            ForEach(request.questions) { q in
                VStack(alignment: .leading, spacing: 0) {
                    questionBlock(q)
                    if margin > 0 { Color.clear.frame(height: margin).id(Self.questionAnchor(q.id)) }
                }
            }
        }
        .padding(.bottom, -margin)
        if scrolls {
            ZeroKitRequestScrollArea { blocks }
        } else {
            blocks
        }
        let sub = Form.submitOption(request)
        footRow(Form.foot(request, .questions)) {
            if let sub {
                inPlace(Button { requests.submit(request) } label: { Text(sub.label).frame(minWidth: metrics.touch ? 88 : 0) }
                    .buttonStyle(.borderedProminent).controlSize(metrics.control)
                    .disabled(busy || !Form.isComplete(request, draft))
                    .help(Form.isComplete(request, draft) ? "Submit (↩)" : Form.incompleteTip(request))
                    .accessibilityIdentifier("request.submit"))
            }
        }
    }

    private func questionBlock(_ q: Form.Question) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                if let h = q.header, !h.isEmpty {
                    Text(h).font(metrics.tiny.weight(.semibold)).foregroundStyle(theme.color(.secondary))
                }
                if !q.text.isEmpty {
                    Text(q.text).font(metrics.body.weight(.medium)).foregroundStyle(theme.color(.text))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.bottom, metrics.touch ? 0 : 3)
            let chosen = Form.chosen(request, q, draft)
            let keyed = !metrics.touch && Form.keyedQuestion(request, draft)?.id == q.id && request.questions.count > 1
            let due = Form.deadlineOption(request, mode).flatMap { $0.question == q.id ? $0.option : nil }
            ForEach(Array(q.options.enumerated()), id: \.element.id) { i, choice in
                choiceRow(label: choice.label, description: choice.description, on: chosen.contains(choice.id), multi: q.multiSelect,
                          number: keyed ? i + 1 : nil, deadline: due == choice.id ? request.deadline : nil,
                          id: "request.q.\(q.id).\(choice.id)") {
                    requests.edit(request.id) { Form.toggle(q, choice.id, &$0) }
                }
            }
            if Form.typesAnswer(request, q) {
                let text = Binding<String>(get: { requests.draft(request.id).other[q.id] ?? "" },
                                           set: { v in requests.edit(request.id) { Form.setOther(q, v, &$0) } })
                writeInRow(q.options.isEmpty ? "Your answer" : "Other", on: Form.otherOn(request, q, draft), multi: q.multiSelect,
                           number: nil, text: text, secret: q.secretUnknown, key: "q:\(q.id)", markId: nil,
                           fieldId: "request.other.\(q.id)",
                           choose: { requests.edit(request.id) { Form.chooseOther(q, &$0) } },
                           onReturn: { requests.key(.confirm, request) })
            } else if q.allowsText {
                Text("Or type your own answer in the terminal").font(metrics.tiny).foregroundStyle(theme.color(.secondary))
                    .padding(.top, 2)
            }
        }
    }

    // MARK: One question

    @ViewBuilder private var questionBody: some View {
        let q = request.questions[0]
        let due = Form.deadlineOption(request, mode)?.option
        VStack(alignment: .leading, spacing: 0) {
            if !q.text.isEmpty {
                Text(q.text).font(metrics.body.weight(.medium)).foregroundStyle(theme.color(.text)).fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, metrics.touch ? 0 : 3)
            }
            ForEach(Array(Form.choices(request).enumerated()), id: \.element.id) { i, o in
                let number = metrics.touch ? nil : i + 1
                if Form.typedHere(request, o) {
                    let text = Binding<String>(get: { requests.draft(request.id).texts[o.id] ?? "" }, set: { v in
                        requests.edit(request.id) { d in
                            d.texts[o.id] = v
                            if !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { d.choice = o.id }
                        }
                    })
                    writeInRow(o.label, on: draft.choice == o.id, multi: false, number: number, text: text, secret: q.secretUnknown,
                               key: "o:\(o.id)", markId: "request.choice.\(o.id)", fieldId: "request.text.\(o.id)",
                               choose: { requests.edit(request.id) { $0.choice = o.id } },
                               onReturn: { requests.submit(request) })
                } else {
                    choiceRow(label: o.label, description: o.description, on: draft.choice == o.id, multi: false,
                              number: number, terminal: Form.opensTerminal(request, o),
                              deadline: due == o.id ? request.deadline : nil, id: "request.choice.\(o.id)") {
                        requests.edit(request.id) { $0.choice = o.id }
                    }
                }
            }
        }
        // A number key that picks the typed answer puts the keyboard into its field.
        .onChange(of: draft.choice) { _, c in
            if !metrics.touch, let o = Form.choices(request).first(where: { $0.id == c }), Form.typedHere(request, o) {
                entry = "o:\(o.id)"
            }
        }
        let chosen = Form.choices(request).first { $0.id == draft.choice }
        let terminal = chosen.map { Form.opensTerminal(request, $0) } ?? false
        footRow(Form.foot(request, .question)) {
            inPlace(Button { requests.submit(request) } label: {
                Text(terminal ? "Answer in Terminal" : "Submit").frame(minWidth: metrics.touch ? 88 : 0)
            }
            .buttonStyle(.borderedProminent).controlSize(metrics.control)
            .disabled(busy || !Form.canSubmit(request, .question, draft))
            .help("Submit (↩)")
            .accessibilityIdentifier("request.submit"))
        }
    }

    // MARK: A card of buttons

    @ViewBuilder private var optionsBody: some View {
        footRow(request.options, numbered: !metrics.touch, stretch: true) { EmptyView() }
        if let t = draft.typing, let o = request.options.first(where: { $0.id == t }) {
            HStack(spacing: 8) {
                entryField(o.description ?? "Type your answer…", text: optionText(o), key: "o:\(o.id)", id: "request.text.\(o.id)") {
                    requests.press(request, o)
                }
                inPlace(Button { requests.press(request, o) } label: { Text("Send") }
                    .buttonStyle(.borderedProminent).controlSize(metrics.control)
                    .disabled(busy || (draft.texts[o.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("request.send"))
            }
            .onAppear { entry = "o:\(o.id)" }
        }
    }

    // MARK: Parts

    private func optionText(_ o: Form.Option) -> Binding<String> {
        Binding(get: { requests.draft(request.id).texts[o.id] ?? "" }, set: { v in requests.edit(request.id) { $0.texts[o.id] = v } })
    }

    /// The buttons (the source's order; they go under each other where one line is too narrow), then `trailing`.
    /// `stretch`: under a finger the buttons share the row (a card of buttons); beside Submit they keep their size,
    /// so none looks louder than Submit.
    private func footRow<T: View>(_ options: [Form.Option], numbered: Bool = false, stretch: Bool = false,
                                  @ViewBuilder trailing: () -> T) -> some View {
        let t = trailing()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                ForEach(Array(options.enumerated()), id: \.element.id) { i, o in
                    optionButton(o, number: numbered ? i + 1 : nil, stretch: stretch)
                }
                Spacer(minLength: 0)
                t
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(options.enumerated()), id: \.element.id) { i, o in
                    optionButton(o, number: numbered ? i + 1 : nil, stretch: stretch).frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack { Spacer(minLength: 0); t }
            }
        }
    }

    private func optionButton(_ o: Form.Option, number: Int?, stretch: Bool) -> some View {
        let tone = Form.tone(request, o)
        let terminal = Form.opensTerminal(request, o)
        // Pressed, its answer on its way: a spinner in place of its label, in the same size.
        let sends = requests.sending(request) == .option(o.id)
        let marked = draft.keyed == o.id || draft.typing == o.id || sends
        let due = Form.deadlineOption(request, mode) == Form.DeadlineOption(question: nil, option: o.id) ? request.deadline : nil
        let label = HStack(spacing: 5) {
            if terminal { Image(systemName: "terminal") }
            if let number { Text("\(number)").font(metrics.tiny.monospacedDigit()).opacity(0.6) }
            Text(o.label).lineLimit(metrics.touch ? 2 : 1)
            if let due { ZeroKitRequestCountdown(deadline: due, tip: Form.deadlineTip(request), theme: theme, font: metrics.tiny) }
        }
        .opacity(sends ? 0 : 1)
        .overlay { if sends { ProgressView().controlSize(metrics.touch ? .small : .mini) } }
        .frame(minWidth: metrics.touch && !stretch ? 88 : nil, maxWidth: metrics.touch && stretch ? .infinity : nil)
        return Group {
            switch tone {
            case .primary: Button { requests.press(request, o) } label: { label }.buttonStyle(.borderedProminent)
            case .secondary: Button { requests.press(request, o) } label: { label }.buttonStyle(.bordered).tint(theme.color(.link))
            case .deny: Button { requests.press(request, o) } label: { label }.buttonStyle(.bordered).tint(theme.color(.danger))
            case .plain: Button { requests.press(request, o) } label: { label }.buttonStyle(.bordered)
            }
        }
        .controlSize(metrics.control)
        .disabled(busy)
        .overlay {
            if marked && !metrics.touch {
                RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(theme.color(.link), lineWidth: 1.5).padding(-2)
            }
        }
        .help(terminal ? "Opens the terminal" : [o.description, o.scope].compactMap { $0 }.joined(separator: " · "))
        .accessibilityLabel(sends ? requests.status(request)?.text ?? o.label : o.label)
        .accessibilityIdentifier(sends ? "request.sending" : "request.option.\(o.id)")
    }

    private func mark(on: Bool, multi: Bool) -> some View {
        Image(systemName: multi ? (on ? "checkmark.square.fill" : "square") : (on ? "largecircle.fill.circle" : "circle"))
            .font(metrics.touch ? .title3 : .body)
            .foregroundStyle(on ? theme.color(.link) : theme.color(.secondary))
    }

    private func choiceRow(label: String, description: String?, on: Bool, multi: Bool, number: Int?, terminal: Bool = false,
                           deadline: Date? = nil, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: metrics.touch ? 12 : 8) {
                mark(on: on, multi: multi)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(label).font(metrics.body).foregroundStyle(theme.color(.text))
                        if terminal { Text("· terminal").font(metrics.tiny).foregroundStyle(theme.color(.secondary)) }
                        if let deadline {
                            ZeroKitRequestCountdown(deadline: deadline, tip: ZeroKitRequestForm.deadlineTip(request), theme: theme, font: metrics.tiny)
                        }
                    }
                    if let description, !description.isEmpty {
                        Text(description).font(metrics.tiny).foregroundStyle(theme.color(.secondary)).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                if let number { Text("\(number)").font(metrics.tiny.monospacedDigit()).foregroundStyle(theme.color(.secondary)) }
            }
            .padding(.vertical, 2)
            .frame(minHeight: metrics.row)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityLabel(label)
        // The row is one element: its countdown says when it is taken.
        .accessibilityValue(deadline == nil ? "" : ZeroKitRequestForm.deadlineTip(request) ?? "")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    /// A choice answered with typed text, as one row: its mark, then the text field in the label's place (the label
    /// is its placeholder; the text is drawn as a label is, with no box). A press on the mark or on the row chooses it
    /// and puts the keyboard into the field; the field taking the keyboard, or text typed into it, chooses it too.
    /// Long text wraps inside the row, which grows with it.
    private func writeInRow(_ label: String, on: Bool, multi: Bool, number: Int?, text: Binding<String>, secret: Bool,
                            key: String, markId: String?, fieldId: String,
                            choose: @escaping () -> Void, onReturn: @escaping () -> Void) -> some View {
        let pick = { choose(); entry = key }
        return HStack(alignment: .center, spacing: metrics.touch ? 12 : 8) {
            Button(action: pick) { mark(on: on, multi: multi) }
                .buttonStyle(.plain)
                .accessibilityLabel(label)
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier(markId ?? "\(fieldId).mark")
            Group {
                if secret {
                    SecureField(label, text: text)
                } else {
                    TextField(label, text: Self.paragraph(text, onReturn: onReturn), axis: .vertical)
                }
            }
            .textFieldStyle(.plain)
            .font(metrics.body)
            .foregroundStyle(theme.color(.text))
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .frame(maxWidth: .infinity, alignment: .leading)
            .focused($entry, equals: key)
            .onSubmit(onReturn)
            .onChange(of: entry == key) { _, holds in if holds { choose() } }
            .accessibilityIdentifier(fieldId)
            if let number { Text("\(number)").font(metrics.tiny.monospacedDigit()).foregroundStyle(theme.color(.secondary)) }
        }
        .padding(.vertical, 2)
        .frame(minHeight: metrics.row)
        .contentShape(Rectangle())
        .onTapGesture(perform: pick)
        .disabled(busy)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(fieldId).row")
    }

    /// `text` as one paragraph: a Return typed into a field that wraps answers as Return does instead of breaking
    /// the line, and line breaks pasted in become spaces.
    static func paragraph(_ text: Binding<String>, onReturn: @escaping () -> Void) -> Binding<String> {
        Binding(get: { text.wrappedValue }, set: { v in
            guard v.contains(where: \.isNewline) else { text.wrappedValue = v; return }
            if v.filter({ !$0.isNewline }) == text.wrappedValue {
                onReturn()
            } else {
                text.wrappedValue = String(v.map { $0.isNewline ? " " : $0 })
            }
        })
    }

    private func entryField(_ prompt: String, text: Binding<String>, key: String, id: String,
                            onReturn: @escaping () -> Void) -> some View {
        TextField(prompt, text: text)
            .autocorrectionDisabled()
            #if os(iOS)
            // Drawn in the theme's colours: the system's rounded field is a black well on a dark sheet.
            .textFieldStyle(.plain)
            .textInputAutocapitalization(.never)
            .foregroundStyle(theme.color(.text))
            .frame(minHeight: metrics.row)
            .padding(.horizontal, 12)
            .background(theme.color(.code), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(theme.color(.line), lineWidth: 0.75))
            #else
            .textFieldStyle(.roundedBorder)
            .controlSize(metrics.control)
            #endif
            .focused($entry, equals: key)
            .onSubmit(onReturn)
            .disabled(busy)
            .accessibilityIdentifier(id)
    }
}

/// Touch: a form that wants a sheet, drawn in the dock as what it asks, how far the answers are and the button that
/// opens the sheet; an option that puts the card away (`dismiss`) is a quiet button beside it, pressed from here.
struct ZeroKitRequestSummary: View {
    typealias Form = ZeroKitRequestForm
    let request: Form.Request
    let requests: ZeroKitRequests
    let theme: Theme

    var body: some View {
        let r = request
        let d = requests.draft(r.id)
        let answered = r.questions.filter { Form.answer(r, $0, d) != nil }.count
        let what = VStack(alignment: .leading, spacing: 2) {
            Text(r.questions.first?.text ?? r.title).font(.body.weight(.medium)).foregroundStyle(theme.color(.text)).lineLimit(2)
            if r.questions.count > 1 {
                Text("\(answered) of \(r.questions.count) answered").font(.footnote).foregroundStyle(theme.color(.secondary))
            }
        }
        let dismiss = Form.dismissOptions(r)
        VStack(alignment: .leading, spacing: 6) {
            if dismiss.isEmpty {
                HStack(spacing: 10) { what; Spacer(minLength: 6); open(answered) }
            } else {
                // Two buttons do not fit beside the question at a phone's width: they go under it.
                what
                HStack(spacing: 10) {
                    ForEach(dismiss) { o in
                        Button { requests.press(r, o) } label: { Text(o.label).frame(minWidth: 72) }
                            .buttonStyle(.bordered).controlSize(.large)
                            .disabled(requests.busy)
                            .accessibilityIdentifier("request.option.\(o.id)")
                    }
                    Spacer(minLength: 6)
                    open(answered)
                }
            }
            if let status = requests.status(r), !status.inFlight {
                ZeroKitRequestStatusLine(status: status, theme: theme, metrics: ZeroKitRequestMetrics(touch: true))
            }
        }
    }

    /// The button to the sheet; with its answer on its way, the mark in its place.
    @ViewBuilder private func open(_ answered: Int) -> some View {
        let open = Button { requests.sheet = request.id } label: { Text(answered > 0 ? "Continue" : "Answer").frame(minWidth: 72) }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .accessibilityIdentifier("request.open")
        if requests.sending(request) != nil, let status = requests.status(request) {
            open.opacity(0).allowsHitTesting(false).accessibilityHidden(true)
                .overlay(alignment: .trailing) {
                    ZeroKitRequestPendingMark(words: true, label: status.text, theme: theme, metrics: ZeroKitRequestMetrics(touch: true))
                }
        } else {
            open
        }
    }
}

/// An answer on its way, in the place of the control that sent it (Submit, Send): a spinner and "Answering…".
struct ZeroKitRequestPendingMark: View {
    let words: Bool
    /// What it says to accessibility: the answer on its way.
    let label: String
    let theme: Theme
    let metrics: ZeroKitRequestMetrics

    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(metrics.touch ? .small : .mini)
            if words { Text("Answering…").font(metrics.small).foregroundStyle(theme.color(.secondary)).lineLimit(1) }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityIdentifier("request.sending")
    }
}

/// The answer's line under a form: sent but not confirmed, or refused (on its way it is drawn in place,
/// `ZeroKitRequestPendingMark`).
struct ZeroKitRequestStatusLine: View {
    let status: ZeroKitRequestForm.Status
    let theme: Theme
    let metrics: ZeroKitRequestMetrics

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            switch status {
            case .answering, .waiting: ProgressView().controlSize(.small)
            case .notConfirmed: Image(systemName: "exclamationmark.circle").font(metrics.tiny)
            case .refused: Image(systemName: "exclamationmark.triangle.fill").font(metrics.tiny)
            }
            Text(status.text).font(metrics.small).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(theme.color(status == .refused(status.text) ? .danger : .secondary))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(status.inFlight ? "request.sending" : status == .refused(status.text) ? "request.refused" : "request.unconfirmed")
    }
}

/// The part of a request card that scrolls: as tall as its content when the card has room for it, and only the
/// height left to it when the card does not (its card's height capped by the dock); then its rows pass under a soft
/// edge at the top and the bottom, never cut flat against the header or the buttons.
struct ZeroKitRequestScrollArea<Content: View>: View {
    @ViewBuilder let content: Content
    /// The room at the top and the bottom where rows fade as they scroll out.
    static var edge: CGFloat { 6 }

    var body: some View {
        ZeroKitRequestFitHeight {
            ScrollView {
                content.padding(.vertical, Self.edge)
            }
            .scrollBounceBehavior(.basedOnSize)
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: Self.edge)
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Self.edge)
                }
            }
        }
    }
}

/// One view as tall as it would be with all the room it wants, or as the room given when that is less: a scroll
/// view in it hugs its content and takes only what its stack leaves it.
struct ZeroKitRequestFitHeight: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let v = subviews.first else { return .zero }
        let ideal = v.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? ideal.width, height: min(proposal.height ?? ideal.height, ideal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
