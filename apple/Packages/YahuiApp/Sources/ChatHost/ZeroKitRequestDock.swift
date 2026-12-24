#if os(macOS)
import AppKit
import AppState
import DesignSystem
import SwiftUI

/// The Mac's dock of pending requests over the message box: one card each (approvals, plan reviews, questions).
/// A card holds the keyboard when a request comes while the message box is empty, or once clicked outside its
/// text fields: a number chooses, Return answers as a click on Submit (or on the option the number marked) does,
/// Esc gives the keyboard back to the message box. A click into a card's text field keeps the keyboard there. Once
/// the card that holds the keyboard (or its text field) sends its answer, the keyboard goes back to the message
/// box. The card has one border whatever holds the keyboard: where the keys go is the selected option's mark.
@MainActor struct ZeroKitRequestDockView: View {
    let requests: ZeroKitRequests
    let theme: Theme
    let preferences: AppPreferences
    /// The message box holds no text: a new request takes the keyboard.
    let autoFocus: Bool
    let onLeave: () -> Void
    /// The dock's height at most (a share of the pane's): each card is as tall as its content, and past this its
    /// questions scroll inside it.
    var maxHeight: CGFloat = .infinity
    @FocusState private var focused: String?
    /// The request whose card's text field holds the keyboard.
    @State private var typing: String?
    /// The request whose plan is open ("Read full plan").
    @State private var plan: String?

    private let metrics = ZeroKitRequestMetrics(touch: false)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(requests.pending.enumerated()), id: \.element.id) { i, r in card(r, index: i) }
        }
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: focusFirst)
        .onChange(of: requests.pending.first?.id) { _, _ in focusFirst() }
        .onChange(of: focused) { _, f in requests.keyboardCard = f }
        .onChange(of: requests.inflight?.requestId) { _, id in
            guard let id, focused == id || typing == id else { return }
            focused = nil
            typing = nil
            onLeave()
        }
        .sheet(item: planBinding) { item in planSheet(item.request) }
    }

    /// The card of `r` takes the keyboard (its keys).
    private func focus(_ r: ZeroKitRequestForm.Request) {
        focused = r.id
        requests.keyboardCard = r.id
    }

    /// The click being handled went into a text field: it keeps the keyboard where it went.
    private static func clickInTextField() -> Bool {
        guard let e = NSApp.currentEvent, let w = e.window, let hit = w.contentView?.hitTest(e.locationInWindow) else { return false }
        var v: NSView? = hit
        while let x = v {
            if x is NSTextField || x is NSText { return true }
            v = x.superview
        }
        return false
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
        focus(r)
    }

    private func card(_ r: ZeroKitRequestForm.Request, index: Int) -> some View {
        let editing = Binding<Bool>(get: { typing == r.id }, set: { on in
            if on { typing = r.id } else if typing == r.id { typing = nil }
        })
        return VStack(alignment: .leading, spacing: 8) {
            ZeroKitRequestKicker(request: r, mode: requests.mode(r), agentName: requests.agentName, index: index, total: requests.pending.count,
                                 theme: theme, metrics: metrics)
            if ZeroKitRequestSubject.shows(r, requests, plan: true) {
                ZeroKitRequestSubject(request: r, requests: requests, theme: theme, metrics: metrics,
                                      onOpenPlan: { plan = r.id })
            }
            ZeroKitRequestControls(request: r, requests: requests, theme: theme, metrics: metrics, scrolls: true,
                                   editing: editing)
        }
        .padding(12)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(theme.color(.link).opacity(0.45), lineWidth: 0.9))
        .focusable()
        .focusEffectDisabled()
        .focused($focused, equals: r.id)
        .onTapGesture { if !Self.clickInTextField() { focus(r) } }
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
                settings: .document, showFrameRate: false, contextMenu: nil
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
