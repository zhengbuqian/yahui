import AppState
import Foundation

/// What the iPhone's screens draw as chat (03.03 §8.2; AppState's `OnScreen`): one pane at a time.
public enum PhoneOnScreen {
    /// The pane screen of `workspace` (`PhoneNavigation.workspace`; nil: Home's lists) shows one pane,
    /// as PaneScreen picks it: the workspace's displayed tab's focused pane as this device keeps it
    /// (`WindowState.focusedPane(in:)`; the iPhone does not follow Herdr's zoom). That pane is focused
    /// when it shows its chat; nothing else is visible: the tab pager's neighbours are off screen
    /// until a swipe brings one in, and preloaded panes are not shown. The app in the background
    /// (`windowVisible` false): nothing. Only these are read; not the connection (an unreachable
    /// machine's pane still counts: it is what shows once the machine is back).
    @MainActor public static func of(_ model: AppModel, workspace: WorkspaceRef?) -> OnScreen {
        guard model.window.windowVisible, let ref = workspace, let tab = model.displayedTab(of: ref),
              let pane = model.window.focusedPane(in: tab), let c = model.chatConversation(ref.machineId, pane) else { return .nothing }
        return OnScreen(focused: PreloadTarget(machineId: ref.machineId, conversationId: c), visible: [])
    }
}
