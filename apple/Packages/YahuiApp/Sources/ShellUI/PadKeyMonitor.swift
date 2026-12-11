#if os(iOS)
import AppState
import PaneLayout
import UIKit

/// The iPad's shortcuts, run by the app itself: every command the menu bar shows with a shortcut
/// (`ShortcutCommand.padShortcuts`), matched on the key presses as the application receives them, before any
/// view sees them, as the Mac's key monitor does. The system's menu bar showed the Pane menu's ⌥⌘ arrows
/// enabled and never ran them; key commands of the application's own, the same keys, ran from some views and
/// not from a terminal or a chat page holding the keyboard (asked whether they could run, never sent). A press
/// whose command is enabled runs it through the menu bar's dispatch (`Shell.perform`) on the window shown
/// (`target`), and neither the press nor its release reaches a view; any other press goes on as it came. The
/// menu bar still lists the shortcuts.
@MainActor public enum PadKeyMonitor {
    /// The window whose shortcuts run: set by the iPad's window while it is shown. The iPhone's layout
    /// sets none, so it has no shortcuts.
    public static var target: ShellMenuTarget? { didSet { _ = installed } }

    /// The keys (HID usages) whose press ran a command, until they are released.
    private static var taken: Set<Int> = []

    /// Whether `event` stops here: the press of an enabled shortcut (its command run), or its release.
    static func take(_ event: UIPressesEvent) -> Bool {
        var took = false
        for press in event.allPresses {
            guard let key = press.key else { continue }
            let usage = key.keyCode.rawValue
            switch press.phase {
            case .began:
                guard let c = command(key) else { continue }
                run(c)
                taken.insert(usage)
                took = true
            case .ended, .cancelled:
                if taken.remove(usage) != nil { took = true }
            default:
                break
            }
        }
        return took
    }

    /// The enabled shortcut `key` is, on the user's chords; Settings… is the menu bar's own item.
    private static func command(_ key: UIKey) -> ShortcutCommand? {
        guard let target, !ShortcutRecording.shared.isRecording,
              let pressed = KeyChord(hidUsage: key.keyCode.rawValue, characters: key.charactersIgnoringModifiers,
                                     modifiers: modifiers(key.modifierFlags)) else { return nil }
        let model = target.shell.model
        guard let c = ShortcutCommand.padShortcut(pressed, { model.shortcuts.chord($0) }) else { return nil }
        return c == .settings || target.shell.entry(c).availability.isEnabled ? c : nil
    }

    private static func run(_ c: ShortcutCommand) {
        guard let target else { return }
        if c == .settings { target.openSettings(); return }
        let ran = target.shell.perform(c)
        DebugFrames.shared.event("shortcut \(target.shell.model.shortcuts.chord(c)?.display ?? "") \(c.rawValue) \(ran ? "ran" : "disabled") (key monitor)")
    }

    static func modifiers(_ flags: UIKeyModifierFlags) -> KeyChord.Modifiers {
        var m: KeyChord.Modifiers = []
        if flags.contains(.control) { m.insert(.control) }
        if flags.contains(.alternate) { m.insert(.option) }
        if flags.contains(.shift) { m.insert(.shift) }
        if flags.contains(.command) { m.insert(.command) }
        return m
    }

    /// Puts the monitor in the application's event dispatch, once. The App lifecycle creates SwiftUI's own
    /// `UIApplication` subclass and ignores Info.plist's `NSPrincipalClass`, so `UIApplication`'s
    /// `sendEvent(_:)` is exchanged for the one below.
    private static let installed: Void = {
        let cls: AnyClass = UIApplication.self
        guard let o = class_getInstanceMethod(cls, #selector(UIApplication.sendEvent(_:))),
              let r = class_getInstanceMethod(cls, #selector(UIApplication.yahuiSendEvent(_:))) else { return }
        method_exchangeImplementations(o, r)
    }()
}

extension UIApplication {
    /// After the exchange, `sendEvent(_:)`: a shortcut's key press stops at the monitor. (Here `yahuiSendEvent`
    /// names the original.)
    @objc fileprivate func yahuiSendEvent(_ event: UIEvent) {
        if let presses = event as? UIPressesEvent, PadKeyMonitor.take(presses) { return }
        self.yahuiSendEvent(event)
    }
}
#endif
