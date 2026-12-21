#if os(macOS)
import AppKit
import AppState
import Synchronization
import Testing
@testable import TerminalKit

@MainActor @Suite("Mac terminal paste", .serialized)
struct TerminalPasteTests {
    @Test func commandVPastesUsingTheInputRoute() async throws {
        let s = try await LinkSurface()
        let window = NSWindow(contentRect: s.view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = s.view
        defer { window.contentView = nil; s.view.close() }
        #expect(window.makeFirstResponder(s.view))
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "v",
            charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("paste probe", forType: .string)

        let writes = Mutex(Data())
        s.view.onWrite = { @Sendable source, data in
            if case .input = source { writes.withLock { $0.append(data) } }
        }
        await s.feed("\u{1b}[?2004h")
        s.view.inputRoute = .encode
        YahuiPasteboard.$scoped.withValue(board.name.rawValue) {
            #expect(s.view.performKeyEquivalent(with: event))
        }
        let expected = Data("\u{1b}[200~paste probe\u{1b}[201~".utf8)
        for _ in 0..<50 {
            if writes.withLock({ $0.count >= expected.count }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(writes.withLock { $0 } == expected)

        s.view.inputRoute = .semantic
        var pastes: [String] = []
        s.view.onSemanticKey = { event in
            if case .paste(let text) = event { pastes.append(text) }
        }
        YahuiPasteboard.$scoped.withValue(board.name.rawValue) {
            #expect(s.view.performKeyEquivalent(with: event))
        }
        #expect(pastes == ["paste probe"])
        #expect(writes.withLock { $0 } == expected)
    }
}
#endif
