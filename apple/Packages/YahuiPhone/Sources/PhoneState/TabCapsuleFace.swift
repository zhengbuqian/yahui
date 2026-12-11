import Foundation

/// What a tab's capsule on the pane screen says: the main line is its shown pane's title (drawn with
/// that pane's agent mark and attention dot), the line under it the tab's title; the connection state,
/// while it is not healthy, takes the second line's place. With no pane to show, the tab's title alone
/// (and the connection state under it). VoiceOver reads the pane's title, then the tab's, then the
/// connection state.
public struct TabCapsuleFace: Equatable, Sendable {
    public var main: String
    public var second: String?
    /// The second line is the connection state (drawn in the attention color).
    public var secondIsConnection: Bool
    /// What VoiceOver reads.
    public var spoken: String

    /// `connection`: the connection state's text, given only for the shown tab and while not healthy.
    public init(paneTitle: String?, tabTitle: String, connection: String?) {
        let pane = paneTitle?.isEmpty == false ? paneTitle : nil
        main = pane ?? tabTitle
        second = connection ?? (pane != nil && !tabTitle.isEmpty ? tabTitle : nil)
        secondIsConnection = connection != nil
        spoken = [pane, tabTitle, connection].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
