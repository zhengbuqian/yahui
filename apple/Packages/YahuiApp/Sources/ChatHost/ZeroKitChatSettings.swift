import AppState
import Foundation

/// The chat settings a ZeroKit chat draws by (Settings › Appearance › Chat), as every host passes them: read from the
/// preferences in the host's view body, so a change in Settings reaches an open chat.
public struct ZeroKitChatSettings: Equatable, Sendable {
    public var showMessageTimes = false
    public var showCopyFinal = false
    public var showUnrenderable = false
    public var showHooks = false
    public var dimCompacted = true
    public var autoDismissTasks = false

    public init() {}

    @MainActor public init(_ preferences: AppPreferences) {
        showMessageTimes = preferences.showMessageTimes
        showCopyFinal = preferences.showCopyFinal
        showUnrenderable = preferences.showUnrenderable
        showHooks = preferences.showHooks
        dimCompacted = preferences.dimCompacted
        autoDismissTasks = preferences.autoDismissTasks
    }

    /// A document read in a chat's view (a plan): drawn by none of the conversation's settings.
    public static let document: ZeroKitChatSettings = {
        var s = ZeroKitChatSettings()
        s.dimCompacted = false
        return s
    }()

    /// A sub-agent's conversation shows no task strip: nothing of it is dismissed.
    public var forSubagent: ZeroKitChatSettings {
        var s = self
        s.autoDismissTasks = false
        return s
    }

    /// Sets them on `controller`, after its session is attached (dismissing finished tasks reads the conversation);
    /// true when one that changes what is drawn changed.
    @MainActor @discardableResult
    func apply(to controller: ZeroKitChatController) -> Bool {
        let changed = controller.showMessageTimes != showMessageTimes || controller.showCopyFinal != showCopyFinal
            || controller.showUnrenderable != showUnrenderable || controller.showHooks != showHooks
            || controller.dimCompacted != dimCompacted
        controller.showMessageTimes = showMessageTimes
        controller.showCopyFinal = showCopyFinal
        controller.showUnrenderable = showUnrenderable
        controller.showHooks = showHooks
        controller.dimCompacted = dimCompacted
        controller.autoDismissTasks = autoDismissTasks
        return changed
    }
}
