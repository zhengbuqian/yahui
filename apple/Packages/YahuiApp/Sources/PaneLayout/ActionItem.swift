#if os(macOS)
import AppKit
#else
import UIKit
#endif
import AppState
import SwiftUI

extension KeyChord {
    /// SwiftUI's shortcut for this chord (F2 is AppKit's function-key character).
    public var keyboardShortcut: KeyboardShortcut {
        KeyboardShortcut(keyEquivalent, modifiers: eventModifiers)
    }

    public var keyEquivalent: KeyEquivalent {
        switch special {
        case .upArrow: .upArrow
        case .downArrow: .downArrow
        case .leftArrow: .leftArrow
        case .rightArrow: .rightArrow
        case .escape: .escape
        case .delete: .delete
        case .deleteForward: .deleteForward
        case .home: .home
        case .end: .end
        case .pageUp: .pageUp
        case .pageDown: .pageDown
        case .tab: .tab
        case .space: .space
        case .return: .return
        #if os(macOS)
        case .f2: KeyEquivalent(Character(UnicodeScalar(UInt32(NSF2FunctionKey))!))
        #else
        case .f2: KeyEquivalent(Character(UnicodeScalar(UInt32(0xF705))!))
        #endif
        case nil: KeyEquivalent(Character(key))
        }
    }

    var eventModifiers: EventModifiers {
        var r: EventModifiers = []
        if modifiers.contains(.control) { r.insert(.control) }
        if modifiers.contains(.option) { r.insert(.option) }
        if modifiers.contains(.shift) { r.insert(.shift) }
        if modifiers.contains(.command) { r.insert(.command) }
        return r
    }

    #if os(macOS)
    /// The chord an AppKit key event makes (Settings › Shortcuts recording, aliases).
    public init?(event: NSEvent) {
        var m: Modifiers = []
        let f = event.modifierFlags
        if f.contains(.control) { m.insert(.control) }
        if f.contains(.option) { m.insert(.option) }
        if f.contains(.shift) { m.insert(.shift) }
        if f.contains(.command) { m.insert(.command) }
        if let s = Special(keyCode: event.keyCode) {
            self.init(s, m)
        } else if let c = event.characters(byApplyingModifiers: []), c.count == 1,
                  let scalar = c.unicodeScalars.first, !CharacterSet.controlCharacters.contains(scalar) {
            self.init(c, m)
        } else {
            return nil
        }
    }
    #endif
}

/// One menu entry from the shared registry (menu bar, context menus and
/// Settings › Shortcuts show the same title and shortcut): hidden when the
/// runtime lacks the capability, disabled with the reason for transient
/// reasons (on the Mac its help tag; on the iPad and iPhone, which have no
/// tooltips by touch, the item's subtitle). On the iPad and iPhone it shows
/// its symbol; in their context and ••• menus no shortcut
/// (`menuShowsShortcuts`).
public struct ActionItem: View {
    let title: String
    let symbol: String?
    let availability: Availability
    let shortcut: KeyChord?
    let role: ButtonRole?
    let action: () -> Void
    @Environment(\.menuShowsShortcuts) private var showsShortcuts

    public init(_ title: String, _ availability: Availability, symbol: String? = nil, shortcut: KeyChord? = nil,
                role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.availability = availability; self.shortcut = shortcut
        self.role = role; self.action = action
    }

    /// A registry command: its title, symbol and the user's shortcut.
    public init(_ command: ShortcutCommand, _ store: ShortcutStore, _ availability: Availability, title: String? = nil,
                symbol: String? = nil, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.init(title ?? command.title, availability, symbol: symbol ?? command.symbol, shortcut: store.chord(command),
                  role: role, action: action)
    }

    public var body: some View {
        if !availability.isHidden {
            Button(role: role) {
                DebugFrames.shared.event("action \(title)")
                action()
            } label: {
                MenuItemLabel(title, symbol: symbol, reason: availability.isEnabled ? nil : availability.reason)
            }
                .disabled(!availability.isEnabled)
                .help(availability.reason ?? "")
                .modifier(OptionalShortcut(chord: showsShortcuts ? shortcut : nil))
        }
    }
}

/// A menu item's or submenu's label: the title, with its symbol on the iPad
/// and iPhone. There a disabled item's `reason` is its subtitle (no tooltips
/// by touch); the Mac shows it as the help tag (`ActionItem`).
public struct MenuItemLabel: View {
    let title: String
    let symbol: String?
    let reason: String?

    public init(_ title: String, symbol: String?, reason: String? = nil) {
        self.title = title; self.symbol = symbol; self.reason = reason
    }

    public var body: some View {
        #if os(iOS)
        // A system menu takes the label's first text (or label) as the title and a second text as the subtitle.
        if let symbol {
            Label(title, systemImage: symbol)
        } else {
            Text(title)
        }
        if let reason { Text(reason) }
        #else
        Text(title)
        #endif
    }
}

extension EnvironmentValues {
    /// Menu items show their shortcut. The touch app's root sets false: its context and ••• menus
    /// show no shortcuts; the iPad's menu bar (a scene's commands, outside that root) keeps them.
    @Entry public var menuShowsShortcuts = true
}

struct OptionalShortcut: ViewModifier {
    let chord: KeyChord?
    func body(content: Content) -> some View {
        if let chord { content.keyboardShortcut(chord.keyboardShortcut) } else { content }
    }
}
