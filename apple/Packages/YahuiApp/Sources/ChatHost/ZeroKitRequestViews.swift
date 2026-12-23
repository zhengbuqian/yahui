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
/// (when no option carries it) and "1 of 2".
struct ZeroKitRequestKicker: View {
    let request: ZeroKitRequestForm.Request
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
            if let at = request.deadline, ZeroKitRequestForm.deadlineOption(request) == nil {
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

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.gap) {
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
/// together, one question's choices, or the source's buttons; then the buttons, the answer on its way and a
/// refusal's reason. Every choice and every letter typed lives in `requests` (by request).
struct ZeroKitRequestControls: View {
    typealias Form = ZeroKitRequestForm
    let request: Form.Request
    let requests: ZeroKitRequests
    let theme: Theme
    let metrics: ZeroKitRequestMetrics
    /// Questions answered together scroll inside this height (nil: they take what they need).
    var questionsMaxHeight: CGFloat?
    /// A text entry of the form holds the keyboard.
    var editing: Binding<Bool>?
    @FocusState private var entry: String?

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
            if let status = requests.status(request) { ZeroKitRequestStatusLine(status: status, theme: theme, metrics: metrics) }
        }
        .onChange(of: entry) { _, e in editing?.wrappedValue = e != nil }
    }

    // MARK: Not answered here

    @ViewBuilder private func readBody(reason: String, terminal: Bool) -> some View {
        ForEach(request.questions) { q in
            VStack(alignment: .leading, spacing: 2) {
                if let h = q.header, !h.isEmpty { Text(h).font(metrics.tiny.weight(.semibold)).foregroundStyle(theme.color(.secondary)) }
                Text(q.text).font(metrics.body).foregroundStyle(theme.color(.text))
                ForEach(q.options) { o in
                    Text("· \(o.label)").font(metrics.small).foregroundStyle(theme.color(.secondary))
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

    @ViewBuilder private var questionsBody: some View {
        let blocks = VStack(alignment: .leading, spacing: metrics.touch ? 18 : 10) {
            ForEach(request.questions) { q in questionBlock(q) }
        }
        if let h = questionsMaxHeight {
            ScrollView { blocks }.frame(maxHeight: h).fixedSize(horizontal: false, vertical: true)
        } else {
            blocks
        }
        let sub = Form.submitOption(request)
        footRow(Form.foot(request, .questions)) {
            if let sub {
                Button { requests.submit(request) } label: { Text(sub.label).frame(minWidth: metrics.touch ? 88 : 0) }
                    .buttonStyle(.borderedProminent).controlSize(metrics.control)
                    .disabled(busy || !Form.isComplete(request, draft))
                    .help(Form.isComplete(request, draft) ? "Submit (↩)" : "Answer every question")
                    .accessibilityIdentifier("request.submit")
            }
        }
    }

    private func questionBlock(_ q: Form.Question) -> some View {
        VStack(alignment: .leading, spacing: metrics.touch ? 2 : 4) {
            if let h = q.header, !h.isEmpty {
                Text(h).font(metrics.tiny.weight(.semibold)).foregroundStyle(theme.color(.secondary))
            }
            if !q.text.isEmpty {
                Text(q.text).font(metrics.body.weight(.medium)).foregroundStyle(theme.color(.text))
                    .fixedSize(horizontal: false, vertical: true)
            }
            let chosen = Form.chosen(request, q, draft)
            let keyed = !metrics.touch && Form.keyedQuestion(request, draft)?.id == q.id && request.questions.count > 1
            ForEach(Array(q.options.enumerated()), id: \.element.id) { i, choice in
                choiceRow(label: choice.label, description: choice.description, on: chosen.contains(choice.id), multi: q.multiSelect,
                          number: keyed ? i + 1 : nil, id: "request.q.\(q.id).\(choice.id)") {
                    requests.edit(request.id) { Form.toggle(q, choice.id, &$0) }
                }
            }
            if Form.typesAnswer(request, q) {
                otherRow(q)
            } else if q.allowsText {
                Text("Or type your own answer in the terminal").font(metrics.tiny).foregroundStyle(theme.color(.secondary))
            }
        }
    }

    private func otherRow(_ q: Form.Question) -> some View {
        let on = Form.otherOn(request, q, draft)
        let text = Binding<String>(get: { requests.draft(request.id).other[q.id] ?? "" },
                                   set: { v in requests.edit(request.id) { Form.setOther(q, v, &$0) } })
        // The entry starts where the choices' labels do.
        return HStack(spacing: metrics.touch ? 12 : 8) {
            Button { requests.edit(request.id) { Form.toggleOther(q, &$0) } } label: {
                mark(on: on, multi: q.multiSelect).frame(minHeight: metrics.row).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Other answer")
            entryField("Other…", text: text, secret: q.secretUnknown, key: "q:\(q.id)", id: "request.other.\(q.id)") {
                requests.key(.confirm, request)
            }
        }
    }

    // MARK: One question

    @ViewBuilder private var questionBody: some View {
        let q = request.questions[0]
        if !q.text.isEmpty {
            Text(q.text).font(metrics.body.weight(.medium)).foregroundStyle(theme.color(.text)).fixedSize(horizontal: false, vertical: true)
        }
        let due = Form.deadlineOption(request)
        ForEach(Array(Form.choices(request).enumerated()), id: \.element.id) { i, o in
            let selected = draft.choice == o.id
            VStack(alignment: .leading, spacing: 4) {
                choiceRow(label: o.label, description: o.description, on: selected, multi: false,
                          number: metrics.touch ? nil : i + 1, terminal: Form.opensTerminal(request, o),
                          deadline: due == o.id ? request.deadline : nil, id: "request.choice.\(o.id)") {
                    requests.edit(request.id) { $0.choice = o.id }
                    if Form.typedHere(request, o) { entry = "o:\(o.id)" }
                }
                if selected && Form.typedHere(request, o) {
                    entryField("Type your answer…", text: optionText(o), secret: q.secretUnknown, key: "o:\(o.id)", id: "request.text.\(o.id)") {
                        requests.submit(request)
                    }
                    .padding(.leading, metrics.touch ? 30 : 22)
                }
            }
        }
        let chosen = Form.choices(request).first { $0.id == draft.choice }
        let terminal = chosen.map { Form.opensTerminal(request, $0) } ?? false
        footRow(Form.foot(request, .question)) {
            Button { requests.submit(request) } label: {
                Text(terminal ? "Answer in Terminal" : "Submit").frame(minWidth: metrics.touch ? 88 : 0)
            }
            .buttonStyle(.borderedProminent).controlSize(metrics.control)
            .disabled(busy || !Form.canSubmit(request, .question, draft))
            .help("Submit (↩)")
            .accessibilityIdentifier("request.submit")
        }
    }

    // MARK: A card of buttons

    @ViewBuilder private var optionsBody: some View {
        footRow(request.options, numbered: !metrics.touch) { EmptyView() }
        if let t = draft.typing, let o = request.options.first(where: { $0.id == t }) {
            HStack(spacing: 8) {
                entryField(o.description ?? "Type your answer…", text: optionText(o), secret: false, key: "o:\(o.id)", id: "request.text.\(o.id)") {
                    requests.press(request, o)
                }
                Button { requests.press(request, o) } label: { Text("Send") }
                    .buttonStyle(.borderedProminent).controlSize(metrics.control)
                    .disabled(busy || (draft.texts[o.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("request.send")
            }
            .onAppear { entry = "o:\(o.id)" }
        }
    }

    // MARK: Parts

    private func optionText(_ o: Form.Option) -> Binding<String> {
        Binding(get: { requests.draft(request.id).texts[o.id] ?? "" }, set: { v in requests.edit(request.id) { $0.texts[o.id] = v } })
    }

    /// The buttons (the source's order; they go under each other where one line is too narrow), then `trailing`.
    private func footRow<T: View>(_ options: [Form.Option], numbered: Bool = false, @ViewBuilder trailing: () -> T) -> some View {
        let t = trailing()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                ForEach(Array(options.enumerated()), id: \.element.id) { i, o in optionButton(o, number: numbered ? i + 1 : nil) }
                Spacer(minLength: 0)
                t
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(options.enumerated()), id: \.element.id) { i, o in
                    optionButton(o, number: numbered ? i + 1 : nil).frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack { Spacer(minLength: 0); t }
            }
        }
    }

    private func optionButton(_ o: Form.Option, number: Int?) -> some View {
        let tone = Form.tone(request, o)
        let terminal = Form.opensTerminal(request, o)
        let marked = draft.keyed == o.id || draft.typing == o.id
        let due = Form.deadlineOption(request) == o.id ? request.deadline : nil
        let label = HStack(spacing: 5) {
            if terminal { Image(systemName: "terminal") }
            if let number { Text("\(number)").font(metrics.tiny.monospacedDigit()).opacity(0.6) }
            Text(o.label).lineLimit(metrics.touch ? 2 : 1)
            if let due { ZeroKitRequestCountdown(deadline: due, tip: Form.deadlineTip(request), theme: theme, font: metrics.tiny) }
        }
        .frame(maxWidth: metrics.touch ? .infinity : nil)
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
        .accessibilityIdentifier("request.option.\(o.id)")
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
            .padding(.vertical, metrics.touch ? 4 : 2)
            .frame(minHeight: metrics.row)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    @ViewBuilder
    private func entryField(_ prompt: String, text: Binding<String>, secret: Bool, key: String, id: String,
                            onReturn: @escaping () -> Void) -> some View {
        Group {
            if secret {
                SecureField(prompt, text: text)
            } else {
                TextField(prompt, text: text)
            }
        }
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

/// The answer's line under a form: on its way (with a spinner), sent but not confirmed, or refused.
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
