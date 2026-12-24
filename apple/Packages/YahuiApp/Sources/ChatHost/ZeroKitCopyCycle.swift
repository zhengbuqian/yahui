import AppState
import CoreGraphics
import Foundation
import ZeroKitCore

/// The copy shortcut's presses on one selection: the first copies in the setting's format (Markdown or plain text),
/// each further press in the other format than the press before. Any change of the selection starts again.
struct ZeroKitCopyCycle: Equatable {
    private(set) var presses = 0

    /// One press: the format it copies in, and whether the pill says so (from the second press on).
    mutating func press(preferMarkdown: Bool) -> (markdown: Bool, announce: Bool) {
        presses += 1
        return (presses % 2 == 1 ? preferMarkdown : !preferMarkdown, presses >= 2)
    }

    mutating func selectionChanged() { presses = 0 }
}

/// The pill that says which format the copy shortcut used. It fades in, stays `hold` after the last press and fades
/// out; a press while it is up changes its text in place and starts its time again. Times are `clock()` seconds.
struct ZeroKitCopyPill: Equatable {
    static let hold: TimeInterval = 1.6
    static let fade = ZeroKitMetaLineFade.duration

    /// The same pill across presses while it is up.
    let id: Int
    var markdown: Bool
    var lastPress: TimeInterval
    /// Its fade in, from the opacity it had at the press that started it.
    var fadeIn: ZeroKitMetaLineFade
    var reducesMotion: Bool

    init(id: Int, markdown: Bool, at t: TimeInterval, reducesMotion: Bool) {
        self.id = id
        self.markdown = markdown
        lastPress = t
        fadeIn = ZeroKitMetaLineFade(from: 0, to: 1, start: reducesMotion ? -.infinity : t)
        self.reducesMotion = reducesMotion
    }

    static func text(markdown: Bool) -> String { L10n.t(markdown ? "chat.copied.markdown" : "chat.copied.plain") }
    var text: String { Self.text(markdown: markdown) }

    /// Another press: the new format; a pill fading out comes back from where it is.
    mutating func press(markdown: Bool, at t: TimeInterval) {
        let shown = opacity(at: t)
        self.markdown = markdown
        lastPress = t
        if shown < 1 { fadeIn = ZeroKitMetaLineFade(from: shown, to: 1, start: reducesMotion ? -.infinity : t) }
    }

    var fadeOutStart: TimeInterval { lastPress + Self.hold }

    func opacity(at t: TimeInterval) -> Float {
        let out: Float
        if t < fadeOutStart { out = 1 } else if reducesMotion { out = 0 } else {
            out = 1 - Float(min(1, (t - fadeOutStart) / Self.fade))
        }
        return fadeIn.value(at: t) * out
    }

    func isGone(at t: TimeInterval) -> Bool { t >= fadeOutStart + (reducesMotion ? 0 : Self.fade) }

    /// A fade runs: frames are wanted. Fully shown it asks none; a wake at `fadeOutStart` starts the fade out.
    func isFading(at t: TimeInterval) -> Bool { !fadeIn.ended(at: t) || (t >= fadeOutStart && !isGone(at: t)) }

    static let height: CGFloat = 28
    static let gap: CGFloat = 8

    /// Its width: the wider of its two texts, so it keeps its size when the text changes.
    static func width(measure: (String) -> CGFloat) -> CGFloat {
        max(measure(text(markdown: true)), measure(text(markdown: false))).rounded(.up) + 24
    }
}

/// The copy pill in the chat: centred at the bottom where the Latest pill is, directly above it while it shows, drawn
/// as it is drawn. It takes no hits and moves nothing.
extension ZeroKitChatController {
    /// The selection changed (made, extended, shrunk, cleared or replaced): the copy shortcut starts again.
    func textSelectionDidChange() { copyCycle.selectionChanged() }

    private var copyPillNow: TimeInterval { clock().timeIntervalSinceReferenceDate }

    var copyPillFading: Bool {
        guard let pill = copyPill else { return false }
        let now = copyPillNow
        return pill.isFading(at: now) || pill.isGone(at: now)
    }

    /// A press from the second on: the pill shows `markdown`'s text, a new one or the one that is up.
    func announceCopy(markdown: Bool) {
        let now = copyPillNow
        if var pill = copyPill, !pill.isGone(at: now) {
            pill.press(markdown: markdown, at: now)
            copyPill = pill
        } else {
            copyPill = ZeroKitCopyPill(id: (copyPill?.id ?? 0) &+ 1, markdown: markdown, at: now, reducesMotion: Self.reducesMotion)
        }
        copyPillWake?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.copyPillWake = nil
            self?.requestRender(immediateWake: true)
        }
        copyPillWake = item
        DispatchQueue.main.asyncAfter(deadline: .now() + ZeroKitCopyPill.hold + 0.01, execute: item)
        requestRender(immediateWake: true)
    }

    func copyPillRect(_ vpRect: CGRect, width: CGFloat) -> CGRect {
        var y = latestPillMinY(vpRect)
        if showsLatestPill { y -= ZeroKitCopyPill.height + ZeroKitCopyPill.gap }
        return CGRect(x: (vpRect.midX - width / 2).rounded(), y: y, width: width, height: ZeroKitCopyPill.height)
    }

    func drawCopyPill(ctx: RenderContext, vpRect: CGRect, palette: ResolvedColors) {
        drawnCopyPill = nil
        guard let pill = copyPill else { return }
        let now = copyPillNow
        if pill.isGone(at: now) {
            copyPill = nil
            return
        }
        let opacity = pill.opacity(at: now)
        guard opacity > 0 else { return }
        let measure = { (s: String) in CGFloat(ctx.atlas.measureWidth(text: s, role: .semibold, sizePt: 12)) }
        let rect = copyPillRect(vpRect, width: ZeroKitCopyPill.width(measure: measure))
        let text = pill.text
        ctx.addSoftShadow(rect, radiusPt: 14, sigmaPt: 6, offsetYPt: 2,
                          color: SIMD4<Float>(0, 0, 0, (palette.isLight ? 0.12 : 0.30) * opacity),
                          clipPt: vpRect, layer: .overlay)
        ctx.addRect(rect, radiusPt: 14, fill: palette.floatingSurface, border: palette.line, borderWidthPt: 0.75,
                    opacity: opacity, continuous: true, clipPt: vpRect, layer: .overlay)
        let ink = palette.textPrimary
        ctx.drawText(text, xPt: Float(rect.midX - measure(text) / 2), yPt: Float(rect.minY) + 6.5, role: .semibold, sizePt: 12,
                     color: SIMD4<Float>(ink.x, ink.y, ink.z, ink.w * opacity), clipPt: vpRect, layer: .overlay)
        drawnCopyPill = (text, rect, opacity)
    }
}
