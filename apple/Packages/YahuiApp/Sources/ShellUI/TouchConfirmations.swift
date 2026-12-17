#if os(iOS)
import AppState
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

// The questions the window asks by touch (iPhone, iPad, the Duo laid flat): the close
// confirmations (workspace, group, tab, other tabs, pane, ending a terminal), the jump to a Herdr
// address in a chat message (Jump, Jump without asking again), Remove Worktree and Delete Group, each as the system's confirmation dialog coming from where the finger last touched
// (the menu item, the swipe action, the control that asked; `DialogAnchor`); asked by a shortcut,
// it stands in the middle. Tapping outside, Cancel and Esc cancel. The text is recomputed from the
// catalog on every revision; a question whose target is gone goes with it. A question that fails
// (Remove Worktree with uncommitted changes, a group the store refused) is asked again.

/// One question: what it says and what each answer does.
struct TouchAsk {
    /// Changes when the question does (an escalated Remove Worktree is a new question).
    let id: String
    let title: String
    let message: String
    let primary: String
    /// Keep Terminals Running (the runtime's `:keep` option).
    let keep: String?
    /// The answer is being submitted: the dialog is away.
    let busy: Bool
    let confirm: () -> Void
    let keepAction: () -> Void
    let cancel: () -> Void
    /// The primary is destructive (a close); false: a plain answer (a jump).
    var destructive = true
    /// A second answer after the primary (Jump, Don't Ask Again).
    var also: String?
    var alsoAction: () -> Void = {}

    /// The question the model holds now. `closes`: the close confirmations and the jump; `management`: Remove
    /// Worktree and Delete Group.
    @MainActor static func current(_ model: AppModel, closes: Bool, management: Bool) -> TouchAsk? {
        let d = model.dialogs
        if closes, let conf = d.confirm, let c = model.content(of: conf) {
            return TouchAsk(id: "close:\(conf.id)", title: c.title, message: c.message, primary: c.primary, keep: c.keep, busy: false,
                            confirm: { Task { await model.confirmAlert(conf) } },
                            keepAction: { Task { await model.confirmAlert(conf, keep: true) } },
                            cancel: { model.cancelAlert() })
        }
        if closes, let j = d.herdrJump {
            return TouchAsk(id: "herdrJump:\(j.id)", title: L10n.t("herdrLink.title"), message: j.message, primary: L10n.t("herdrLink.jump"),
                            keep: nil, busy: false, confirm: { model.confirmHerdrJump() }, keepAction: {}, cancel: { model.cancelHerdrJump() },
                            destructive: false, also: L10n.t("herdrLink.jumpDontAskAgain"),
                            alsoAction: { model.confirmHerdrJump(dontAskAgain: true) })
        }
        guard management else { return nil }
        if let a = d.removeWorktree, let c = model.content(of: a) {
            let message = [c.message, a.error].compactMap { $0 }.joined(separator: "\n")
            return TouchAsk(id: "removeWorktree:\(a.workspaceId):\(a.path ?? ""):\(a.isDirty)", title: c.title, message: message,
                            primary: c.primary, keep: nil, busy: a.submitting,
                            confirm: { Task { await model.submitRemoveWorktree() } }, keepAction: {},
                            cancel: { model.cancelRemoveWorktree() })
        }
        if let s = d.groupSheet, case .delete(let g) = s.kind {
            return TouchAsk(id: "groupDelete:\(s.id)", title: L10n.t("alert.groupDelete.title", g.name),
                            message: L10n.t("alert.groupDelete.message"), primary: L10n.t("alert.groupDelete.confirm"), keep: nil,
                            busy: s.submitting, confirm: { Task { await model.submitGroupSheet() } }, keepAction: {},
                            cancel: { model.cancelGroupSheet() })
        }
        return nil
    }
}

/// Presents `TouchAsk.current` as a confirmation dialog at the last touch.
struct TouchConfirmations: ViewModifier {
    let model: AppModel
    let closes: Bool
    let management: Bool
    @State private var touches = TouchLog()
    /// The question the anchor was taken for, and the point (nil: the middle).
    @State private var anchorId: String?
    @State private var anchor: CGPoint?
    /// Dismissed by the system (an answer, a tap outside): not shown again until it changes.
    @State private var dismissed: String?
    /// Answered with its primary or Keep: no cancel follows the dismissal.
    @State private var answered: String?

    func body(content: Content) -> some View {
        let ask = TouchAsk.current(model, closes: closes, management: management)
        let shown = ask.map { !$0.busy && $0.id == anchorId && $0.id != dismissed } ?? false
        content
            .background(TouchRecorder(log: touches).allowsHitTesting(false))
            .overlay {
                GeometryReader { g in
                    // The dialog on the 1-point view itself (`position` fills the parent: the
                    // dialog would come from the whole window).
                    Color.clear
                        .frame(width: 1, height: 1)
                        .confirmationDialog(ask?.title ?? "", isPresented: Binding(get: { shown }, set: { if !$0, let ask { systemDismissed(ask) } }),
                                            titleVisibility: .visible, presenting: ask) { a in
                            if let keep = a.keep {
                                Button(keep) { answered = a.id; a.keepAction() }
                                    .accessibilityIdentifier("confirm.keep")
                            }
                            Button(a.primary, role: a.destructive ? .destructive : nil) { answered = a.id; a.confirm() }
                                .accessibilityIdentifier("confirm.primary")
                            if let also = a.also {
                                Button(also) { answered = a.id; a.alsoAction() }
                                    .accessibilityIdentifier("confirm.also")
                            }
                            Button(L10n.t("common.cancel"), role: .cancel) { answered = a.id; a.cancel() }
                                .accessibilityIdentifier("confirm.cancel")
                        } message: { a in
                            if !a.message.isEmpty { Text(a.message) }
                        }
                        .position(anchor ?? CGPoint(x: g.size.width / 2, y: g.size.height / 2))
                        .onChange(of: ask?.id, initial: true) { _, id in
                            // A new question (the same target asked again too) starts unanswered.
                            dismissed = nil; answered = nil
                            guard let id else { anchorId = nil; anchor = nil; return }
                            anchor = DialogAnchor.point(touch: touches.point, touchedAt: touches.time,
                                                        askedAt: ProcessInfo.processInfo.systemUptime, in: g.size)
                            anchorId = id
                        }
                }
                .allowsHitTesting(false)
            }
            // A failed answer: the question again.
            .onChange(of: ask?.busy == true) { _, busy in if !busy { dismissed = nil; answered = nil } }
    }

    /// The system dismissed the dialog. A dismissal no button answered (none of them ran shortly
    /// after) cancels the question.
    private func systemDismissed(_ ask: TouchAsk) {
        dismissed = ask.id
        let id = ask.id
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            guard answered != id, dismissed == id, let now = TouchAsk.current(model, closes: closes, management: management), now.id == id, !now.busy else { return }
            now.cancel()
        }
    }
}

/// Where the finger last touched the window, in the recorder's own space.
final class TouchLog {
    var point: CGPoint?
    /// The touch's timestamp (the system's uptime).
    var time: TimeInterval?
}

/// Records every touch on its window (never recognizes, cancels and delays nothing) in its own
/// coordinates: the view it backs is the dialog host's content, so the point is in that space.
struct TouchRecorder: UIViewRepresentable {
    let log: TouchLog

    func makeUIView(context: Context) -> RecorderView {
        let v = RecorderView()
        v.isUserInteractionEnabled = false
        v.log = log
        return v
    }

    func updateUIView(_ v: RecorderView, context: Context) { v.log = log }

    static func dismantleUIView(_ v: RecorderView, coordinator: ()) { v.detach() }

    final class RecorderView: UIView {
        var log: TouchLog?
        private var spy: TouchSpy?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard let window else { return }
            let s = TouchSpy { [weak self] touch in
                guard let self, let log = self.log else { return }
                log.point = touch.location(in: self)
                log.time = touch.timestamp
            }
            window.addGestureRecognizer(s)
            spy = s
        }

        func detach() {
            if let spy { spy.view?.removeGestureRecognizer(spy) }
            spy = nil
        }
    }
}

/// A recognizer that only watches: it fails when the touches end.
final class TouchSpy: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private let seen: @MainActor (UITouch) -> Void

    init(seen: @escaping @MainActor (UITouch) -> Void) {
        self.seen = seen
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let t = touches.first { seen(t) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let t = touches.first { seen(t) }
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .failed
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
#endif
