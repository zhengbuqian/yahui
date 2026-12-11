import Foundation
import Testing
@testable import AppState

// The pinch on a plate (maximize and restore with two fingers): the plate goes with the fingers'
// scale, completes past half way or on a flick, springs back otherwise, is caught by a pinch during its
// spring, gives a little when it cannot change, and is held where it arrived until the catalog shows
// Herdr's zoom. Travel 2: fingers twice as far apart take a plate all the way.

@Suite struct PinchMotionTests {
    /// The scale that shows `progress` from a plate at its place (travel 2).
    func scale(_ progress: Double) -> Double { pow(2, progress) }

    /// The scale velocity of a pinch moving the plate at `v` progress per second at `scale`.
    func scaleVelocity(_ v: Double, at scale: Double) -> Double { v * scale * Foundation.log(2) }

    /// Frames of the spring, 1/60 s each, until it arrives: where.
    @discardableResult
    func settle(_ m: inout PinchMotion) -> PinchMotion.Side? {
        for _ in 0..<600 {
            if let side = m.step(dt: 1.0 / 60) { return side }
        }
        return nil
    }

    func pinch(from start: PinchMotion.Side = .layout, resists: Bool = false) -> PinchMotion {
        var m = PinchMotion()
        m.begin(start: start, travel: 2, resists: resists)
        return m
    }

    @Test func theTravelIsHowMuchThePlateGrowsWithinItsRange() {
        #expect(PinchMotion.travel(from: (500, 700), to: (1000, 700)) == 2, "a half-width plate: twice as wide")
        #expect(PinchMotion.travel(from: (500, 350), to: (1000, 700)) == 2, "a quarter: both sides twice")
        #expect(PinchMotion.travel(from: (1000, 700), to: (500, 700)) == 2, "the same both ways")
        #expect(PinchMotion.travel(from: (100, 700), to: (1000, 700)) == PinchMotion.travelRange.upperBound)
        #expect(PinchMotion.travel(from: (950, 700), to: (1000, 700)) == PinchMotion.travelRange.lowerBound)
    }

    @Test func theProgressFollowsTheFingersAndTurnsBack() {
        var m = pinch()
        #expect(m.phase == .tracking && m.progress == 0)
        m.change(scale: scale(0.25))
        #expect(abs(m.progress - 0.25) < 1e-9)
        m.change(scale: scale(0.8))
        #expect(abs(m.progress - 0.8) < 1e-9)
        // Back on the way, without lifting.
        m.change(scale: scale(0.1))
        #expect(abs(m.progress - 0.1) < 1e-9)
        // Past either end it is rubber-banded, never further than the overshoot.
        m.change(scale: 8)
        #expect(m.progress > 1 && m.progress < 1 + PinchMotion.overshoot)
        m.change(scale: 0.25)
        #expect(m.progress < 0 && m.progress > -PinchMotion.overshoot)
    }

    @Test func pastHalfWayItCompletes() {
        var m = pinch()
        m.change(scale: scale(0.6))
        #expect(m.end(scale: scale(0.6), scaleVelocity: 0) == .alone)
        #expect(m.settling)
        #expect(settle(&m) == .alone)
        #expect(m.progress == 1 && m.isIdle)
    }

    @Test func shortOfHalfWayItSpringsBack() {
        var m = pinch()
        m.change(scale: scale(0.3))
        #expect(m.end(scale: scale(0.3), scaleVelocity: 0) == .layout)
        #expect(settle(&m) == .layout)
        #expect(m.progress == 0)
    }

    @Test func aPinchTurnedBackSpringsBack() {
        var m = pinch()
        m.change(scale: scale(0.8))
        m.change(scale: scale(0.2))
        #expect(m.end(scale: scale(0.2), scaleVelocity: 0) == .layout)
    }

    @Test func theReleaseSpeedCountsAndAFlickCompletesAShortPinch() {
        // 0.4 of the way, still spreading at 0.6 a second: past half way within the projection.
        var a = pinch()
        a.change(scale: scale(0.4))
        #expect(a.end(scale: scale(0.4), scaleVelocity: scaleVelocity(0.6, at: scale(0.4))) == .alone)
        // A tenth of the way, spreading fast: a flick.
        var b = pinch()
        b.change(scale: scale(0.1))
        #expect(b.end(scale: scale(0.1), scaleVelocity: scaleVelocity(PinchMotion.flick * 2, at: scale(0.1))) == .alone)
        // Barely moved: no flick, however fast.
        var c = pinch()
        c.change(scale: scale(0.01))
        #expect(c.end(scale: scale(0.01), scaleVelocity: scaleVelocity(PinchMotion.flick * 1.2, at: scale(0.01))) == .layout)
        // Most of the way, closing fast: back.
        var d = pinch()
        d.change(scale: scale(0.9))
        d.change(scale: scale(0.7))
        #expect(d.end(scale: scale(0.7), scaleVelocity: scaleVelocity(-PinchMotion.flick * 3, at: scale(0.7))) == .layout)
    }

    @Test func aSmallSlowPinchLeavesTheLayout() {
        // What the UI test does on the iPad's split tab: a 1.15 pinch at 0.3 a second.
        var m = PinchMotion()
        m.begin(start: .layout, travel: PinchMotion.travel(from: (500, 700), to: (1000, 700)), resists: false)
        m.change(scale: 1.15)
        #expect(m.end(scale: 1.15, scaleVelocity: 0.3) == .layout)
    }

    @Test func aPinchInOnAMaximizedPlateRestoresIt() {
        var m = pinch(from: .alone)
        #expect(m.progress == 1)
        m.change(scale: scale(-0.7))
        #expect(abs(m.progress - 0.3) < 1e-9)
        #expect(m.end(scale: scale(-0.7), scaleVelocity: 0) == .layout)
        #expect(settle(&m) == .layout)
        // A pinch out on it: past the end, rubber-banded, and back.
        var n = pinch(from: .alone)
        n.change(scale: 3)
        #expect(n.progress > 1 && n.progress < 1 + PinchMotion.overshoot)
        #expect(n.end(scale: 3, scaleVelocity: 4) == .alone)
    }

    @Test func aPinchDuringTheSpringCatchesItWhereItIs() {
        var m = pinch()
        m.change(scale: scale(0.6))
        m.end(scale: scale(0.6), scaleVelocity: scaleVelocity(1, at: scale(0.6)))
        for _ in 0..<4 { _ = m.step(dt: 1.0 / 60) }
        let caught = m.progress
        m.begin(start: .alone, travel: 3, resists: false)
        #expect(m.catches == 1 && m.phase == .tracking)
        #expect(m.progress == caught, "no jump")
        #expect(m.start == .layout && m.travel == 2, "the pinch's start and travel stay")
        m.change(scale: 1)
        #expect(abs(m.progress - caught) < 1e-9)
        // Turned back: it goes back to its place.
        m.change(scale: scale(-0.5))
        #expect(abs(m.progress - (caught - 0.5)) < 1e-9)
        #expect(m.end(scale: scale(-0.5), scaleVelocity: 0) == .layout)
    }

    @Test func aPlateThatCannotChangeOnlyGives() {
        var m = pinch(resists: true)
        m.change(scale: 8)
        #expect(m.progress > 0 && m.progress < PinchMotion.give)
        // However far and fast: back.
        #expect(m.end(scale: 8, scaleVelocity: 20) == .layout)
        #expect(settle(&m) == .layout)
        #expect(m.progress == 0)
        var n = pinch(from: .alone, resists: true)
        n.change(scale: 0.2)
        #expect(n.progress < 1 && n.progress > 1 - PinchMotion.give)
        #expect(n.end(scale: 0.2, scaleVelocity: -20) == .alone)
    }

    @Test func aChangeRefusedOnArrivalTakesThePlateBack() {
        var m = pinch(from: .alone)
        m.change(scale: scale(-0.9))
        m.end(scale: scale(-0.9), scaleVelocity: 0)
        #expect(settle(&m) == .layout)
        m.hold(at: .layout)
        m.fail()
        #expect(m.phase == .settling(to: .alone))
        #expect(settle(&m) == .alone)
        #expect(m.progress == 1)
    }

    @Test func aCancelledPinchGoesBack() {
        var m = pinch()
        m.change(scale: scale(0.9))
        m.cancel()
        #expect(m.phase == .settling(to: .layout))
        #expect(settle(&m) == .layout)
    }

    @Test func withReduceMotionNothingFollowsAndACompletedPinchIsThereAtOnce() {
        var m = PinchMotion()
        m.reduceMotion = true
        m.begin(start: .layout, travel: 2, resists: false)
        m.change(scale: 3)
        #expect(m.progress == 0, "nothing follows the fingers")
        #expect(m.end(scale: 3, scaleVelocity: 0) == .alone)
        #expect(m.progress == 1)
        #expect(m.step(dt: 0) == .alone)
        var n = PinchMotion()
        n.reduceMotion = true
        n.begin(start: .layout, travel: 2, resists: false)
        n.change(scale: 1.2)
        #expect(n.end(scale: 1.2, scaleVelocity: 0) == .layout)
        #expect(n.progress == 0 && n.step(dt: 0) == .layout)
    }

    @Test func whatAPinchDoesFollowsMaximizesAvailability() {
        #expect(PinchStart(.hidden) == .ignored, "a one-pane tab: nothing")
        #expect(PinchStart(.disabled("mac is offline")) == .resists("mac is offline"))
        #expect(PinchStart(.enabled) == .moves)
    }
}

/// What the pinch makes when it completes: shown at once, the window's own maximize and Herdr's zoom
/// alike (the zoom's command goes once the plates are at rest, `LayoutChangeTests`).
@Suite("Maximize by pinch") @MainActor
struct PinchMaximizeTests {
    @Test func aChatPaneIsMaximizedAtOnce() async {
        let c = zoomClient()
        let m = await zoomModel(c)
        #expect(m.toggleMaximize("m1", "p2") == nil)
        #expect(m.shownAlone(in: m.displayedTab!) == "p2")
    }

    @Test func aTerminalPaneZoomsAndShowsAtOnce() async {
        let c = zoomClient()
        let m = await zoomModel(c)
        let trip = m.toggleMaximize("m1", "p1")
        #expect(trip != nil)
        #expect(m.shownAlone(in: m.displayedTab!) == "p1", "before Herdr's answer")
        let r = await trip?.value
        #expect(r.map { if case .done = $0 { true } else { false } } == true)
        #expect(m.shownAlone(in: m.displayedTab!) == "p1", "the catalog has not shown it yet")
    }

    @Test func aRefusedZoomSaysSo() async {
        let c = zoomClient()
        let m = await zoomModel(c)
        c.submitResult = { _ in
            SubmitOutcome(commandId: "c-z", status: .rejected, errorCode: "rejected", errorMessage: "busy", errorReason: "busy")
        }
        let r = await m.toggleMaximize("m1", "p1")?.value
        #expect(r.map { if case .failed = $0 { true } else { false } } == true)
    }
}
