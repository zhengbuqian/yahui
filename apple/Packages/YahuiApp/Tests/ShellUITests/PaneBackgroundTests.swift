#if canImport(AppKit)
import AppKit
#endif
import DesignSystem
import Foundation
import SwiftUI
import Testing

/// Settings › Appearance › Pane background: a fresh install's choice, the opacity rules, what each
/// option draws (the surfaces' styles, the window's opacity and ground, the behind-window material), which
/// control Settings shows under the picker, and that a platform without a behind-window layer (the
/// iPad) has no such setting. The look, and a switch in open windows, are checked by real clicks.
@Suite("Pane background")
struct PaneBackgroundTests {
    private typealias Option = PaneBackground.Option
    private let large: [SurfaceToken] = [.plate, .plateFocused, .sidebarPeek]
    private let small: [SurfaceToken] = [.tabCapsule, .roundButton, .tabSelected, .sidebarSelection, .toast]

    private func mac(_ option: Option, _ opacity: Double = 0.8) -> PaneBackground {
        PaneBackground(option, opacity: opacity, hasBehindWindowLayer: true)
    }

    private func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

    @Test func aFreshInstallIsTranslucentAtFiftyPercent() {
        #expect(Option.default == .translucent)
        #expect(PaneBackground.defaultOpacity == 0.5)
        #expect(PaneBackground.default == mac(.translucent, 0.5), "the Mac, where these tests run")
    }

    @Test func theOpacityIsFiftyToOneHundredPercent() {
        #expect(PaneBackground.opacityRange == 0.5...1)
        #expect(mac(.translucent, 0.65).opacity == 0.65)
        #expect(mac(.translucent, 0.3).opacity == 0.5, "below the slider: its lowest value")
        #expect(mac(.translucent, 1.4).opacity == 1, "above the slider: its highest value")
        #expect(PaneBackground.opacitySetting(0.2) == 0.5 && PaneBackground.opacitySetting(2) == 1)
    }

    @Test func theFocusedPlateIsEightPointsMoreOpaqueAtMostOneHundred() {
        guard case .flat(_, let focused)? = SurfaceToken.plateFocused.flatStyle,
              case .flat(_, let plate)? = SurfaceToken.plate.flatStyle else {
            Issue.record("the plates have no flat style")
            return
        }
        #expect(focused == .pane(lift: 0.08) && plate == .pane(lift: 0))
        let at80 = mac(.translucent, 0.8)
        #expect(close(at80.fillOpacity(plate), 0.8))
        #expect(close(at80.fillOpacity(focused), 0.88))
        #expect(close(mac(.translucent, 0.5).fillOpacity(focused), 0.58))
        #expect(mac(.translucent, 0.95).fillOpacity(focused) == 1, "capped")
        #expect(mac(.translucent, 1).fillOpacity(focused) == 1)
    }

    @Test func opaqueFillsAtOneHundredPercentWhateverTheSlider() {
        let opaque = mac(.opaque, 0.6)
        #expect(opaque.opacity == 1)
        #expect(opaque.fillOpacity(.pane(lift: 0)) == 1 && opaque.fillOpacity(.pane(lift: 0.08)) == 1)
    }

    @Test func liquidGlassKeepsEverySurfaceAtItsGlassAppearanceLevel() {
        let glass = mac(.liquidGlass)
        for level in GlassAppearance.allCases {
            for token in SurfaceToken.allCases { #expect(token.style(level, glass) == token.style(level), "\(token) \(level)") }
            for token in large {
                guard case .glass = token.style(level, glass) else { Issue.record("\(token) at \(level) is not glass"); continue }
            }
        }
    }

    @Test func translucentAndOpaqueDrawTheLargeSurfacesAsTheCanvasWithoutGlass() {
        for option in [Option.translucent, .opaque] {
            let background = mac(option)
            #expect(background.flatSurfaces)
            for level in GlassAppearance.allCases {
                #expect(SurfaceToken.plate.style(level, background) == .flat(fill: .nativeCanvas, opacity: .pane(lift: 0)))
                #expect(SurfaceToken.plateFocused.style(level, background) == .flat(fill: .nativeCanvas, opacity: .pane(lift: 0.08)))
                #expect(SurfaceToken.sidebarPeek.style(level, background) == .flat(fill: .nativeCanvas, opacity: .solid))
                for token in small { #expect(token.style(level, background) == token.style(level), "\(token) keeps its look") }
            }
        }
    }

    /// A plate under a canvas that redraws as a whole (a natively drawn chat) is flat in every option and at
    /// every glass level: glass under it would be composited again for each of the canvas's frames.
    @Test func aPlateUnderACanvasIsFlatInEveryOption() {
        for option in Option.allCases {
            let background = mac(option, 0.7)
            for level in GlassAppearance.allCases {
                #expect(SurfaceToken.plate.style(level, background, underCanvas: true) == .flat(fill: .nativeCanvas, opacity: .pane(lift: 0)),
                        "\(option) \(level)")
                #expect(SurfaceToken.plateFocused.style(level, background, underCanvas: true)
                        == .flat(fill: .nativeCanvas, opacity: .pane(lift: 0.08)), "\(option) \(level)")
                for token in small {
                    #expect(token.style(level, background, underCanvas: true) == token.style(level, background), "\(token) has no flat style")
                }
            }
        }
        #expect(SurfaceToken.plate.style(.standard, mac(.liquidGlass)) == SurfaceToken.plate.style(.standard), "a plate over anything else keeps its glass")
    }

    /// The peek floats over pane content: a translucent fill let the terminal text run into its rows.
    @Test func thePeekIsSolidInBothFlatOptionsAtAnyOpacity() {
        for option in [Option.translucent, .opaque] {
            for opacity in [0.5, 0.65, 0.8, 1] {
                let background = mac(option, opacity)
                for level in GlassAppearance.allCases {
                    guard case .flat(_, let fill) = SurfaceToken.sidebarPeek.style(level, background) else {
                        Issue.record("the peek is not flat: \(option) \(level)")
                        continue
                    }
                    #expect(background.fillOpacity(fill) == 1, "\(option) at \(opacity), \(level)")
                }
            }
        }
    }

    #if canImport(AppKit)
    /// Opaque (and full screen) paints the window with `native-backdrop`: equal to the plates' fill,
    /// the plates' edges and the gaps between them disappeared. It is darker by a step the eye sees.
    @Test func theOpaqueWindowsGroundIsDarkerThanThePlatesInEveryTheme() throws {
        guard case .flat(let plateFill, _)? = SurfaceToken.plate.flatStyle else {
            Issue.record("the plate has no flat style")
            return
        }
        for theme in Theme.all {
            let ground = try #require(srgb(theme.value(.nativeBackdrop), theme.appearance))
            let plate = try #require(srgb(theme.value(plateFill), theme.appearance))
            #expect(lightness(plate) - lightness(ground) >= 4, "\(theme.id): ground \(ground), plate \(plate)")
        }
    }

    /// CIE L* (0...100) of sRGB components: the lightness two large flat areas are told apart by.
    private func lightness(_ srgb: [Double]) -> Double {
        let linear = srgb.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        let y = 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        return y > 216.0 / 24389 ? 116 * cbrt(y) - 16 : y * 24389 / 27
    }

    /// A colour value's sRGB components as drawn in a theme's appearance.
    private func srgb(_ value: ColorValue, _ appearance: ThemeAppearance) -> [Double]? {
        let color = NSColor(value.color)
        var components: [Double]?
        NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            if let c = color.usingColorSpace(.sRGB) {
                components = [c.redComponent, c.greenComponent, c.blueComponent].map(Double.init)
            }
        }
        return components
    }
    #endif

    @Test func onlyOpaqueTakesTheBlurAwayAndMakesTheWindowOpaque() {
        #expect(!mac(.liquidGlass).opaqueWindow(fullScreen: false))
        #expect(!mac(.translucent).opaqueWindow(fullScreen: false))
        #expect(mac(.opaque).opaqueWindow(fullScreen: false))
        for option in Option.allCases { #expect(mac(option).opaqueWindow(fullScreen: true), "full screen: \(option)") }
        #expect(mac(.liquidGlass).behindWindowBlur && mac(.translucent).behindWindowBlur)
        #expect(!mac(.opaque).behindWindowBlur)
    }

    @Test func settingsShowsTheSelectedOptionsControlDirectlyUnderThePicker() {
        #expect(PaneBackground.settingsRows(.liquidGlass, hasBehindWindowLayer: true) == [.picker, .glassAppearance])
        #expect(PaneBackground.settingsRows(.translucent, hasBehindWindowLayer: true) == [.picker, .opacity])
        #expect(PaneBackground.settingsRows(.opaque, hasBehindWindowLayer: true) == [.picker])
    }

    @Test func withoutABehindWindowLayerThereIsNoSettingAndThePlatesStayGlass() {
        #expect(PaneBackground.hasBehindWindowLayer, "the Mac, where these tests run")
        for option in Option.allCases {
            #expect(PaneBackground.settingsRows(option, hasBehindWindowLayer: false) == [.glassAppearance])
            let pad = PaneBackground(option, opacity: 0.6, hasBehindWindowLayer: false)
            #expect(pad.option == .liquidGlass)
            #expect(!pad.flatSurfaces && pad.behindWindowBlur)
            for token in large { #expect(token.style(.standard, pad) == token.style(.standard)) }
        }
    }
}
