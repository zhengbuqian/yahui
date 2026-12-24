import CoreGraphics
import Foundation
import ZeroKitCore
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// A message's meta line as drawn in a frame: the message's row (where the pointer shows the line; it holds the line,
/// so the pointer reaches the line's copy button), the line, and the opacity it was drawn at.
struct ZeroKitDrawnMetaLine: Equatable {
    let rowId: String
    let frame: CGRect
    let line: CGRect
    let opacity: Float
}

/// A meta line's fade from `from` to `to`, started at `start` (`clock()` seconds), over `duration`.
struct ZeroKitMetaLineFade: Equatable {
    static let duration: TimeInterval = 0.12

    var from: Float
    var to: Float
    var start: TimeInterval

    func value(at t: TimeInterval) -> Float {
        let p = Float(min(1, max(0, (t - start) / Self.duration)))
        return from + (to - from) * p
    }

    func ended(at t: TimeInterval) -> Bool { t - start >= Self.duration }
}

/// The line under a message with its time, its turn's usage and its copy button. Its place is always kept; with a
/// pointer it shows only while the pointer is over the message (found against the rows drawn in the last frame, so
/// content scrolled under a resting pointer changes it), while the keyboard is on its copy button, and while that
/// button shows its check. The pointer leaving the chat, the window losing key status and a drag selection hide it.
/// It fades in and out (`ZeroKitMetaLineFade`); frames run only while a fade does. On touch it always shows.
extension ZeroKitChatController {
    /// The line's height (a line of the words under a user's bubble too).
    static func metaLineH(_ zoom: Float) -> Float { 18 * zoom }
    /// The line's distance under an answer's text.
    static let answerMetaLineGap: Float = 3
    /// What an answer keeps under its text for its line, and keeps while it streams (its cursor is drawn there), so
    /// the line taking the place when the text ends moves nothing. The entry ends there (`entryGap`). On touch the line
    /// always shows and its copy button takes taps over a finger sized square (`ZeroKitTouchTargets`): the place keeps
    /// the lower half of that square too, so no entry under it cuts the target.
    func answerMetaLineBand(_ zoom: Float) -> Float {
        let line = Self.metaLineH(zoom)
        let target = inputIdiom == .touch ? max(0, (Float(ZeroKitTouchTargets.minimumSide) - line) / 2) : 0
        return Self.answerMetaLineGap + line + target
    }

    /// The message the pointer shows the meta line of: the last frame's row under it, inside the area rows are drawn in.
    var metaHoverTarget: String? {
        guard inputIdiom == .pointer, !metaHoverPaused, !(isSelectingText && textSelection.hasSelection),
              let pt = lastPointerPt, metaHoverArea.contains(pt) else { return nil }
        return drawnMetaLines.last { $0.frame.contains(pt) }?.rowId
    }

    /// Fades are running: the next frame is wanted.
    var metaLinesFading: Bool {
        let now = clock().timeIntervalSinceReferenceDate
        return metaLineFades.values.contains { !$0.ended(at: now) }
    }

    /// The frame starts: the message under the pointer by the last frame's rows; this frame's lines are noted anew.
    func beginMetaLineFrame(focusedID: String?) {
        metaHoverRowID = metaHoverTarget
        metaFocusedID = focusedID
        drawnMetaLines.removeAll(keepingCapacity: true)
    }

    /// The frame has ended: a line not drawn has no fade left; content that moved under the pointer asks one more frame.
    func endMetaLineFrame() {
        if metaLineFades.count > drawnMetaLines.count {
            let drawn = Set(drawnMetaLines.map(\.rowId))
            metaLineFades = metaLineFades.filter { drawn.contains($0.key) }
        }
        if metaHoverTarget != metaHoverRowID { requestRender() }
    }

    /// The pointer moved, came or left: a resting pointer's pause ends; a different message asks a frame.
    func pointerMovedForMetaLines() {
        if lastPointerPt != nil { metaHoverPaused = false }
        if metaHoverTarget != metaHoverRowID { requestRender() }
    }

    /// The window lost key status: the pointer shows no meta line until it moves again.
    func pauseMetaLineHover() {
        metaHoverPaused = true
        if metaHoverRowID != nil { requestRender() }
    }

    /// The opacity to draw row `rowId`'s meta line (`line`, in the row's `frame`) at in this frame, noting both for the
    /// pointer. `held`: shown whatever the pointer does (its copy button has the keyboard or shows its check).
    func metaLineOpacity(_ rowId: String, frame: CGRect, line: CGRect, clip: CGRect, held: Bool) -> Float {
        let value: Float
        if inputIdiom == .touch {
            value = 1
        } else {
            let now = clock().timeIntervalSinceReferenceDate
            let target: Float = held || metaHoverRowID == rowId ? 1 : 0
            var fade = metaLineFades[rowId] ?? ZeroKitMetaLineFade(from: 0, to: 0, start: -.infinity)
            if fade.to != target {
                fade = ZeroKitMetaLineFade(from: fade.value(at: now), to: target, start: Self.reducesMotion ? -.infinity : now)
            }
            value = fade.value(at: now)
            metaLineFades[rowId] = target == 0 && value == 0 ? nil : fade
        }
        drawnMetaLines.append(ZeroKitDrawnMetaLine(rowId: rowId, frame: frame.intersection(clip), line: line, opacity: value))
        return value
    }

    /// Reduce Motion: the line shows and goes at once, and the end is held at once (no rise, no settle).
    static var reducesMotion: Bool {
#if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
#elseif canImport(UIKit)
        UIAccessibility.isReduceMotionEnabled
#else
        false
#endif
    }
}
