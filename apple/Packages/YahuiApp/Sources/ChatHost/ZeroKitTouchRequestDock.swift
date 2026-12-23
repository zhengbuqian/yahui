#if os(iOS)
import AppState
import DesignSystem
import SwiftUI

/// The touch dock of a pending request, over the message box: the first request's form when it is short (a few
/// options, one question), else what it asks and a button that opens its whole form in a sheet (several questions,
/// a long list of choices, a plan to read). Dragged down, or its chevron pressed, it folds to one line and the
/// conversation shows; a tap on that line or on the request's card in the conversation unfolds it. Nothing chosen
/// or typed is lost on the way (`ZeroKitRequests` keeps it per request).
public struct ZeroKitTouchRequestDock: View {
    typealias Form = ZeroKitRequestForm
    let requests: ZeroKitRequests
    let theme: Theme
    /// A text entry of the dock holds the keyboard (the message box steps aside meanwhile).
    @Binding var editing: Bool
    /// The open dock's height at most (a share of the pane's, above the keyboard): it is as tall as its content, and
    /// past this what it asks scrolls inside it.
    let maxHeight: CGFloat
    @State private var drag: CGFloat = 0

    private let metrics = ZeroKitRequestMetrics(touch: true)

    public init(requests: ZeroKitRequests, theme: Theme, editing: Binding<Bool>, maxHeight: CGFloat) {
        self.requests = requests; self.theme = theme; self._editing = editing; self.maxHeight = maxHeight
    }

    public var body: some View {
        Group {
            if let r = requests.pending.first {
                Group {
                    if requests.collapsed { folded(r) } else { open(r) }
                }
                .sheet(isPresented: Binding(get: { requests.sheet != nil }, set: { if !$0 { requests.sheet = nil } })) {
                    if let s = requests.pending.first(where: { $0.id == requests.sheet }) {
                        ZeroKitTouchRequestSheet(request: s, requests: requests, theme: theme)
                    }
                }
            }
        }
        .onChange(of: requests.pending.isEmpty) { _, empty in if empty { editing = false } }
    }

    /// The whole form wants a sheet: several questions, or more choices than the dock shows.
    static func wantsSheet(_ r: Form.Request, _ mode: Form.Mode) -> Bool {
        switch mode {
        case .questions: r.questions.count > 1 || r.questions.contains { $0.options.count > 4 }
        case .question: Form.choices(r).count > 4
        case .options, .read: false
        }
    }

    private func open(_ r: Form.Request) -> some View {
        let mode = requests.mode(r)
        let sheet = Self.wantsSheet(r, mode)
        return VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 6) {
                Capsule().fill(theme.color(.secondary).opacity(0.35)).frame(width: 36, height: 5)
                HStack(spacing: 4) {
                    ZeroKitRequestKicker(request: r, agentName: requests.agentName, index: 0, total: requests.pending.count,
                                         theme: theme, metrics: metrics)
                    Button { fold() } label: {
                        Image(systemName: "chevron.down").font(.subheadline.weight(.semibold))
                            .foregroundStyle(theme.color(.secondary))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Fold the request")
                    .accessibilityIdentifier("request.dock.fold")
                }
                .padding(.trailing, -10)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 6)
                .onChanged { drag = max(0, $0.translation.height) }
                .onEnded { v in
                    if v.translation.height > 56 || v.predictedEndTranslation.height > 140 { fold() }
                    withAnimation(.spring(duration: 0.3)) { drag = 0 }
                })
            ZeroKitRequestScrollArea {
                VStack(alignment: .leading, spacing: 10) {
                    if ZeroKitRequestSubject.shows(r, requests, plan: true) {
                        ZeroKitRequestSubject(request: r, requests: requests, theme: theme, metrics: metrics, messageLines: 3,
                                              onOpenPlan: { requests.sheet = r.id })
                    }
                    if sheet {
                        summary(r)
                    } else {
                        ZeroKitRequestControls(request: r, requests: requests, theme: theme, metrics: metrics, editing: $editing)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 14)
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(theme.color(.link).opacity(0.4), lineWidth: 0.9))
        .offset(y: drag)
        .padding(.horizontal, 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("request.dock")
    }

    /// Several questions (or a long list) in the dock: how far the answers are, and the button to the form.
    private func summary(_ r: Form.Request) -> some View {
        let d = requests.draft(r.id)
        let answered = r.questions.filter { Form.answer(r, $0, d) != nil }.count
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.questions.first?.text ?? r.title).font(.body.weight(.medium)).foregroundStyle(theme.color(.text)).lineLimit(2)
                    if r.questions.count > 1 {
                        Text("\(answered) of \(r.questions.count) answered").font(.footnote).foregroundStyle(theme.color(.secondary))
                    }
                }
                Spacer(minLength: 6)
                let open = Button { requests.sheet = r.id } label: { Text(answered > 0 ? "Continue" : "Answer").frame(minWidth: 72) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .accessibilityIdentifier("request.open")
                // Its answer on its way: the mark in the button's place, the summary as it was.
                if requests.sending(r) != nil, let status = requests.status(r) {
                    open.opacity(0).allowsHitTesting(false).accessibilityHidden(true)
                        .overlay(alignment: .trailing) { ZeroKitRequestPendingMark(words: true, label: status.text, theme: theme, metrics: metrics) }
                } else {
                    open
                }
            }
            if let status = requests.status(r), !status.inFlight { ZeroKitRequestStatusLine(status: status, theme: theme, metrics: metrics) }
        }
    }

    private func folded(_ r: Form.Request) -> some View {
        Button { unfold() } label: {
            HStack(spacing: 8) {
                Circle().fill(r.blocking ? theme.color(.link) : theme.color(.secondary)).frame(width: 7, height: 7)
                ZeroKitRequestHeading(request: r, agentName: requests.agentName, theme: theme, font: .subheadline)
                Spacer(minLength: 4)
                if let at = r.deadline {
                    ZeroKitRequestCountdown(deadline: at, tip: Form.deadlineTip(r), theme: theme, font: .footnote)
                }
                Image(systemName: "chevron.up").font(.subheadline.weight(.semibold)).foregroundStyle(theme.color(.secondary))
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular, in: Capsule())
        .gesture(DragGesture(minimumDistance: 6).onEnded { v in if v.translation.height < -24 { unfold() } })
        .padding(.horizontal, 10)
        .accessibilityLabel("Show the request")
        .accessibilityIdentifier("request.dock.folded")
    }

    private func fold() {
        editing = false
        withAnimation(.spring(duration: 0.3)) { requests.collapsed = true }
    }

    private func unfold() {
        withAnimation(.spring(duration: 0.3)) { requests.collapsed = false }
    }
}

/// A request's whole form in a sheet: its questions (Submit in the bar, always in reach), or its plan drawn as the
/// chat draws a message, with its answers under it. Put away, it keeps what was chosen and typed.
struct ZeroKitTouchRequestSheet: View {
    typealias Form = ZeroKitRequestForm
    let request: Form.Request
    let requests: ZeroKitRequests
    let theme: Theme
    private let metrics = ZeroKitRequestMetrics(touch: true)

    var body: some View {
        let mode = requests.mode(request)
        NavigationStack {
            Group {
                if let doc = requests.planDocument(request) {
                    VStack(spacing: 0) {
                        ZeroKitTouchChatView(controller: doc, session: nil, launchJSON: nil, theme: theme, settings: .document,
                                             showFrameRate: false, interactive: true, bottomOverlay: 0)
                            .accessibilityIdentifier("request.plan.document")
                        Divider()
                        ZeroKitRequestControls(request: request, requests: requests, theme: theme, metrics: metrics)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            if ZeroKitRequestSubject.shows(request, requests, plan: false) {
                                ZeroKitRequestSubject(request: request, requests: requests, theme: theme, metrics: metrics, onOpenPlan: nil)
                            }
                            ZeroKitRequestControls(request: request, requests: requests, theme: theme, metrics: metrics)
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                    }
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            .navigationTitle(Form.kicker(request, agentName: requests.agentName))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { requests.sheet = nil } label: { Image(systemName: "chevron.down") }
                        .accessibilityLabel("Close")
                        .accessibilityIdentifier("request.sheet.close")
                }
                if mode == .questions, let sub = Form.submitOption(request) {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(sub.label) { requests.submit(request) }
                            .disabled(requests.busy || !Form.isComplete(request, requests.draft(request.id)))
                            .accessibilityIdentifier("request.sheet.submit")
                    }
                }
            }
        }
        .presentationDetents(requests.planText(request) != nil ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("request.sheet")
    }
}
#endif
