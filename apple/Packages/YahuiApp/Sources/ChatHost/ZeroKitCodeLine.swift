import CoreGraphics
import ZeroKitCore

extension RenderContext {
    /// Draws one highlighted line from `xPt`, its spans one after another on one baseline, and returns its advance.
    /// A text is drawn from its top with its baseline its own ascent below, the ascent of the tallest font its glyphs
    /// come from (a fallback font for CJK stands taller than the monospaced one); so every span's baseline is put
    /// where the tallest span of the line has it.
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
        let ascents = spans.map { atlas.shapeLine(text: $0.text, role: role, sizePt: sizePt, scale: scale).ascentPt }
        let lineAscent = ascents.max() ?? 0
        var x = xPt
        for (span, ascent) in zip(spans, ascents) {
            x += drawText(span.text, xPt: x, yPt: yPt + lineAscent - ascent, role: role, sizePt: sizePt,
                          color: color(span.role), opacity: opacity, clipPt: clipPt, layer: layer)
        }
        return x - xPt
    }
}
