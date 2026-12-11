import AppState
import SwiftUI

/// A tab's or pane's new name asked in an alert: the iPhone's pane screen,
/// and the iPad's window while it is worked by touch (with a pointer the
/// name is edited in place, as on the Mac). The field, Rename and Cancel;
/// when the name is taken the alert comes back with the reason under its
/// title (`InlineRename.takenError`).
public struct RenameAlert: ViewModifier {
    let model: AppModel
    /// Only renames on this machine (the iPhone's pane screen shows one); nil: any.
    let machineId: String?
    let enabled: Bool
    @State private var shown = false

    public init(model: AppModel, machineId: String? = nil, enabled: Bool = true) {
        self.model = model
        self.machineId = machineId
        self.enabled = enabled
    }

    public func body(content: Content) -> some View {
        let pane = model.dialogs.rename?.object == .pane
        content
            .alert(L10n.t(pane ? "command.renamePane" : "command.renameTab"), isPresented: $shown) {
                TextField(L10n.t(pane ? "rename.placeholder.pane" : "rename.placeholder.tab"),
                          text: Binding(get: { model.dialogs.rename?.draft ?? "" }, set: { model.editRename($0) }))
                    .accessibilityIdentifier("rename.field")
                Button(L10n.t("rename.save")) { Task { await model.commitRename() } }
                Button(L10n.t("common.cancel"), role: .cancel) { model.cancelRename() }
            } message: {
                if let e = model.dialogs.rename?.takenError { Text(e) }
            }
            // Shown while a tab or pane rename waits for its name (again with the reason when the name is taken).
            .onChange(of: ask, initial: true) { _, a in shown = a != nil }
    }

    /// The tab or pane waiting for its new name (not while it is sent): what, which, and why the last one was refused.
    private var ask: String? {
        guard enabled, let r = model.dialogs.rename, r.object != .workspace, !r.submitting,
              machineId == nil || r.machineId == machineId else { return nil }
        return "\(r.object)/\(r.id)/\(r.takenError ?? "")"
    }
}
