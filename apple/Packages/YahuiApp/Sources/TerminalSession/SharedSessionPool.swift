import AppState
import Foundation
import Observation

/// A screen that shows the views of a `SharedSessionPool`: the Mac's and the iPad's window
/// (`Shell`), the iPhone's pane screen.
@MainActor public protocol SessionScreen: AnyObject {
    /// A terminal of the view this screen shows took the keyboard (a click or a tap in it).
    func terminalFocused(_ terminalId: String)
}

/// One session pool that the screens of an app or a window show in turn. On iOS the iPhone's
/// screens and the iPad's window share the app's one pool, and a size-class change swaps them;
/// the Mac's window is the only screen of its pool.
///
/// The screen that displayed last owns the shown view: its terminals' focus goes to that screen,
/// and only that screen hides the view when it leaves. A screen that appears before the other
/// has gone keeps what it shows, whatever order the two report in.
///
/// Views and kept surfaces belong to the client that made them: another client (or none)
/// closes them all, once, whichever screen sees it first.
@MainActor @Observable public final class SharedSessionPool {
    public let pool: TerminalSessionPool
    /// The screen that displayed last (its identity, so that a screen's view of the pool follows it).
    public private(set) var owner: ObjectIdentifier?
    @ObservationIgnored private weak var screen: (any SessionScreen)?
    /// A new client closed every view: the kept surfaces go too (`SurfaceRegistry.dropKept`).
    @ObservationIgnored public var onNewClient: (() -> Void)?
    @ObservationIgnored private var clientId: ObjectIdentifier?

    public init(pool: TerminalSessionPool) { self.pool = pool }

    /// Whether `screen` shows the pool's view.
    public func shows(_ screen: any SessionScreen) -> Bool {
        owner == ObjectIdentifier(screen) && self.screen === screen
    }

    /// The pool's shown view, while `screen` shows it.
    public func current(for screen: any SessionScreen) -> TabTerminalSession? {
        shows(screen) ? pool.current : nil
    }

    /// Follows the app's client: a different one (or none) closes every view and kept surface.
    public func follow(_ client: (any ClientAPI)?) {
        let id = client.map { ObjectIdentifier($0 as AnyObject) }
        guard id != clientId else { return }
        pool.closeAll()
        onNewClient?()
        clientId = id
    }

    /// Shows `tabId`'s view for `screen` (nil: none; a nil client: none, as for a read-only
    /// device); `screen` owns the pool's view from now on.
    @discardableResult
    public func display(for screen: any SessionScreen, client: (any ClientAPI)?, machineId: String?, tabId: String?) -> TabTerminalSession? {
        if !shows(screen) {
            owner = ObjectIdentifier(screen)
            self.screen = screen
        }
        return pool.display(client: client, machineId: machineId, tabId: tabId)
    }

    /// `screen` left or went out of sight: its view is hidden (kept connected) or closed, unless
    /// another screen has displayed since.
    public func leave(_ screen: any SessionScreen) {
        guard shows(screen) else { return }
        pool.display(client: nil, machineId: nil, tabId: nil)
    }

    /// The screen draws none of the tab's terminals (each pane it shows shows its chat): every view
    /// of the tab closes, shown, hidden or still opening, so the runtime's size and focus of the tab
    /// are left to the clients still viewing it (`TerminalSessionPool.closeTab`).
    public func release(machineId: String, tabId: String) {
        pool.closeTab(machineId: machineId, tabId: tabId)
    }

    /// A terminal took the keyboard: the screen that shows it hears of it.
    public func terminalFocused(_ terminalId: String) {
        screen?.terminalFocused(terminalId)
    }
}
