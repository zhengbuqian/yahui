import Foundation
import Testing
@testable import AppState

/// A message's time label: the item's `created_at`, the time alone today, else the date and time, in the
/// user's locale; none without a timestamp.
@Suite("Message time label")
struct MessageTimeTests {
    let utc = TimeZone(identifier: "UTC")!
    let now = ISO8601DateFormatter().date(from: "2026-12-03T15:00:00Z")!

    func f(_ s: String?, _ locale: String) -> String? {
        MessageTimeText.label(s, now: now, locale: Locale(identifier: locale), timeZone: utc)
    }

    @Test func todayIsTheTimeAlone() {
        let t = f("2026-12-03T09:05:00Z", "en_US")
        #expect(t?.contains("9:05") == true)
        #expect(t?.contains("Dec") == false)
        // Fractional seconds parse too.
        #expect(f("2026-12-03T09:05:00.250Z", "en_US") == t)
        // The locale decides the form: 24-hour in German.
        #expect(f("2026-12-03T21:05:00Z", "de_DE")?.contains("21:05") == true)
    }

    @Test func anotherDayHasTheDate() {
        let t = f("2026-11-21T12:02:00Z", "en_US")
        #expect(t?.contains("Nov 21") == true)
        #expect(t?.contains("12:02") == true)
    }

    @Test func noTimestampNoLabel() {
        #expect(f(nil, "en_US") == nil)
        #expect(f("yesterday", "en_US") == nil)
    }
}
