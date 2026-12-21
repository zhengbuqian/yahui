import Testing
@testable import ChatHost

@Suite("ZeroKit touch press")
struct ZeroKitTouchPressTests {
    /// A finger held still shows the pressed look after the delay, not at once (a scroll may be starting); its lift
    /// taps and the look goes with it.
    @Test func aStillFingerLooksPressedAfterTheDelayAndItsLiftTaps() {
        var p = ZeroKitTouchPress()
        p.down("copy", at: 10)
        #expect(p.pressed(at: 10) == nil)
        #expect(p.pressed(at: 10.09) == nil)
        #expect(p.changes(after: 10.05))
        #expect(p.pressed(at: 10.11) == "copy")
        #expect(p.pressed(at: 11) == "copy")
        #expect(!p.changes(after: 10.2))
        #expect(p.lift(over: "copy", at: 11) == "copy")
        #expect(p.pressed(at: 11) == nil)
        #expect(!p.changes(after: 11))
    }

    /// A quick tap flashes the look from its lift for a moment, then it goes.
    @Test func aQuickTapFlashesThePressedLook() {
        var p = ZeroKitTouchPress()
        p.down("copy", at: 10)
        #expect(p.lift(over: "copy", at: 10.04) == "copy")
        #expect(p.pressed(at: 10.04) == "copy")
        #expect(p.pressed(at: 10.13) == "copy")
        #expect(p.changes(after: 10.13))
        #expect(p.pressed(at: 10.15) == nil)
        #expect(!p.changes(after: 10.15))
    }

    /// A finger that moves (a scroll begins) or slides off the control loses the look at once and its lift taps
    /// nothing; a finger on nothing presses nothing.
    @Test func movingOrLeavingEndsThePressWithoutATap() {
        var moved = ZeroKitTouchPress()
        moved.down("copy", at: 10)
        #expect(moved.pressed(at: 10.3) == "copy")
        moved.cancel()
        #expect(moved.pressed(at: 10.3) == nil)
        #expect(moved.lift(over: "copy", at: 10.4) == nil)
        #expect(moved.pressed(at: 10.4) == nil)

        var early = ZeroKitTouchPress()
        early.down("copy", at: 10)
        early.cancel()
        #expect(early.lift(over: "copy", at: 10.03) == nil)
        #expect(early.pressed(at: 10.05) == nil, "no flash after a cancelled touch")

        var left = ZeroKitTouchPress()
        left.down("copy", at: 10)
        left.over("copy")
        #expect(left.pressed(at: 10.2) == "copy")
        left.over("other")
        #expect(left.pressed(at: 10.2) == nil)
        left.over("copy")
        #expect(left.pressed(at: 10.2) == nil, "back over it: still ended")
        #expect(left.lift(over: "copy", at: 10.3) == nil)

        var liftedElsewhere = ZeroKitTouchPress()
        liftedElsewhere.down("copy", at: 10)
        #expect(liftedElsewhere.lift(over: nil, at: 10.05) == nil)
        #expect(liftedElsewhere.pressed(at: 10.06) == nil)

        var nothing = ZeroKitTouchPress()
        nothing.down(nil, at: 10)
        #expect(nothing.pressed(at: 10.5) == nil)
        #expect(!nothing.changes(after: 10.01))
        #expect(nothing.lift(over: nil, at: 10.5) == nil)
    }
}
