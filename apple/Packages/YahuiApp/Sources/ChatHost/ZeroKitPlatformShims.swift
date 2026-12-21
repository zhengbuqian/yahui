import CoreGraphics
import SwiftUI
import ZeroKitCore
#if os(macOS)
import AppKit
import ZeroKitMac
#elseif os(iOS)
import UIKit
import ZeroKitIOS
#endif

/// The canvas a ZeroKit page draws in: `ZeroKitCanvasView` on the Mac, `ZeroKitIOSCanvasView` on touch.
@MainActor public protocol ZeroKitCanvasHost: AnyObject {
    var compositor: Compositor { get }
    var lastScene: RenderScene? { get }
    func requestRender(immediateWake: Bool)
    /// The canvas draws no frames.
    var isRenderingIdle: Bool { get }
    /// Frames drawn per second while it draws.
    var framesPerSecond: Double { get }
}

#if os(macOS)
extension ZeroKitCanvasView: ZeroKitCanvasHost {
    public var isRenderingIdle: Bool { isDisplayLinkPaused }
    public var framesPerSecond: Double { liveFPS }
}
#elseif os(iOS)
extension ZeroKitIOSCanvasView: ZeroKitCanvasHost {
    public var isRenderingIdle: Bool { isIdleSuspended }
    public var framesPerSecond: Double { currentFPS }
}
#endif

/// A SwiftUI colour as the sRGB components the canvas draws with.
enum ZeroKitColorShim {
    static func srgba(_ color: Color) -> SIMD4<Float> {
        #if os(macOS)
        let c = NSColor(color).usingColorSpace(.sRGB) ?? NSColor.white
        #else
        let c = UIColor(color)
        #endif
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return SIMD4<Float>(Float(r), Float(g), Float(b), Float(a))
    }
}
