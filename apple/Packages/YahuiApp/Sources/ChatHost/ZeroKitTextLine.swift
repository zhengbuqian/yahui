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

    /// Draws `text` with its baseline at `baselinePt` and returns its advance.
    @discardableResult
    func drawText(
        _ text: String,
        xPt: Float,
        baselinePt: Float,
        role: FontRole,
        sizePt: CGFloat,
        color: SIMD4<Float>,
        opacity: Float = 1,
        maxWidthPt: CGFloat? = nil,
        clipPt: CGRect?,
        layer: RenderLayer
    ) -> Float {
        guard !text.isEmpty else { return 0 }
        // Text that may fall back to another font takes the ascent of the line the draw shapes (and caches) anyway.
        let ascent = atlas.ownFontAscentPt(text, role: role, sizePt: sizePt) ?? {
            GlyphAtlas.ascentShapings += 1
            return atlas.shapeLine(text: text, role: role, sizePt: sizePt, scale: scale).ascentPt
        }()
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

/// A line-number gutter: numbers right-aligned in a column as wide as the widest number shown, quiet, on the line's
/// baseline. The file viewer and the chat's code views draw their numbers with it.
extension RenderContext {
    /// The width of a gutter column for numbers up to `maxNumber` at `sizePt`, with `padPt` around them.
    func gutterWidth(maxNumber: Int, sizePt: CGFloat, padPt: Float) -> Float {
        let digits = String(max(1, maxNumber)).count
        return Float(atlas.measureWidth(text: String(repeating: "0", count: digits), role: .mono, sizePt: sizePt)) + padPt
    }

    /// Draws `number` right-aligned at `rightXPt` on the line whose top is `lineTopPt`.
    func drawLineNumber(_ number: Int, rightXPt: Float, lineTopPt: Float, sizePt: CGFloat, color: SIMD4<Float>,
                        opacity: Float = 1, clipPt: CGRect?, layer: RenderLayer) {
        let s = String(number)
        let w = Float(atlas.measureWidth(text: s, role: .mono, sizePt: sizePt))
        drawText(s, xPt: rightXPt - w, lineTopPt: lineTopPt, role: .mono, sizePt: sizePt, color: color, opacity: opacity,
                 clipPt: clipPt, layer: layer)
    }
}

extension GlyphAtlas {
    /// How many pieces `drawText(_:xPt:baselinePt:…)` shaped to learn their ascent.
    nonisolated(unsafe) static var ascentShapings = 0

    /// The ascent of `role`'s font at `sizePt` when every glyph of `text` comes from that font, nil when one may fall
    /// back to another. Every role's font holds all of printable ASCII, so such text needs no shaping to know it.
    func ownFontAscentPt(_ text: String, role: FontRole, sizePt: CGFloat) -> Float? {
        guard text.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
        return Float(CTFontGetAscent(font(role: role, sizePt: sizePt)))
    }
}
