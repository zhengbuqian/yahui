import CoreGraphics
import Foundation
import ZeroKitCore

/// The label of a link the pointer rests on: its region, its text and when the pointer came onto it.
struct ZeroKitHoverTip: Equatable {
    let id: String
    let text: String
    let since: Date
    /// Where the pointer was when the label first showed: it stays there while the pointer moves on the link.
    var anchor: CGPoint?
}

/// A link's label, drawn by the chat itself: it shows `hoverTipDelay` after the pointer comes onto the link and goes
/// when the pointer moves onto another region, on a scroll, a click, a key or the window losing key status. It is
/// drawn over everything in the chat, takes no hits and moves nothing.
extension ZeroKitChatController {
    static let hoverTipDelay: TimeInterval = 0.8

    /// Starts the wait for the label `text` of the region `id`.
    func beginHoverTip(id: String, text: String) {
        hideHoverTip()
        hoverTip = ZeroKitHoverTip(id: id, text: text, since: clock())
        let item = DispatchWorkItem { [weak self] in
            self?.hoverTipWake = nil
            self?.requestRender(immediateWake: true)
        }
        hoverTipWake = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverTipDelay + 0.01, execute: item)
#if os(macOS)
        watchKeysForHoverTip()
#endif
    }

    /// Ends the wait, and hides the label when it shows.
    func hideHoverTip() {
        hoverTipWake?.cancel()
        hoverTipWake = nil
#if os(macOS)
        stopWatchingKeysForHoverTip()
#endif
        guard hoverTip != nil else { return }
        hoverTip = nil
        if drawnHoverTip != nil { requestRender(immediateWake: true) }
    }

    /// The part of the chat a label stays in: below the top inset and the banner, above the bottom inset, the live
    /// rows and the Latest pill (the floating pieces' text would draw over it).
    func hoverTipArea(_ vpRect: CGRect) -> CGRect {
        let top = bannerSpace > 0 ? bannerRowClip(vpRect).minY : vpRect.minY + CGFloat(contentInsetTop)
        var bottom = vpRect.maxY - CGFloat(contentInsetBottom + liveSpaceAtLayout)
        if showsLatestPill { bottom -= 38 }
        return CGRect(x: vpRect.minX, y: top, width: vpRect.width, height: max(0, bottom - top))
    }

    static let hoverTipMargin: CGFloat = 6

    /// Where a label of `size` goes for the pointer at `pointer`: under it, starting a little before it; above it
    /// where it would pass the bottom of `area`; always inside `area` less `hoverTipMargin`.
    static func hoverTipFrame(size: CGSize, pointer: CGPoint, area: CGRect) -> CGRect {
        let inner = area.insetBy(dx: hoverTipMargin, dy: hoverTipMargin)
        let x = max(inner.minX, min((pointer.x - 8).rounded(), inner.maxX - size.width))
        var y = (pointer.y + 18).rounded()
        if y + size.height > inner.maxY { y = (pointer.y - 8 - size.height).rounded() }
        y = max(inner.minY, min(y, inner.maxY - size.height))
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// Draws the label once its wait is over while the pointer is still on its region (content that moved away from
    /// under the pointer ends it), one line cut in the middle to the chat's width.
    func drawHoverTip(ctx: RenderContext, vpRect: CGRect, palette: ResolvedColors, zoom: Float) {
        drawnHoverTip = nil
        guard var tip = hoverTip else { return }
        guard let pt = lastPointerPt, ctx.currentHitID(at: pt) == tip.id else {
            hideHoverTip()
            return
        }
        guard clock().timeIntervalSince(tip.since) >= Self.hoverTipDelay else { return }
        if tip.anchor == nil {
            tip.anchor = pt
            hoverTip = tip
        }
        let area = hoverTipArea(vpRect)
        let size = CGFloat(11 * zoom)
        let padX: CGFloat = 8
        let height = (size + 11).rounded()
        let maxTextW = Float(area.width - 2 * Self.hoverTipMargin - 2 * padX)
        guard maxTextW > 24, area.height > height + 2 * Self.hoverTipMargin else { return }
        let shown = middleTruncated(tip.text, maxW: maxTextW, role: .regular, sizePt: size, atlas: ctx.atlas)
        let textW = CGFloat(ctx.atlas.measureWidth(text: shown, role: .regular, sizePt: size)).rounded(.up)
        let rect = Self.hoverTipFrame(size: CGSize(width: textW + 2 * padX, height: height), pointer: tip.anchor ?? pt, area: area)
        ctx.addSoftShadow(rect, radiusPt: 6, sigmaPt: 4, offsetYPt: 1, color: SIMD4(0, 0, 0, palette.isLight ? 0.10 : 0.28),
                          clipPt: vpRect, layer: .overlay)
        ctx.addRect(rect, radiusPt: 6, fill: palette.floatingSurface, border: palette.line, borderWidthPt: 0.75,
                    continuous: true, clipPt: vpRect, layer: .overlay)
        ctx.drawText(shown, xPt: Float(rect.minX + padX), baselinePt: Float(rect.midY) + Float(size) * 0.36, role: .regular,
                     sizePt: size, color: palette.textPrimary, clipPt: vpRect, layer: .overlay)
        drawnHoverTip = (shown, rect)
    }
}
