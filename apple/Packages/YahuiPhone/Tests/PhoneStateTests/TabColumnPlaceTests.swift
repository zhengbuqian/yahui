import Testing
@testable import PhoneState

// A tab's column over its tab bar item: the item's estimated centre until the bar is read; the column centred on
// the item while it fits inside the edges by the bar's margin, else moved in to the nearer edge's margin.

@Suite struct TabColumnPlaceTests {
    typealias Place = TabColumnPlace

    /// A 402 pt wide iPhone: the bar's capsule from 21 to 307 (the Settings circle and its gap after it); Needs you
    /// the first of four slots, Groups the fourth.
    @Test func theItemsEstimatedCentre() {
        #expect(Place.tabCenter(width: 402, slot: 0.5 / 4) == 21 + 286 * 0.125)
        #expect(Place.tabCenter(width: 402, slot: 3.5 / 4) == 21 + 286 * 0.875)
    }

    /// Room on both sides: centred on the item.
    @Test func centredWhenItFits() {
        #expect(Place.center(item: 257, width: 120, container: 402, margin: 21) == 257)
        // Exactly at the margin on either side still fits.
        #expect(Place.center(item: 81, width: 120, container: 402, margin: 21) == 81)
        #expect(Place.center(item: 321, width: 120, container: 402, margin: 21) == 321)
    }

    /// An item near the leading edge (Needs you, the first item): the column's leading edge at the margin.
    @Test func clampedAtTheLeadingEdge() {
        let c = Place.center(item: 74, width: 124, container: 402, margin: 21)
        #expect(c == 21 + 62)
        #expect(c - 124 / 2 == 21, "the leading edge at the bar's margin")
        // The iPad's sidebar: its bar's margin of 12.
        #expect(Place.center(item: 50, width: 160, container: 320, margin: 12) == 12 + 80)
    }

    /// An item near the trailing edge (Groups, with long names): the column's trailing edge at the margin.
    @Test func clampedAtTheTrailingEdge() {
        let c = Place.center(item: 300, width: 240, container: 402, margin: 21)
        #expect(c == 402 - 21 - 120)
        #expect(c + 240 / 2 == 402 - 21, "the trailing edge at the bar's margin")
        #expect(Place.center(item: 290, width: 160, container: 320, margin: 12) == 320 - 12 - 80)
    }

    /// Wider than the room between the margins: centred in the container, whatever the item.
    @Test func tooWideIsCentred() {
        #expect(Place.center(item: 40, width: 380, container: 402, margin: 21) == 201)
        #expect(Place.center(item: 380, width: 380, container: 402, margin: 21) == 201)
    }
}
