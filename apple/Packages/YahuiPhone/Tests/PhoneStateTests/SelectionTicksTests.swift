import Testing
@testable import PhoneState

// The selection ticks of the iPhone's switching gestures: one each time the finger arrives on another target,
// none while it stays on one, none for leaving a target for none.

@Suite struct SelectionTicksTests {
    /// The ticks a sequence of targets gives, from a gesture that began on `start`.
    func ticks(_ targets: [String?], from start: String? = nil) -> [Bool] {
        var t = SelectionTicks(on: start)
        return targets.map { t.over($0) }
    }

    @Test func arrivingOnTheFirstTargetTicks() {
        #expect(ticks(["a"]) == [true])
        #expect(ticks([nil, nil, "a"]) == [false, false, true], "nothing under the finger first: no tick until a target")
    }

    @Test func stayingOnOneTargetTicksOnce() {
        #expect(ticks(["a", "a", "a"]) == [true, false, false])
    }

    @Test func eachChangeTicks() {
        #expect(ticks(["a", "b", "c", "b"]) == [true, true, true, true])
    }

    /// From a target to none: no tick; back on a target from none (the same or another): one.
    @Test func leavingForNoneDoesNotTick() {
        #expect(ticks(["a", nil, nil, "a", nil, "b"]) == [true, false, false, true, false, true])
    }

    /// A gesture that begins on a target (the shown tab under a swipe, a row's own place): staying there gives
    /// none; another one, and back, one each.
    @Test func theStartTargetIsNotATick() {
        #expect(ticks(["t1", "t1", "+", "t1"], from: "t1") == [false, false, true, true])
    }

    @Test func countsTheTicks() {
        var t = SelectionTicks()
        for target in ["a", "a", nil, "b", "b", "c", nil] { t.over(target) }
        #expect(t.count == 3 && t.target == nil)
    }
}
