#if os(macOS)
import AppKit
#endif
import Observation
import SwiftUI
import ZeroKitCore

/// The pointer a ZeroKit page wants where the pointer is: an I-beam over selectable text, a pointing hand over
/// something clickable, else the arrow.
public enum ZeroKitPointerKind: Equatable, Sendable {
    case text
    case link
    case plain

    #if os(macOS)
    /// The kind of the cursor a page controller's `preferredCursor(for:pointPt:)` returns.
    @MainActor public init(_ cursor: NSCursor?) {
        if cursor == NSCursor.iBeam {
            self = .text
        } else if cursor == NSCursor.pointingHand {
            self = .link
        } else {
            self = .plain
        }
    }

    var pointerStyle: PointerStyle {
        switch self {
        case .text: .horizontalText
        case .link: .link
        case .plain: .default
        }
    }

    /// The cursor of this kind.
    @MainActor var cursor: NSCursor {
        switch self {
        case .text: .iBeam
        case .link: .pointingHand
        case .plain: .arrow
        }
    }
    #endif
}

/// The pointer kind of one ZeroKit canvas, observable by SwiftUI. Only a change of the kind is published.
@MainActor @Observable
public final class ZeroKitPointerState {
    public private(set) var kind: ZeroKitPointerKind = .plain

    public init() {}

    func update(_ kind: ZeroKitPointerKind) {
        guard kind != self.kind else { return }
        self.kind = kind
    }
}

extension RenderContext {
    /// The id of the region `RenderScene.hitTest(pointPt:)` would return at `pointPt` in the scene being built.
    func currentHitID(at pointPt: CGPoint) -> String? {
        var best: HitRegion?
        for region in currentHitRegions where region.isEnabled && region.isInteractive {
            if let clip = region.clipRectPt, !clip.contains(pointPt) { continue }
            guard region.containsScreenPoint(pointPt) else { continue }
            if let b = best, region.zOrder < b.zOrder { continue }
            best = region
        }
        return best?.id
    }

    /// Registers `hit` for a control drawn as a shape (a pill, chip, header, row or icon button) and draws its
    /// pressed look: while the pointer holds the control down inside it (`pressedElementID`), a veil of `ink` over
    /// the region's rect, above the control's fill and hover look and under its label. With the page's text colour
    /// as `ink`, a held control reads darker on a light page and lighter on a dark one. Links drawn as text register
    /// with `registerHit` and take no veil: their hover underline stays while they are held.
    func registerButton(_ hit: HitRegion, radiusPt: Float, ink: SIMD4<Float>, opacity: Float = 1,
                        continuous: Bool = false, layer: RenderLayer = .cards) {
        registerHit(hit)
        drawPressedLook(hit, radiusPt: radiusPt, ink: ink, opacity: opacity, continuous: continuous, layer: layer)
    }

    /// `registerButton`'s pressed look alone, over `hit`'s rect as drawn (for a page that registers the region
    /// itself).
    func drawPressedLook(_ hit: HitRegion, radiusPt: Float, ink: SIMD4<Float>, opacity: Float = 1,
                         continuous: Bool = false, layer: RenderLayer = .cards) {
        guard pressedElementID == hit.id else { return }
        addRect(hit.rectPt, radiusPt: radiusPt, fill: SIMD4<Float>(ink.x, ink.y, ink.z, pressedVeilAlpha),
                opacity: opacity, continuous: continuous, clipPt: hit.clipRectPt, layer: layer)
    }
}

/// The opacity of the pressed-look veil.
private let pressedVeilAlpha: Float = 0.12

#if os(macOS)
/// SwiftUI's hosting view decides the pointer over the views it hosts, and with no pointer style it decides on
/// the arrow. This gives it the pointer the canvas wants, so both set the same one. The modifier observes only
/// `state`: a kind change re-evaluates this modifier, not the view that applies it.
struct ZeroKitPointerStyleModifier: ViewModifier {
    let state: ZeroKitPointerState

    func body(content: Content) -> some View {
        content.pointerStyle(state.kind.pointerStyle)
    }
}

extension View {
    /// Puts the pointer `state` asks for on this view only; views layered above it keep their own.
    func zeroKitPointerStyle(_ state: ZeroKitPointerState) -> some View {
        modifier(ZeroKitPointerStyleModifier(state: state))
    }
}
#endif
