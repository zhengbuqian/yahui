// The pasteboard Yahui copies to and pastes from. In the walkthrough (debug, the app started with
// its control socket) it is a private named pasteboard, so the tests never read the general one:
// reading it can pull in another device's clipboard (Universal Clipboard) and macOS then shows a
// "Pasting from …" banner over the window being photographed, and the user's own clipboard stays untouched.
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

#if os(macOS) || os(iOS)
public enum YahuiPasteboard {
    /// The private pasteboard's name in the debug test mode; nil: the general pasteboard.
    nonisolated(unsafe) public static var testName: String?
    /// A private pasteboard's name for the work of one task and the tasks it starts (`$scoped.withValue`), before
    /// `testName`: tests that run side by side in one process each copy to their own.
    @TaskLocal public static var scoped: String?

    /// Puts `text` on the pasteboard as its only content.
    @MainActor public static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.yahui.clearContents()
        NSPasteboard.yahui.setString(text, forType: .string)
        #else
        if let name = scoped ?? testName, let named = UIPasteboard(name: UIPasteboard.Name(name), create: true) {
            named.string = text
        } else {
            UIPasteboard.general.string = text
        }
        #endif
    }

    /// Puts `text` on the pasteboard with `html` beside it: an editor that keeps formatting reads the HTML, a plain
    /// one the text.
    @MainActor public static func copy(_ text: String, html: String) {
        #if os(macOS)
        let board = NSPasteboard.yahui
        board.clearContents()
        board.declareTypes([.string, .html], owner: nil)
        board.setString(text, forType: .string)
        board.setString(html, forType: .html)
        #else
        let item: [String: Any] = ["public.utf8-plain-text": text, "public.html": html]
        if let name = scoped ?? testName, let named = UIPasteboard(name: UIPasteboard.Name(name), create: true) {
            named.items = [item]
        } else {
            UIPasteboard.general.items = [item]
        }
        #endif
    }
}
#endif

#if os(macOS)
public extension NSPasteboard {
    /// The general pasteboard, or the test one (`YahuiPasteboard.scoped`, else `YahuiPasteboard.testName`).
    static var yahui: NSPasteboard {
        (YahuiPasteboard.scoped ?? YahuiPasteboard.testName).map { NSPasteboard(name: .init($0)) } ?? .general
    }
}
#endif
