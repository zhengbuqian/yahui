import Foundation

/// The pressed look of a control under one finger, by the clock:
///
/// - a finger held still on it shows the look after `delay` (a finger that is about to scroll shows nothing);
/// - a quick tap (lifted before `delay`) shows it for `flash` from the lift;
/// - the finger moving (a scroll begins) or leaving the control takes it away at once, and its lift taps nothing;
/// - the lift inside the control is its tap.
struct ZeroKitTouchPress: Equatable {
    /// How long a still finger rests on a control before it looks pressed.
    static let delay: Double = 0.1
    /// How long a quick tap's pressed look stays after the lift.
    static let flash: Double = 0.1

    /// The control under the finger and when the finger came down; nil: no finger presses anything.
    private(set) var held: String?
    private var downAt: Double = 0
    /// The control a quick tap flashes, until when.
    private var flashed: String?
    private var flashUntil: Double = 0

    /// A finger came down on the control `id` (nil: nothing that presses) at `now`.
    mutating func down(_ id: String?, at now: Double) {
        held = id
        downAt = now
        flashed = nil
    }

    /// The finger is over the control `id` now: elsewhere the press ends.
    mutating func over(_ id: String?) {
        if id != held { held = nil }
    }

    /// The finger moved past the tap slop, a scroll began, or the touch was taken away: the press ends without a tap.
    mutating func cancel() {
        held = nil
    }

    /// The finger lifted at `now` over the control `id`. Returns the control tapped (nil: none); a quick tap flashes it.
    mutating func lift(over id: String?, at now: Double) -> String? {
        defer { held = nil }
        guard let pressed = held, pressed == id else { return nil }
        if now - downAt < Self.delay {
            flashed = pressed
            flashUntil = now + Self.flash
        }
        return pressed
    }

    /// The control drawn pressed at `now`.
    func pressed(at now: Double) -> String? {
        if let held, now - downAt >= Self.delay { return held }
        if let flashed, now < flashUntil { return flashed }
        return nil
    }

    /// True while the look is still to change by the clock alone (it appears, or a flash ends): frames are needed.
    func changes(after now: Double) -> Bool {
        (held != nil && now - downAt < Self.delay) || (flashed != nil && now < flashUntil)
    }
}
