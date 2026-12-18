import AppState
import Foundation
import Testing
@testable import PaneLayout

/// The pane and tab commands while an unplaced terminal is shown over the pane area (`AppModel.peek`): Close
/// Pane and Close Tab close the peek and nothing else; split, rename, maximize, swap, move, mute and hide are off.
@Suite("Peek menu commands") @MainActor
struct PeekMenuTests {
    static let pane = MenuTarget(machineId: "A", workspaceId: "w1", tabId: "t1", paneId: "p1")
    static let tab = MenuTarget(machineId: "A", workspaceId: "w1", tabId: "t1")

    /// `MuteMenuTests.Stub`'s machine with the pane and tab capabilities and a live unplaced terminal x9; w1 shown.
    private func model() async throws -> (AppModel, MuteMenuTests.Stub) {
        let stub = MuteMenuTests.Stub()
        stub.edit {
            $0.runtimes[0].capabilities += ["tab.close", "pane.split", "pane.close", "pane.move", "pane.swap", "pane.rename", "terminal.unplace"]
            $0.terminals.append(TerminalInfo(id: "x9", runtimeId: "r1", label: "logs", live: true))
        }
        let m = AppModel(storage: MemoryStorage())
        m.attach(stub)
        for _ in 0..<100 where m.catalog.catalog("A") == nil { try? await Task.sleep(for: .milliseconds(20)) }
        try #require(m.catalog.catalog("A") != nil, "the catalog arrived")
        m.select(rowId: "workspace:w1")
        try #require(m.displayedTab?.id == "t1")
        return (m, stub)
    }

    private func flatten(_ sections: [[PaneMenuEntry]]) -> [String: Availability] {
        var out: [String: Availability] = [:]
        for e in sections.flatMap({ $0 }) { out[e.id] = e.availability }
        return out
    }

    @Test func closePaneAndCloseTabCloseThePeekOnly() async throws {
        let (m, stub) = try await model()
        #expect(m.entry(.closePane, on: Self.pane).availability == .enabled)
        m.showPeek(terminalId: "x9", machineId: "A")
        try #require(m.peekedTerminal?.id == "x9")
        #expect(m.perform(.closePane, on: m.currentMenuTarget), "⇧⌘W")
        #expect(m.peek == nil)
        m.showPeek(terminalId: "x9", machineId: "A")
        #expect(m.perform(.closeTab, on: m.currentMenuTarget), "⌘W")
        #expect(m.peek == nil)
        m.showPeek(terminalId: "x9", machineId: "A")
        // The menu bar's Tab menu (its own target) and Pane menu (`run`) as well.
        #expect(m.perform(.closeTab, on: Self.tab))
        #expect(m.peek == nil)
        m.showPeek(terminalId: "x9", machineId: "A")
        let tab = try #require(m.displayedTab)
        m.run(.command(.closePane), machineId: "A", tab: tab, paneId: "p1")
        #expect(m.peek == nil)
        for _ in 0..<10 { await Task.yield() }
        #expect(stub.submits.isEmpty && m.dialogs.confirm == nil, "no pane or tab closed, none asked")
        // The peek gone: the commands act on the panes again.
        #expect(m.entry(.closeTab, on: Self.tab).availability == .enabled)
    }

    @Test func whatChangesThePanesUnderThePeekIsOff() async throws {
        let (m, _) = try await model()
        let tab = try #require(m.displayedTab)
        let commands: [ShortcutCommand] = [.splitRight, .splitDown, .toggleMaximize, .swapLeft, .swapRight, .swapUp, .swapDown]
        #expect(m.entry(.splitRight, on: Self.pane).availability == .enabled)
        let before = flatten(m.paneMenu("A", tab: tab, paneId: "p1", maximized: false))
        #expect(before["moveToTab"] == .enabled && before["hidePane"] == .enabled && before["swapWith"] == .enabled)

        m.showPeek(terminalId: "x9", machineId: "A")
        let off = Availability.disabled(L10n.t("availability.peekShown"))
        for c in commands { #expect(m.entry(c, on: m.currentMenuTarget).availability == off, "\(c)") }
        let under = flatten(m.paneMenu("A", tab: tab, paneId: "p1", maximized: false))
        #expect(under["moveToTab"] == off && under["hidePane"] == off && under["swapWith"] == off)
        #expect(under["splitRight"] == off && under["closePane"] == .enabled)
        // Another tab's capsule menu is not under the peek.
        #expect(m.entry(.closeTab, on: MenuTarget(machineId: "A", workspaceId: "w1", tabId: "t2")).availability == .enabled)
        #expect(!m.perform(.splitRight, on: m.currentMenuTarget))
        m.closePeek()
        #expect(m.entry(.splitRight, on: Self.pane).availability == .enabled)
    }

    /// Rename… and Mute Pane would act on the pane under the peek: off there in the pane menu and by their
    /// keys, with the same reason; the peek closed, they act again.
    @Test func renameAndMuteOfThePaneUnderThePeekAreOff() async throws {
        let (m, _) = try await model()
        let tab = try #require(m.displayedTab)
        let before = flatten(m.paneMenu("A", tab: tab, paneId: "p1", maximized: false))
        #expect(before["renamePane"] == .enabled && before["toggleMutePane"] == .enabled)

        m.showPeek(terminalId: "x9", machineId: "A")
        let off = Availability.disabled(L10n.t("availability.peekShown"))
        let under = flatten(m.paneMenu("A", tab: tab, paneId: "p1", maximized: false))
        #expect(under["renamePane"] == off && under["toggleMutePane"] == off, "\(under)")
        #expect(!m.perform(.renamePane, on: m.currentMenuTarget) && m.dialogs.rename == nil, "⌥F2")
        #expect(!m.perform(.toggleMutePane, on: m.currentMenuTarget), "⌃⌘M")

        m.closePeek()
        let after = flatten(m.paneMenu("A", tab: tab, paneId: "p1", maximized: false))
        #expect(after["renamePane"] == .enabled && after["toggleMutePane"] == .enabled)
    }

    /// Swap With and Move to Tab under the peek are drawn as disabled items with the reason, not as submenus
    /// (a disabled submenu in the menu bar is still offered, empty); without the peek they open.
    @Test func theSubmenusUnderThePeekAreDisabledItems() async throws {
        let (m, _) = try await model()
        let tab = try #require(m.displayedTab)
        func entries() -> [String: PaneMenuEntry] {
            Dictionary(m.paneMenu("A", tab: tab, paneId: "p1", maximized: false).flatMap { $0 }.map { ($0.id, $0) },
                       uniquingKeysWith: { a, _ in a })
        }
        let before = entries()
        #expect(before["swapWith"]?.opens != nil && before["moveToTab"]?.opens != nil)
        m.showPeek(terminalId: "x9", machineId: "A")
        let under = entries()
        let off = Availability.disabled(L10n.t("availability.peekShown"))
        for id in ["swapWith", "moveToTab", "hidePane"] {
            #expect(under[id]?.opens == nil && under[id]?.availability == off, "\(id)")
        }
        #expect(under["closePane"]?.availability == .enabled)
    }
}
