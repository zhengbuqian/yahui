#if os(iOS)
import Observation
import PhoneState
import UIKit

/// The system's selection feedback for the pane screen's switching gestures:
/// `SelectionTicks` says when, this plays it and counts it (the debug state's
/// `ticks`). The generator is made and prepared when a gesture begins and let
/// go when it ends. The system decides whether the device plays it, and
/// follows the user's haptics setting.
@MainActor @Observable final class SelectionTicker {
    /// The ticks played on this screen.
    private(set) var count = 0
    @ObservationIgnored private var ticks = SelectionTicks()
    @ObservationIgnored private var generator: UISelectionFeedbackGenerator?

    /// A gesture begins on `target` (nil: on none; being there is no tick).
    func begin(on target: String? = nil) {
        ticks = SelectionTicks(on: target)
        let g = generator ?? UISelectionFeedbackGenerator()
        g.prepare()
        generator = g
    }

    /// The gesture's target is now `target` (nil: none): a tick when it arrived on another one.
    func over(_ target: String?) {
        guard ticks.over(target) else { return }
        count += 1
        generator?.selectionChanged()
        generator?.prepare()
    }

    /// The gesture ended.
    func end() { generator = nil }
}
#endif
