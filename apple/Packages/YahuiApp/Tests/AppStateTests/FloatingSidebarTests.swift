import Foundation
import Testing
@testable import AppState

/// Touch, Settings › Appearance › Sidebar › Floating sidebar: off where nothing says otherwise; on, the card lies over
/// the plates whatever the window's width, the tab row gives up its room, and a touch on the detail or a key typed into
/// a pane hides it.
@MainActor @Suite("Floating sidebar")
struct FloatingSidebarTests {
    /// Off by default: a fresh value, appearance saved without the key (by a build before it), a fresh store.
    @Test func offWhereNothingSaysOtherwise() throws {
        #expect(!AppPreferences.Saved().floatingSidebar)
        let json = Data(#"{"showHooks":true}"#.utf8)
        #expect(try !JSONDecoder().decode(AppPreferences.Saved.self, from: json).floatingSidebar)

        let storage = MemoryStorage()
        #expect(!AppPreferences(storage: storage).floatingSidebar)
        storage.set(json, forKey: PreferenceKey.appearance)
        let p = AppPreferences(storage: storage)
        #expect(!p.floatingSidebar && p.showHooks)
    }

    /// A saved on stays on, with the other appearance toggles.
    @Test func aSavedOnStaysOn() throws {
        let json = Data(#"{"floatingSidebar":true}"#.utf8)
        #expect(try JSONDecoder().decode(AppPreferences.Saved.self, from: json).floatingSidebar)

        let storage = MemoryStorage()
        let p = AppPreferences(storage: storage)
        p.floatingSidebar = true
        let again = AppPreferences(storage: storage)
        #expect(again.floatingSidebar && again.groupProjects)
        again.floatingSidebar = false
        #expect(!AppPreferences(storage: storage).floatingSidebar)
    }

    /// Floating whatever the placement; otherwise the placement's form (none yet: over).
    @Test func theForm() {
        #expect(SidebarForm(placement: .beside, floating: false) == .beside)
        #expect(SidebarForm(placement: .over, floating: false) == .over)
        #expect(SidebarForm(placement: nil, floating: false) == .over)
        for p: SidebarPlacement? in [.beside, .over, nil] { #expect(SidebarForm(placement: p, floating: true) == .floating) }
        #expect(!SidebarForm.beside.liesOver && SidebarForm.over.liesOver && SidebarForm.floating.liesOver)
        #expect(SidebarForm.over.passing && !SidebarForm.floating.passing && !SidebarForm.beside.passing)
    }

    /// The plates give up room only beside the card; the tab row only while it floats (an iPad's 320 pt card and its
    /// gap, and the Duo's half of a fold).
    @Test func theRoomEachGivesUp() {
        for room in [328.0, 487.5] {
            #expect(SidebarForm.beside.platesRoom(room) == room && SidebarForm.beside.tabRowRoom(room) == 0)
            #expect(SidebarForm.over.platesRoom(room) == 0 && SidebarForm.over.tabRowRoom(room) == 0)
            #expect(SidebarForm.floating.platesRoom(room) == 0 && SidebarForm.floating.tabRowRoom(room) == room)
        }
    }

    /// An iPad held wide (1376 × 1032): the detail is the whole window less the status bar, the tab row its first 52 pt;
    /// the card with its gap is the first 328 pt, the sidebar's button at the start of the tab row just after it. A touch
    /// on the plates hides it as it begins; one on the tab row as it ends (the row moves back as the card goes).
    @Test func aTouchOnTheDetailOutsideTheCardHides() {
        let detail = PaneGeometry.Rect(x: 0, y: 24, width: 1376, height: 1008)
        let row = PaneGeometry.Rect(x: 0, y: 24, width: 1376, height: 52)
        let card = PaneGeometry.Rect(x: 0, y: 0, width: 328, height: 1032)
        let button = PaneGeometry.Rect(x: 336, y: 32, width: 36, height: 36)
        func hides(_ x: Double, _ y: Double) -> FloatingSidebarHides.When {
            FloatingSidebarHides.touch(x: x, y: y, detail: detail, kept: [card, button], row: row)
        }
        #expect(hides(700, 500) == .now, "a plate")
        #expect(hides(1300, 900) == .now, "the inspector's place")
        #expect(hides(328, 500) == .now, "the card's gap ends where the plates begin")
        #expect(hides(400, 50) == .whenItEnds, "the tab row past the button")
        #expect(hides(1300, 50) == .whenItEnds, "the row's end buttons")
        #expect(hides(100, 500) == .never, "the card")
        #expect(hides(4, 500) == .never, "the card's gap at the window's edge")
        #expect(hides(100, 50) == .never, "the card over the row's start")
        #expect(hides(350, 50) == .never, "the sidebar's button")
        #expect(hides(700, 10) == .never, "above the detail: the status bar")
        #expect(FloatingSidebarHides.touch(x: 400, y: 50, detail: detail, kept: [card], row: nil) == .now, "no row measured")
    }

    /// The Duo held wide: the system's side bar (the window's buttons) is outside the detail, so a touch there keeps
    /// the card.
    @Test func theSystemsSideBarIsNotTheDetail() {
        let detail = PaneGeometry.Rect(x: 84, y: 0, width: 867, height: 669)
        let card = PaneGeometry.Rect(x: 84, y: 0, width: 268, height: 669)
        #expect(FloatingSidebarHides.touch(x: 40, y: 300, detail: detail, kept: [card], row: nil) == .never, "the side bar")
        #expect(FloatingSidebarHides.touch(x: 600, y: 300, detail: detail, kept: [card], row: nil) == .now, "a plate")
        #expect(FloatingSidebarHides.touch(x: 600, y: 300, detail: detail, kept: [], row: nil) == .now, "no card measured yet")
    }

    /// A key typed into a pane hides it; one typed elsewhere (the sidebar's search field), a modifier alone and a
    /// command do not.
    @Test func aKeyTypedIntoAPaneHides() {
        let a = 0x04, escape = 0x29, leftShift = 0xE1, rightCommand = 0xE7, capsLock = 0x39
        #expect(FloatingSidebarHides.key(usage: a, command: false, paneHolds: true))
        #expect(FloatingSidebarHides.key(usage: escape, command: false, paneHolds: true), "Esc goes on to the pane too")
        #expect(!FloatingSidebarHides.key(usage: a, command: false, paneHolds: false), "the search field")
        #expect(!FloatingSidebarHides.key(usage: a, command: true, paneHolds: true), "a command")
        for m in [leftShift, rightCommand, capsLock] { #expect(!FloatingSidebarHides.key(usage: m, command: false, paneHolds: true)) }
    }
}
