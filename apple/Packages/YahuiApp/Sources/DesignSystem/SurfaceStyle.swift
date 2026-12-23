import SwiftUI

/// A native surface token: Liquid Glass, a system material, or a flat fill.
public enum SurfaceStyle: Equatable, Sendable {
    public enum GlassVariant: Sendable { case regular, clear }
    public enum MaterialVariant: Sendable { case ultraThin, thin, regular, thick, ultraThick, bar }
    /// How opaque a flat fill is (`PaneBackground.fillOpacity(_:)`).
    public enum FlatOpacity: Equatable, Sendable {
        /// The pane background's opacity plus `lift`, at most 1.
        case pane(lift: Double)
        /// 1 whatever the pane background's opacity: a surface floating over pane content, which
        /// would show through it.
        case solid
    }

    /// `fill` is drawn inside the glass shape, over the glass and under the content.
    case glass(GlassVariant, tint: ColorToken?, fill: ColorToken?, interactive: Bool)
    case material(MaterialVariant)
    /// `fill` in the shape at `opacity`; no glass.
    case flat(fill: ColorToken, opacity: FlatOpacity)
}

extension SurfaceStyle.MaterialVariant {
    var material: Material {
        switch self {
        case .ultraThin: .ultraThinMaterial
        case .thin: .thinMaterial
        case .regular: .regularMaterial
        case .thick: .thickMaterial
        case .ultraThick: .ultraThickMaterial
        case .bar: .bar
        }
    }
}

private struct ThemedSurface<S: Shape>: ViewModifier {
    let token: SurfaceToken
    let shape: S
    let underCanvas: Bool
    @Environment(\.theme) private var theme
    @Environment(\.glassAppearance) private var glassAppearance
    @Environment(\.paneBackground) private var paneBackground

    @ViewBuilder func body(content: Content) -> some View {
        let style = token.style(glassAppearance, paneBackground, underCanvas: underCanvas)
        switch style {
        case .material(let variant):
            content.background(variant.material, in: shape)
        case .glass, .flat:
            // One chain for glass and flat (a surface never turns into a material: tokens.json):
            // a change of pane background restyles the surface and keeps the view it is drawn
            // on (a web view, a terminal host) in place.
            content
                .background { fill(style) }
                .glassEffect(glass(style), in: shape)
        }
    }

    @ViewBuilder private func fill(_ style: SurfaceStyle) -> some View {
        switch style {
        case .glass(_, _, let fill?, _): shape.fill(theme.color(fill))
        case .flat(let fill, let opacity): shape.fill(theme.color(fill).opacity(paneBackground.fillOpacity(opacity)))
        default: EmptyView()
        }
    }

    /// The glass of a glass style; none (`.identity`) for a flat one.
    private func glass(_ style: SurfaceStyle) -> Glass {
        guard case .glass(let variant, let tint, _, let interactive) = style else { return .identity }
        let glass: Glass = variant == .clear ? .clear : .regular
        return (tint.map { glass.tint(theme.color($0)) } ?? glass).interactive(interactive)
    }
}

extension View {
    /// `.yahuiSurface(.tabCapsule, in: Capsule())`: glass via `glassEffect`,
    /// materials as a background in the shape, flat fills in the shape, at the
    /// environment's theme, glass appearance level and pane background. Never
    /// stack glass on glass. `underCanvas`: the surface lies under a canvas that
    /// redraws as a whole and takes its flat style (`SurfaceToken.style`).
    public func yahuiSurface(_ token: SurfaceToken, in shape: some Shape, underCanvas: Bool = false) -> some View {
        modifier(ThemedSurface(token: token, shape: shape, underCanvas: underCanvas))
    }
}
