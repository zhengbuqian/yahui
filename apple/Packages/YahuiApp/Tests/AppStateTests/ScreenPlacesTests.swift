import Foundation
import Testing
@testable import AppState

// What the system keeps of the window on an iPhone that folds, as plain values.

@Suite struct ScreenPlacesTests {
    typealias Fold = ScreenPlaces.Fold

    @Test func aScreenThatDoesNotFoldHasNone() {
        let p = ScreenPlaces.none
        #expect(p.sideBar == nil && p.fold == nil && p.hinge == nil && p.division == nil)
        #expect(p.summary() == "none")
    }

    /// Settings › Debug's row: the bar's side and frame, the fold's frame and whether it divides, the hinge.
    @Test func whatWasReadAsShortText() {
        let closed = ScreenPlaces(sideBar: .init(frame: CGRect(x: 382, y: 0, width: 84, height: 678), onRight: true), hinge: .closed)
        #expect(closed.summary() == "bar right 382,0 84×678 · hinge closed")
        let open = ScreenPlaces(sideBar: .init(frame: CGRect(x: 0, y: 24.25, width: 76.04, height: 645), onRight: false),
                                fold: Fold(frame: CGRect(x: 455.5, y: 0, width: 40, height: 669), active: false), hinge: .open)
        #expect(open.summary() == "bar left 0,24.3 76×645 · fold 455.5,0 40×669 does not divide · hinge open")
        #expect(ScreenPlaces(fold: Fold(frame: CGRect(x: -0.01, y: 455.5, width: 669, height: 40), active: true), hinge: .partlyOpen).summary()
                == "fold 0,455.5 669×40 divides · hinge partly open")
        // The system says it has its bar on a side, and no room was read for it.
        #expect(ScreenPlaces(hinge: .closed).summary(systemBarOnRight: true) == "bar right, no room · hinge closed")
        #expect(closed.summary(systemBarOnRight: true) == closed.summary())
    }

    /// Open flat the fold's strip is known, and nothing divides at it; partly open, content divides there.
    @Test func contentDividesOnlyWhileTheDeviceIsPartlyOpen() {
        let strip = CGRect(x: 455.5, y: 0, width: 40, height: 669)
        #expect(ScreenPlaces(fold: Fold(frame: strip, active: false), hinge: .open).division == nil)
        #expect(ScreenPlaces(fold: Fold(frame: strip, active: true), hinge: .partlyOpen).division == Fold(frame: strip, active: true))
    }

    /// The plates' layout takes the dividing fold as a strip along one axis: left and right of an upright fold, above
    /// and below one that lies across; none while nothing divides.
    @Test func theDividingFoldForThePlates() {
        let upright = Fold(frame: CGRect(x: 455.5, y: 0, width: 40, height: 669), active: true)
        #expect(ScreenPlaces(fold: upright).crease == .init(axis: .horizontal, at: 475.5, width: 40))
        let across = Fold(frame: CGRect(x: 0, y: 455.5, width: 669, height: 40), active: true)
        #expect(ScreenPlaces(fold: across).crease == .init(axis: .vertical, at: 475.5, width: 40))
        #expect(ScreenPlaces(fold: Fold(frame: upright.frame, active: false)).crease == nil)
    }

    /// The app's own buttons in the system's bar on a side: down from its top at the system's pitch, in the bar's
    /// middle; none where the bar's room is too small for them.
    @Test func buttonsStackDownTheBarOnASide() {
        let bar = ScreenPlaces.SideBar(frame: CGRect(x: 879, y: 124, width: 48, height: 511), onRight: true)
        #expect(bar.middles(2) == [CGPoint(x: 903, y: 148), CGPoint(x: 903, y: 200)])
        #expect(bar.middles(1) == [CGPoint(x: 903, y: 148)])
        #expect(bar.middles(0) == nil)
        #expect(ScreenPlaces.SideBar(frame: CGRect(x: 879, y: 124, width: 48, height: 90), onRight: true).middles(2) == nil)
        #expect(ScreenPlaces.SideBar(frame: CGRect(x: 879, y: 124, width: 30, height: 511), onRight: true).middles(1) == nil)
    }

    /// Up from the bar's bottom end by the same rule as down from its top.
    @Test func buttonsStackUpFromTheBarsBottom() {
        let bar = ScreenPlaces.SideBar(frame: CGRect(x: 879, y: 124, width: 48, height: 511), onRight: true)
        #expect(bar.bottomMiddles(2) == [CGPoint(x: 903, y: 611), CGPoint(x: 903, y: 559)])
        #expect(bar.bottomMiddles(0) == nil)
        #expect(ScreenPlaces.SideBar(frame: CGRect(x: 879, y: 124, width: 48, height: 90), onRight: true).bottomMiddles(2) == nil)
    }

    /// The window held wide: the sidebar button, Show Inspector and New Tab down from the bar's top, Settings at its
    /// bottom and New Workspace over it; a bar too short for both groups keeps the top one, too short for any keeps none.
    @Test func theWindowsGroupsInTheBar() {
        typealias W = ScreenPlaces.WindowBar
        let bar = ScreenPlaces.SideBar(frame: CGRect(x: 879, y: 124, width: 48, height: 511), onRight: true)
        #expect(W.places(in: bar) == [.sidebar: CGPoint(x: 903, y: 148), .inspector: CGPoint(x: 903, y: 200),
                                      .newTab: CGPoint(x: 903, y: 252),
                                      .settings: CGPoint(x: 903, y: 611), .newWorkspace: CGPoint(x: 903, y: 559)])
        // A fourth button in the top group takes the next slot.
        #expect(W.places(in: bar, top: [.sidebar, .inspector, .newTab, .settings], bottom: [])[.settings] == CGPoint(x: 903, y: 304))
        // Room for the top three (24 + 2 × 52 + 22 = 150) and not for the bottom two a pitch below them.
        let short = ScreenPlaces.SideBar(frame: CGRect(x: 879, y: 124, width: 48, height: 250), onRight: true)
        #expect(Set(W.places(in: short).keys) == [.sidebar, .inspector, .newTab])
        // Room for the bottom two (24 + 52 + 22 = 98) and not the top three: the bottom group alone.
        let low = ScreenPlaces.SideBar(frame: CGRect(x: 879, y: 124, width: 48, height: 100), onRight: true)
        #expect(Set(W.places(in: low).keys) == [.settings, .newWorkspace])
        let tiny = ScreenPlaces.SideBar(frame: CGRect(x: 879, y: 124, width: 48, height: 90), onRight: true)
        #expect(W.places(in: tiny).isEmpty)
        // The top group, which the bar's buttons and the inspector's header both ask: a bar on the right only.
        #expect(W.topPlaces(ScreenPlaces(sideBar: bar)) == [.sidebar: CGPoint(x: 903, y: 148), .inspector: CGPoint(x: 903, y: 200),
                                                            .newTab: CGPoint(x: 903, y: 252)])
        #expect(W.topPlaces(ScreenPlaces(sideBar: ScreenPlaces.SideBar(frame: bar.frame, onRight: false))).isEmpty)
        #expect(W.topPlaces(.none).isEmpty)
        #expect(W.topPlaces(ScreenPlaces(sideBar: tiny)).isEmpty)
    }

    /// The system's room for a bar along the top is a band beside the status items only where it ends inside the safe
    /// area's top inset (the inner screen held tall); where the safe area's top is under the status items (held wide,
    /// an iPad) there is none. Content whose first row is 44 tall under 12 of its own gap begins 68 above the safe
    /// area's top of 82, at 14, so that row's middle is the band's (48).
    @Test func theBandBesideTheStatusItems() {
        typealias Band = ScreenPlaces.TopBand
        let tall = CGRect(x: 16, y: 24, width: 509, height: 48)
        #expect(Band.beside(tall, safeTop: 82) == Band(frame: tall, safeTop: 82))
        #expect(Band.beside(CGRect(x: 16, y: 24, width: 851, height: 48), safeTop: 0) == nil)
        #expect(Band.beside(CGRect(x: 0, y: 24, width: 1032, height: 48), safeTop: 24) == nil)
        #expect(Band.beside(CGRect(x: 16, y: 48, width: 509, height: 0), safeTop: 82) == nil)
        #expect(Band(frame: tall, safeTop: 82).raise(row: 44, above: 12) == 68)
        #expect(ScreenPlaces(topBand: Band(frame: tall, safeTop: 82)).summary() == "top band 16,24 509×48")
    }

    /// Held as a book the fold runs from top to bottom; turned, it runs across.
    @Test func theFoldsDirection() {
        #expect(Fold(frame: CGRect(x: 455.5, y: 0, width: 40, height: 669), active: true).upright)
        #expect(!Fold(frame: CGRect(x: 0, y: 455.5, width: 669, height: 40), active: true).upright)
    }
}
