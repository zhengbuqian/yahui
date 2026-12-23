#if os(macOS)
import CoreGraphics
import Testing
@testable import ShellUI

/// The footer's meters show their numbers from the room and the number of meters alone: shown, they hide below
/// the width every meter needs with the widest number; hidden, they come back only a margin above it.
@Suite("Usage numbers")
struct UsageNumbersTests {
    private let number: CGFloat = 28

    @Test func theWidthCountsEveryMeterWithTheWidestNumber() {
        // A meter: padding 5 + mark 12 + 5 + bar 32 + 5 + number + padding 5; 4 between meters.
        #expect(abs(UsageNumbers.needed(providers: 1, numberWidth: number) - 92) < 0.001)
        #expect(abs(UsageNumbers.needed(providers: 3, numberWidth: number) - (3 * 92 + 2 * 4)) < 0.001)
        #expect(UsageNumbers.needed(providers: 0, numberWidth: number) == 0)
    }

    @Test func shownTheyHideBelowTheWidth() {
        let need = UsageNumbers.needed(providers: 3, numberWidth: number)
        #expect(UsageNumbers.shown(width: need, providers: 3, numberWidth: number, shownNow: true))
        #expect(!UsageNumbers.shown(width: need - 0.5, providers: 3, numberWidth: number, shownNow: true))
    }

    @Test func hiddenTheyComeBackOnlyAMarginAbove() {
        let need = UsageNumbers.needed(providers: 3, numberWidth: number)
        for w in stride(from: need - 3, to: need + UsageNumbers.margin, by: 1) {
            #expect(!UsageNumbers.shown(width: w, providers: 3, numberWidth: number, shownNow: false), "\(w)")
        }
        #expect(UsageNumbers.shown(width: need + UsageNumbers.margin, providers: 3, numberWidth: number, shownNow: false))
    }

    @Test func aWidthMovingAroundTheThresholdTogglesOnce() {
        let need = UsageNumbers.needed(providers: 2, numberWidth: number)
        var shown: Bool? = nil
        var changes = 0
        for w in [need + 20, need + 1, need - 1, need + 2, need - 2, need + 5, need + 3, need + 9] {
            let next = UsageNumbers.shown(width: w, providers: 2, numberWidth: number, shownNow: shown)
            if shown != nil, next != shown { changes += 1 }
            shown = next
        }
        #expect(changes == 1 && shown == false)
    }

    @Test func theFirstDecisionIsTheWidthItself() {
        let need = UsageNumbers.needed(providers: 2, numberWidth: number)
        #expect(UsageNumbers.shown(width: need, providers: 2, numberWidth: number, shownNow: nil))
        #expect(!UsageNumbers.shown(width: need - 1, providers: 2, numberWidth: number, shownNow: nil))
    }

    @Test func moreMetersNeedMoreRoom() {
        let w = UsageNumbers.needed(providers: 2, numberWidth: number)
        #expect(UsageNumbers.shown(width: w, providers: 2, numberWidth: number, shownNow: true))
        #expect(!UsageNumbers.shown(width: w, providers: 3, numberWidth: number, shownNow: true))
    }
}
#endif
