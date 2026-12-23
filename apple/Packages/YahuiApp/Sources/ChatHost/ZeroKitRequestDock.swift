#if os(macOS)
import AppState
import DesignSystem
import SwiftUI

/// The Mac's dock of pending requests over the message box: one card each (approvals, plan reviews, questions).
/// A card holds the keyboard when a request comes while the message box is empty, or once clicked: a number
/// chooses, Return answers as a click on Submit (or on the option the number marked) does, Esc gives the keyboard
/// back to the message box.
@MainActor struct ZeroKitRequestDockView: View {
    let requests: ZeroKitRequests
    let theme: Theme
    let preferences: AppPreferences
    /// The message box holds no text: a new request takes the keyboard.
    let autoFocus: Bool
    let onLeave: () -> Void
    @FocusState private var focused: String?
    /// The request whose plan is open ("Read full plan").
    @State private var plan: String?

    private let metrics = ZeroKitRequestMetrics(touch: false)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(requests.pending.enumerated()), id: \.element.id) { i, r in card(r, index: i) }
        }
        .onAppear(perform: focusFirst)
        .onChange(of: requests.pending.first?.id) { _, _ in focusFirst() }
        .sheet(item: planBinding) { item in planSheet(item.request) }
    }

    /// The open plan's request while it is pending (an answered request closes its sheet).
    private var planBinding: Binding<PlanItem?> {
        Binding(get: { plan.flatMap { id in requests.pending.first { $0.id == id } }.map(PlanItem.init) },
                set: { plan = $0?.request.id })
    }

    @ViewBuilder private func planSheet(_ r: ZeroKitRequestForm.Request) -> some View {
        if let doc = requests.planDocument(r) {
            ZeroKitPlanSheet(request: r, requests: requests, document: doc, preferences: preferences, theme: theme,
                             onClose: { plan = nil })
        }
    }

    private func focusFirst() {
        guard autoFocus, let r = requests.pending.first else { return }
        if case .read = requests.mode(r) { return }
        focused = r.id
    }

    private func card(_ r: ZeroKitRequestForm.Request, index: Int) -> some View {
        let on = focused == r.id
        return VStack(alignment: .leading, spacing: 8) {
            ZeroKitRequestKicker(request: r, agentName: requests.agentName, index: index, total: requests.pending.count,
                                 theme: theme, metrics: metrics)
            ZeroKitRequestSubject(request: r, requests: requests, theme: theme, metrics: metrics,
                                  onOpenPlan: r.plan == nil ? nil : { plan = r.id })
            ZeroKitRequestControls(request: r, requests: requests, theme: theme, metrics: metrics, questionsMaxHeight: 220)
        }
        .padding(12)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(theme.color(.link).opacity(on ? 0.9 : 0.45), lineWidth: on ? 1.5 : 0.9)
        )
        .focusable()
        .focusEffectDisabled()
        .focused($focused, equals: r.id)
        .onTapGesture { focused = r.id }
        .onKeyPress(phases: .down) { press in key(press, r) }
        .accessibilityIdentifier("request.card")
    }

    private func key(_ press: KeyPress, _ r: ZeroKitRequestForm.Request) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
        switch press.key {
        case .return: return requests.key(.confirm, r) ? .handled : .ignored
        case .escape:
            focused = nil
            onLeave()
            return .handled
        default:
            guard let n = press.characters.first?.wholeNumberValue, n >= 1 else { return .ignored }
            return requests.key(.number(n), r) ? .handled : .ignored
        }
    }
}

private struct PlanItem: Identifiable {
    let request: ZeroKitRequestForm.Request
    var id: String { request.id }
}

/// "Read full plan" on the Mac: the plan drawn as the chat draws a message, its answers under it.
@MainActor struct ZeroKitPlanSheet: View {
    let request: ZeroKitRequestForm.Request
    let requests: ZeroKitRequests
    let document: ZeroKitChatController
    let preferences: AppPreferences
    let theme: Theme
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "checklist").foregroundStyle(theme.color(.secondary))
                Text(request.title.isEmpty ? "Plan" : request.title).font(.headline).lineLimit(1)
                Spacer(minLength: 8)
                Button("Close", action: onClose).keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
            ZeroKitChatCanvasRepresentable(
                controller: document, session: nil, launchJSON: nil, theme: theme,
                messageWidth: preferences.messageWidth, zoomPercent: preferences.chatZoomPercent,
                showMessageTimes: false, showCopyFinal: false, showFrameRate: false, showUnrenderable: false,
                showHooks: false, dimCompacted: false, autoDismissTasks: false, contextMenu: nil
            )
            .accessibilityIdentifier("request.plan.document")
            Divider()
            ZeroKitRequestControls(request: request, requests: requests, theme: theme, metrics: ZeroKitRequestMetrics(touch: false))
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
        }
        .frame(minWidth: 560, idealWidth: 720, minHeight: 460, idealHeight: 640)
    }
}
#endif
