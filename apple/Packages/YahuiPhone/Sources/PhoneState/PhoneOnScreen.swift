import AppState
import Foundation

/// What the iPhone's screens draw as chat (03.03 §8.2; AppState's `OnScreen`): one pane at a time.
public enum PhoneOnScreen {
    /// The pane screen of `workspace` (`PhoneNavigation.workspace`; nil: Home's lists) shows one pane,
    /// as PaneScreen picks it: the workspace's displayed tab's focused pane as this device keeps it
    /// (`WindowState.focusedPane(in:)`; the iPhone does not follow Herdr's zoom). That pane is focused
    /// when it shows its chat; visible is only the sub-agent whose sheet was opened from it
    /// (`AppModel.showSubagent`): the tab pager's neighbours are off screen until a swipe brings one
    /// in, and preloaded panes are not shown. The app in the background (`windowVisible` false):
    /// nothing. Only these are read; not the connection (an unreachable machine's pane still counts:
    /// it is what shows once the machine is back).
    @MainActor public static func of(_ model: AppModel, workspace: WorkspaceRef?) -> OnScreen {
        guard model.window.windowVisible, let ref = workspace, let tab = model.displayedTab(of: ref),
              let pane = model.window.focusedPane(in: tab), let c = model.chatConversation(ref.machineId, pane) else { return .nothing }
        let focused = PreloadTarget(machineId: ref.machineId, conversationId: c)
        let sub = model.chats.subagent(machineId: ref.machineId, paneId: pane).map { PreloadTarget(machineId: ref.machineId, conversationId: $0) }
        return OnScreen(focused: focused, visible: sub.flatMap { $0 == focused ? nil : [$0] } ?? [])
    }

    /// What the app draws as chat: nothing while the lock covers it (`AppLock.showsContent` false:
    /// locked, or its cover while the app is not active), else the iPad's window (`window`) or the
    /// pane screen.
    @MainActor public static func of(_ model: AppModel, lock: AppLock, window: Bool, workspace: WorkspaceRef?) -> OnScreen {
        guard lock.showsContent else { return .nothing }
        return window ? model.windowOnScreen() : of(model, workspace: workspace)
    }

    /// The panes looked at, for `terminal.seen` (AppState's SeenMarks.swift): nothing while the lock covers the
    /// app; the iPad's window (`window`) as the Mac's (`AppModel.windowSeenScope`); else the pane screen's one pane,
    /// the displayed tab's focused pane as this device keeps it, in its chat or its terminal alike. Home's lists
    /// (`workspace` nil) look at no pane.
    @MainActor public static func seenScope(_ model: AppModel, lock: AppLock, window: Bool, workspace: WorkspaceRef?) -> SeenScope? {
        guard lock.showsContent else { return nil }
        if window { return model.windowSeenScope() }
        guard let ref = workspace, let tab = model.displayedTab(of: ref), let pane = model.window.focusedPane(in: tab) else { return nil }
        return model.seenScope(ref.machineId, tab, alone: pane)
    }
}
