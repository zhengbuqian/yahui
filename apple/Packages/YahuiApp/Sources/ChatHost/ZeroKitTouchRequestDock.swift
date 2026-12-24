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
    @State private var drag: CGFloat = 0

    private let metrics = ZeroKitRequestMetrics(touch: true)

    public init(requests: ZeroKitRequests, theme: Theme, editing: Binding<Bool>) {
        self.requests = requests; self.theme = theme; self._editing = editing
    }

    public var body: some View {
        Group {
            if let r = requests.pending.first {
                // While its sheet is up the card is not drawn (it keeps its place): the sheet holds the same form, and
                // a sheet of partial height lets what is under it show through, the card's buttons as stray marks.
                let underSheet = requests.sheet == r.id
                Group {
                    if requests.collapsed { folded(r) } else { open(r) }
                }
                .opacity(underSheet ? 0 : 1)
                .allowsHitTesting(!underSheet)
                .accessibilityHidden(underSheet)
                .animation(.easeOut(duration: 0.2), value: underSheet)
                .sheet(isPresented: Binding(get: { requests.sheet != nil }, set: { if !$0 { requests.sheet = nil } })) {
                    if let s = requests.pending.first(where: { $0.id == requests.sheet }) {
                        ZeroKitTouchRequestSheet(request: s, requests: requests, theme: theme)
                    }
                }
            }
        }
        .onChange(of: requests.pending.isEmpty) { _, empty in if empty { editing = false } }
    }

    private func open(_ r: Form.Request) -> some View {
        let mode = requests.mode(r)
        let sheet = Form.wantsSheet(r, mode)
        return VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 6) {
                Capsule().fill(theme.color(.secondary).opacity(0.35)).frame(width: 36, height: 5)
                HStack(spacing: 4) {
                    ZeroKitRequestKicker(request: r, mode: mode, optionsDrawn: !sheet, agentName: requests.agentName, index: 0, total: requests.pending.count,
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
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if ZeroKitRequestSubject.shows(r, requests, plan: true) {
                        ZeroKitRequestSubject(request: r, requests: requests, theme: theme, metrics: metrics, messageLines: 3,
                                              onOpenPlan: { requests.sheet = r.id })
                    }
                    if sheet {
                        ZeroKitRequestSummary(request: r, requests: requests, theme: theme)
                    } else {
                        ZeroKitRequestControls(request: r, requests: requests, theme: theme, metrics: metrics, editing: $editing)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: editing ? 260 : 380)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 14)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(theme.color(.link).opacity(0.4), lineWidth: 0.9))
        .offset(y: drag)
        .padding(.horizontal, 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("request.dock")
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
    /// The question whose typed answer holds the keyboard.
    @State private var revealed: String?

    /// The question whose entry holds the keyboard, scrolled whole into the room above it: its end (the entry) a
    /// little above the room's bottom (`revealMargin`), so its text shows above it as far as the room allows. The
    /// system brings only the field's line of text into view, flush with the keyboard, its row and its question cut.
    private func reveal(_ proxy: ScrollViewProxy) {
        guard let q = revealed else { return }
        withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(ZeroKitRequestControls.questionAnchor(q), anchor: .bottom) }
    }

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
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                if ZeroKitRequestSubject.shows(request, requests, plan: false) {
                                    ZeroKitRequestSubject(request: request, requests: requests, theme: theme, metrics: metrics, onOpenPlan: nil)
                                }
                                ZeroKitRequestControls(request: request, requests: requests, theme: theme, metrics: metrics,
                                                       reveal: { q in revealed = q; reveal(proxy) })
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                        }
                        .scrollDismissesKeyboard(.interactively)
                        // The keyboard arriving (or leaving) changes the room at the bottom after the entry took focus:
                        // the question is brought into view again in the room left.
                        .onScrollGeometryChange(for: CGFloat.self) { $0.contentInsets.bottom } action: { _, _ in reveal(proxy) }
                    }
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
