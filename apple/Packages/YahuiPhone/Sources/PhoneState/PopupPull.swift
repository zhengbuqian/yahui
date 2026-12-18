import Foundation

/// A popup of the iPhone's pane screen pulled out by the finger that stays
/// down on what opens it: the tab list, pulled down from the tab capsule, and
/// the pane switcher, dragged out of the pane button. One rule for both. The
/// popup, the dim behind it and the content stepping back follow one
/// progress, the finger's distance from where it came down, both ways: back in
/// the start region the popup has gone again, and out once more it comes back,
/// in the same gesture. The tab list's pull counts only down; the pane
/// switcher's any way except up above the pane button (`Direction`). Letting
/// go picks what is under the finger (a row, a tile, a recent workspace); with
/// nothing there the popup stays open (a tap then picks); in the start region
/// the popup closes and nothing else changes.
/// With Reduce Motion nothing grows or slides: the popup and the dim are there
/// or not, by the phase, and fade.
public struct PopupPull: Equatable, Sendable {
    /// How the finger's distance is measured.
    public enum Direction: Equatable, Sendable {
        /// Down only (the tab capsule: the list comes down under it); a finger above where it came down is in the start region.
        case down
        /// Any way except up above the control (the pane button: the switcher's tiles are below it and beside it,
        /// nothing above it). At and below the control's top edge the distance is the finger's in any direction;
        /// above it the distance shrinks with the finger and is 0 `startRadius` above the edge (the start region).
        case away
    }

    public enum Phase: String, Equatable, Sendable {
        /// Not out of the start region yet, or back in it: a release closes the popup.
        case closed
        /// Out: a release picks the target, or leaves the popup open.
        case open
    }

    /// What letting go does.
    public enum Release: Equatable, Sendable {
        /// The popup closes; the tab, the pane and the workspace stay as they were.
        case close
        /// The popup stays open (nothing to pick under the finger).
        case stay
        /// The target under the finger.
        case pick(String)
    }

    /// The start region: within this distance of where the finger came down the popup is not drawn (progress 0),
    /// and a finger that comes back into it closes the pull.
    public static let startRadius = 12.0
    /// A finger this far from where it came down opens the pull; between `startRadius` and this the phase stays what
    /// it was (hysteresis: it cannot flicker at one line).
    public static let openDistance = 24.0
    /// The distance at which the popup is fully in front (progress 1): about where the first row or tile is.
    public static let travel = 64.0

    public let direction: Direction
    public let reduceMotion: Bool
    /// The finger's distance from where it came down (`direction`'s measure).
    public private(set) var distance = 0.0
    public private(set) var phase = Phase.closed
    /// What a release picks: what is under the finger, only while the pull is open.
    public private(set) var target: String?

    public init(_ direction: Direction, reduceMotion: Bool = false) {
        self.direction = direction
        self.reduceMotion = reduceMotion
    }

    /// The finger is `dx`, `dy` (down) from where it came down, `above` over the top edge of the control the pull
    /// came from (0 when it is not above it), over `target` (nil: nothing to pick there).
    public mutating func move(dx: Double, dy: Double, above: Double = 0, over target: String?) {
        switch direction {
        case .down: distance = max(0, dy)
        case .away: distance = hypot(dx, dy) * max(0, 1 - above / Self.startRadius)
        }
        if distance >= Self.openDistance {
            phase = .open
        } else if distance <= Self.startRadius {
            phase = .closed
        }
        self.target = phase == .open ? target : nil
    }

    /// How far in front the popup is, and so the dim behind it and the content stepping back: 0 in the start
    /// region … 1 at `travel`. Reduce Motion: 1 while open, 0 while closed (the views fade between them).
    public var progress: Double {
        if reduceMotion { return phase == .open ? 1 : 0 }
        return min(max((distance - Self.startRadius) / (Self.travel - Self.startRadius), 0), 1)
    }

    /// What letting go now does.
    public var release: Release {
        guard phase == .open else { return .close }
        return target.map(Release.pick) ?? .stay
    }
}
