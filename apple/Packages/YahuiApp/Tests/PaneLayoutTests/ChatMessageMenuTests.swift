#if os(macOS)
import AppKit
import AppState
import Testing
@testable import ChatHost

/// The chat page's context menu on a message: Copy for the message, then the pane's items; nothing about
/// the message's time, whether or not the page's message carries one.
@MainActor @Suite struct ChatMessageMenuTests {
    private static func rightClick() -> NSEvent {
        NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    @Test func aMessageMenuHasCopyAndThePaneItemsOnly() throws {
        let c = ChatWebController(machineId: "m1", paneId: "p1", model: AppModel(storage: MemoryStorage()))
        let web = try #require(c.webView as? ChatWKWebView)
        let rename = NSMenuItem(title: "Rename", action: nil, keyEquivalent: "")
        rename.identifier = NSUserInterfaceItemIdentifier("yahui.rename")
        web.paneMenu = { [rename] }
        c.receive(["type": "contextMessage", "id": "a1", "role": "agent", "text": "Built it.", "selection": false,
                   "how": "contextmenu", "createdAt": "2026-03-10T10:15:00Z"])
        web.willOpenMenu(NSMenu(), with: Self.rightClick())
        #expect(ChatWKWebView.lastMenu == ["Copy", "-", "Rename"])
    }
}
#endif
