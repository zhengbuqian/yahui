import SwiftUI

/// Settings › Appearance › Pane background: what the large surfaces over the window's backdrop
/// (the pane plates, the file viewer's plate, the sidebar peek) and the window itself are drawn
/// with. The small glass (tab capsule, round buttons, the sidebar's selection capsule, the filter
/// row, toasts) and the split view's own side columns are the same in every option.
///
/// - Liquid Glass: a transparent window over the behind-window blur; the surfaces are Liquid
///   Glass at the Glass appearance level.
/// - Translucent (a fresh install's): the same window and blur; the surfaces are their flat style
///   (`SurfaceToken.flatStyle`) with no glass of their own, the plates at the Opacity setting.
///   What floats over pane content is solid, or the panes' text would show through it: the peek
///   (its flat style is `.solid`) and the file viewer while it is drawn over the panes (an opaque
///   canvas under its plate in every option, `FileViewerPanel`).
/// - Opaque: an opaque window on `native-backdrop` with no behind-window material; the flat style
///   at 100 %. The backdrop is a tone apart from the plates' fill, so plates and the gaps between
///   them show: Translucent at 100 % with a solid canvas in place of the blur.
///
/// Liquid Glass belongs to controls that float over content; glass the size of a pane over the
/// window's own live blur is a second blur composited for every plate.
///
/// A surface under a canvas that redraws as a whole (a pane whose chat is drawn natively) takes its
/// flat style in every option: the window server composites glass again wherever the layers above
/// it change, so glass under such a canvas is rendered again, pane-sized, for each of its frames.
///
/// Only a window with a behind-window layer has the setting (`hasBehindWindowLayer`: the Mac).
/// The iPad's backdrop is the canvas: there is no setting; its plates are an opaque canvas fill
/// (PaneLayout `plateSurface`), and its other surfaces keep Liquid Glass.
public struct PaneBackground: Equatable, Sendable {
    public enum Option: String, CaseIterable, Identifiable, Sendable {
        case liquidGlass, translucent, opaque
        public var id: Self { self }
        public static let `default`: Option = .translucent
    }

    /// The `@AppStorage` key of the option (a raw value).
    public static let storageKey = "paneBackground"
    /// The `@AppStorage` key of the Translucent option's opacity (a number).
    public static let opacityStorageKey = "paneBackgroundOpacity"
    /// The Opacity slider's range.
    public static let opacityRange: ClosedRange<Double> = DesignTokens.Opacity.paneBackgroundMin...1
    /// A fresh install's Opacity.
    public static let defaultOpacity = DesignTokens.Opacity.paneBackgroundDefault

    /// The platform draws its windows over a behind-window layer (the Mac): the setting exists there.
    public static let hasBehindWindowLayer: Bool = {
        #if os(macOS)
        true
        #else
        false
        #endif
    }()

    /// A fresh install's pane background on this platform.
    public static let `default` = PaneBackground(.default, opacity: defaultOpacity)

    /// The option drawn: the stored one, or Liquid Glass without a behind-window layer.
    public let option: Option
    /// The flat surfaces' fill opacity before their style's lift (a solid one is at 1): the Opacity
    /// setting within `opacityRange` (Translucent), 1 (Opaque); not used by Liquid Glass.
    public let opacity: Double

    /// The stored setting as a platform draws it.
    public init(_ stored: Option, opacity storedOpacity: Double, hasBehindWindowLayer: Bool = PaneBackground.hasBehindWindowLayer) {
        option = hasBehindWindowLayer ? stored : .liquidGlass
        opacity = option == .opaque ? 1 : Self.opacitySetting(storedOpacity)
    }

    /// The Opacity setting a stored value stands for: within `opacityRange`.
    public static func opacitySetting(_ stored: Double) -> Double {
        min(opacityRange.upperBound, max(opacityRange.lowerBound, stored))
    }

    /// The large surfaces take their flat style (Translucent, Opaque).
    public var flatSurfaces: Bool { option != .liquidGlass }

    /// A flat style's fill opacity: the opacity plus the style's lift, at most 1; 1 for a solid one.
    public func fillOpacity(_ flat: SurfaceStyle.FlatOpacity) -> Double {
        switch flat {
        case .pane(let lift): min(1, opacity + lift)
        case .solid: 1
        }
    }

    /// The behind-window material is in the window (not with Opaque).
    public var behindWindowBlur: Bool { option != .opaque }

    /// The window is opaque: with Opaque, and in full screen (nothing is behind it).
    public func opaqueWindow(fullScreen: Bool) -> Bool { fullScreen || option == .opaque }
}

extension PaneBackground {
    /// A row Settings › Appearance shows where the Glass appearance control was alone.
    public enum SettingsRow: Hashable, Sendable { case picker, glassAppearance, opacity }

    /// The picker, then directly under it the one control that acts on the selected option: Glass
    /// appearance with Liquid Glass, Opacity with Translucent, none with Opaque. Without a
    /// behind-window layer (the iPad) there is no picker, and Glass appearance acts on the plates.
    public static func settingsRows(_ selected: Option, hasBehindWindowLayer: Bool = PaneBackground.hasBehindWindowLayer) -> [SettingsRow] {
        guard hasBehindWindowLayer else { return [.glassAppearance] }
        switch selected {
        case .liquidGlass: return [.picker, .glassAppearance]
        case .translucent: return [.picker, .opacity]
        case .opaque: return [.picker]
        }
    }
}

extension SurfaceToken {
    /// The style the surface is drawn with: its flat style while the pane background draws flat
    /// surfaces or the surface lies `underCanvas` (a surface without one keeps its own), else the
    /// glass appearance level's.
    public func style(_ appearance: GlassAppearance, _ background: PaneBackground, underCanvas: Bool = false) -> SurfaceStyle {
        if background.flatSurfaces || underCanvas, let flat = flatStyle { return flat }
        return style(appearance)
    }
}

private struct PaneBackgroundKey: EnvironmentKey {
    static let defaultValue = PaneBackground.default
}

extension EnvironmentValues {
    /// The pane background large surfaces and the Mac window are drawn with; injected at window
    /// roots by `yahuiThemeRoot()`.
    public var paneBackground: PaneBackground {
        get { self[PaneBackgroundKey.self] }
        set { self[PaneBackgroundKey.self] = newValue }
    }
}
