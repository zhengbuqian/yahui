import CoreGraphics
import CoreText
import Foundation
import ZeroKitCore

/// One rule for a line of text drawn from several pieces: every piece sits on the line's baseline, and the
/// baseline is the font's own ascent below the line's top, whatever fonts the glyphs come from.
///
/// `drawText(_:xPt:yPt:…)` puts a text's baseline its shaped ascent below the y it is given, the ascent of the
/// tallest font its glyphs come from; a fallback font for CJK or emoji stands taller than the Latin one, so a
/// piece holding such text, placed by its top, sits lower than its neighbours.
extension RenderContext {
    /// The baseline of a line of `role` text at `sizePt` whose top is `topPt`.
    func baselinePt(lineTopPt topPt: Float, role: FontRole, sizePt: CGFloat) -> Float {
        topPt + Float(CTFontGetAscent(atlas.font(role: role, sizePt: sizePt)))
    }

    /// Draws `text` with its baseline at `baselinePt` and returns its advance. `ascentPt`: the text's shaped ascent
    /// when the caller keeps it (`GlyphAtlas.shapedAscentPt`), so a cached layout does not shape the text twice a frame.
    @discardableResult
    func drawText(
        _ text: String,
        xPt: Float,
        baselinePt: Float,
        ascentPt: Float? = nil,
        role: FontRole,
        sizePt: CGFloat,
        color: SIMD4<Float>,
        opacity: Float = 1,
        maxWidthPt: CGFloat? = nil,
        clipPt: CGRect?,
        layer: RenderLayer
    ) -> Float {
        guard !text.isEmpty else { return 0 }
        let ascent = ascentPt ?? atlas.shapeLine(text: text, role: role, sizePt: sizePt, scale: scale).ascentPt
        return drawText(text, xPt: xPt, yPt: baselinePt - ascent, role: role, sizePt: sizePt, color: color,
                        opacity: opacity, maxWidthPt: maxWidthPt, clipPt: clipPt, layer: layer)
    }

    /// Draws `text` as a piece of the line whose top is `lineTopPt`: on that line's baseline for `role` and `sizePt`.
    @discardableResult
    func drawText(
        _ text: String,
        xPt: Float,
        lineTopPt: Float,
        role: FontRole,
        sizePt: CGFloat,
        color: SIMD4<Float>,
        opacity: Float = 1,
        maxWidthPt: CGFloat? = nil,
        clipPt: CGRect?,
        layer: RenderLayer
    ) -> Float {
        drawText(text, xPt: xPt, baselinePt: baselinePt(lineTopPt: lineTopPt, role: role, sizePt: sizePt), role: role,
                 sizePt: sizePt, color: color, opacity: opacity, maxWidthPt: maxWidthPt, clipPt: clipPt, layer: layer)
    }

    /// Draws one highlighted line from `xPt`, its spans one after another on the line's baseline, and returns its advance.
    @discardableResult
    func drawCodeLine(
        _ spans: [ZeroKitCodeHighlighter.Span],
        xPt: Float,
        yPt: Float,
        role: FontRole,
        sizePt: CGFloat,
        opacity: Float = 1,
        clipPt: CGRect?,
        layer: RenderLayer,
        color: (ZeroKitCodeHighlighter.TokenRole) -> SIMD4<Float>
    ) -> Float {
        let baseline = baselinePt(lineTopPt: yPt, role: role, sizePt: sizePt)
        var x = xPt
        for span in spans {
            x += drawText(span.text, xPt: x, baselinePt: baseline, role: role, sizePt: sizePt,
                          color: color(span.role), opacity: opacity, clipPt: clipPt, layer: layer)
        }
        return x - xPt
    }
}

extension GlyphAtlas {
    /// The ascent `shapeLine` gives `text` (left to right) in `role` at `sizePt`: that of the tallest font its glyphs
    /// come from. Independent of the drawing scale.
    func shapedAscentPt(_ text: String, role: FontRole, sizePt: CGFloat) -> Float {
        guard !text.isEmpty else { return Float(sizePt * 0.8) }
        let attr = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font(role: role, sizePt: sizePt)
        ])
        var ascent: CGFloat = 0
        _ = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attr), &ascent, nil, nil)
        return Float(ascent)
    }
}
