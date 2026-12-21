import AppState
import Foundation

/// What the touch message box's composer model takes from the app besides the conversation: the machine's home,
/// the dismissed tasks, the names of the calls that launched tasks, and the sub-agent sheet a task row opens.
extension ZeroKitChatController: SubagentSheetOpener {
    /// Called as the chat's view is updated; the closures are set once.
    func hostComposer() {
        let home = model?.catalog.catalog(machineId)?.home
        if composer.home != home { composer.home = home }
        guard composer.onOpenTask == nil else { return }
        composer.launchName = { [weak self] id in
            guard let self, case .toolCall(let call)? = self.timeline.itemsById[id]?.kind else { return nil }
            return call.summary.isEmpty ? call.name : call.summary
        }
        composer.onOpenTask = { [weak self] child, title, state in
            guard let self else { return }
            let parent = SubagentSheets.shared.stack.first?.parentPaneId ?? self.paneId
            SubagentSheets.shared.open(.init(machineId: self.machineId, parentPaneId: parent, conversationId: child, title: title, state: state),
                                       from: self)
        }
        composer.onTaskState = { child, state in SubagentSheets.shared.setState(child, state) }
        composer.dismissedOf = { [weak self] in
            guard let self, let model = self.model, let conversation = self.session?.conversationId else { return [] }
            return model.chats.dismissedTasks(machineId: self.machineId, conversationId: conversation)
        }
    }

    func subagentSheetClosed(_ conversationId: String) { composer.taskSheetClosed() }
}
