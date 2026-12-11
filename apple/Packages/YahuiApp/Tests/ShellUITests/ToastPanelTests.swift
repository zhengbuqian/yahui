#if os(macOS)
import AppKit
import AppState
import PaneLayout
import SwiftUI
import XCTest
@testable import ShellUI

/// The notices at the main window's bottom trailing corner (`ToastPanel`), clicked. The panel
/// never becomes key, so every click in it is a first click, which its buttons ignored: no
/// notice could be dismissed. Two failure notices, each button acting on its own: Copy Details
/// copies and keeps it, Try Again and × dismiss only theirs; with no notice left the panel lets
/// clicks through to the window. The clicks go through the panel's `sendEvent`, at the frames the
/// buttons record; Copy Details writes a private pasteboard.
///
/// An XCTest case, not a Swift Testing one: a button AppKit draws (the link style) tracks the
/// mouse in a loop of its own, and in a Swift Testing run that loop ends the test process (exit 0,
/// the rest of the run unreported). XCTest runs its cases on the main thread before that.
final class ToastPanelTests: XCTestCase {
    @MainActor final class Calls {
        var names: [String] = []
    }

    @MainActor private func pump(_ seconds: Double = 0.8) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// A click (down, up) at the middle of the frame recorded under `id`. The up waits in the event
    /// queue before the down is sent: a button AppKit draws (the link style) tracks the mouse in a
    /// loop of its own that takes the up from there; a button SwiftUI draws leaves it, and it is sent
    /// after the down.
    @MainActor private func click(_ id: String, in panel: NSWindow) throws {
        let f = try XCTUnwrap(DebugFrames.shared.frames[id], "the frame of \(id)")
        // SwiftUI's global frames are top-left in the content view.
        let content = try XCTUnwrap(panel.contentView)
        let point = content.convert(NSPoint(x: f.midX, y: content.isFlipped ? f.midY : content.bounds.height - f.midY), to: nil)
        func event(_ type: NSEvent.EventType, _ pressure: Float) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: pressure))
        }
        let down = try event(.leftMouseDown, 1)
        NSApplication.shared.postEvent(try event(.leftMouseUp, 0), atStart: false)
        panel.sendEvent(down)
        if let up = NSApplication.shared.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
            panel.sendEvent(up)
        }
    }

    @MainActor func testEachButtonActsOnItsOwnNotice() throws {
        DebugFrames.recordsAll = true
        let pasteboard = "local.yahui.test.toasts.\(ProcessInfo.processInfo.processIdentifier)"
        YahuiPasteboard.testName = pasteboard
        defer {
            NSPasteboard(name: NSPasteboard.Name(pasteboard)).releaseGlobally()
            YahuiPasteboard.testName = nil
        }
        let center = ToastCenter()
        center.copy = { Platform.copy($0) }
        let calls = Calls()
        let first = center.show(.error, "Could not move the pane.", actions: [Toast.Action(.tryAgain) { calls.names.append("first") }],
                                details: "pane.move refused")
        let second = center.show(.error, "Could not close the tab.", actions: [Toast.Action(.tryAgain) { calls.names.append("second") }],
                                 details: "tab.close refused")
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        let toasts = ToastPanel()
        toasts.attach(to: window, center: center)
        let panel = try XCTUnwrap(toasts.panel)
        // The test process is never the active app: a panel hidden on deactivation would not show.
        panel.hidesOnDeactivate = false
        defer {
            panel.close()
            window.close()
        }
        pump()
        XCTAssertFalse(panel.ignoresMouseEvents, "notices shown: the panel takes clicks")

        try click("toast-action:\(first):copyDetails", in: panel)
        pump()
        XCTAssertEqual(center.toasts.map(\.id), [first, second], "Copy Details keeps its notice")
        XCTAssertEqual(NSPasteboard.yahui.string(forType: .string), "pane.move refused")
        XCTAssertTrue(calls.names.isEmpty)

        try click("toast-action:\(second):tryAgain", in: panel)
        pump()
        XCTAssertEqual(center.toasts.map(\.id), [first], "Try Again dismisses its own notice only")
        XCTAssertEqual(calls.names, ["second"])

        try click("toast-dismiss:\(first)", in: panel)
        pump()
        XCTAssertTrue(center.toasts.isEmpty, "× dismisses the other")
        XCTAssertEqual(calls.names, ["second"])
        XCTAssertTrue(panel.ignoresMouseEvents, "no notice: the panel lets clicks through")
    }
}
#endif
