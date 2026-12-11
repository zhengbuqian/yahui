#if os(iOS)
import AppState
import DesignSystem
import SharedUI
import SwiftUI

// The management dialogs on iPhone and iPad (the Duo laid flat too), one implementation for
// both: the iPad's window presents them all (`managementDialogs`), iPhone Home the same while its
// lists show (`touchDialogs`). Sheets: New Workspace, New Worktree, Open Worktree, the agent
// choice (form sheets on iPad, the agent choice at the medium detent on iPhone). Questions: the
// close confirmations, Remove Worktree and Delete Group as confirmation dialogs at the last touch
// (`TouchConfirmations`); a group's name as an alert with a text field, as a workspace's.

extension View {
    /// The touch management dialogs. `paneDialogs`: the agent choice and the close confirmations
    /// too (iPhone Home leaves them to the pane screen while it shows).
    public func touchDialogs(_ model: AppModel, paneDialogs: Bool) -> some View {
        modifier(TouchDialogs(model: model, paneDialogs: paneDialogs))
    }

    /// The close confirmations alone, as `touchDialogs` asks them (for a screen over the one that
    /// presents the other dialogs, such as the iPhone's pane screen).
    public func touchCloseConfirmations(_ model: AppModel) -> some View {
        modifier(TouchConfirmations(model: model, closes: true, management: false))
    }
}

struct TouchDialogs: ViewModifier {
    let model: AppModel
    let paneDialogs: Bool
    @Environment(\.horizontalSizeClass) private var sizeClass

    func body(content: Content) -> some View {
        let d = model.dialogs
        let wide = sizeClass == .regular
        content
            .sheet(item: Binding(get: { d.newWorkspace }, set: { if $0 == nil { model.cancelNewWorkspace() } })) { _ in
                NewWorkspaceTouchSheet(model: model, wide: wide).yahuiThemeRoot()
            }
            .sheet(item: Binding(get: { d.newWorktree }, set: { if $0 == nil { model.cancelNewWorktree() } })) { _ in
                NewWorktreeTouchSheet(model: model, wide: wide).yahuiThemeRoot()
            }
            .sheet(item: Binding(get: { d.openWorktree }, set: { if $0 == nil { model.cancelOpenWorktree() } })) { _ in
                OpenWorktreeTouchSheet(model: model).yahuiThemeRoot()
            }
            .sheet(item: Binding(get: { paneDialogs ? d.agentPick : nil }, set: { if $0 == nil { model.cancelAgentPick() } })) { f in
                AgentPickTouchSheet(model: model, form: f, wide: wide)
                    .modifier(MediumDetent(on: !wide))
                    .yahuiThemeRoot()
            }
            .modifier(GroupNameAlert(model: model))
            .modifier(TouchConfirmations(model: model, closes: paneDialogs, management: true))
    }
}

/// The iPhone's agent choice: the medium detent (the iPad's is a form sheet).
private struct MediumDetent: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.presentationDetents([.medium]) } else { content }
    }
}

/// New Workspace Group… and Rename Group…: the name in an alert, as a workspace's new name. The
/// primary is off while the name is empty or refused, and a refused name says why. A write the
/// store refuses (a toast says why) asks again.
private struct GroupNameAlert: ViewModifier {
    let model: AppModel
    @State private var dismissed: UUID?

    func body(content: Content) -> some View {
        let s = model.dialogs.groupSheet
        let creating: Bool
        let naming: Bool
        switch s?.kind {
        case .create?: creating = true; naming = true
        case .rename?: creating = false; naming = true
        default: creating = false; naming = false
        }
        let check = s?.nameCheck ?? .empty
        let shown = naming && s?.submitting == false && s?.id != dismissed
        return content
            .alert(L10n.t(creating ? "sheet.group.newTitle" : "sheet.group.renameTitle"),
                   isPresented: Binding(get: { shown }, set: { if !$0, let s { dismissed = s.id } })) {
                TextField(L10n.t("sheet.group.name"),
                          text: Binding(get: { model.dialogs.groupSheet?.draft ?? "" }, set: { model.dialogs.groupSheet?.draft = $0 }))
                    .accessibilityIdentifier("group.name")
                Button(L10n.t(creating ? "sheet.group.create" : "sheet.group.rename")) { Task { await model.submitGroupSheet() } }
                    .disabled(!check.isOK)
                Button(L10n.t("common.cancel"), role: .cancel) { model.cancelGroupSheet() }
            } message: {
                if check == .invalid { Text(L10n.t("sheet.group.invalidName")) }
            }
            .onChange(of: s?.submitting == true) { _, busy in if !busy { dismissed = nil } }
    }
}
#endif
