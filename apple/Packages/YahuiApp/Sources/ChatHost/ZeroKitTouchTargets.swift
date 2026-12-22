import CoreGraphics
import ZeroKitCore

/// How a ZeroKit page is used: with a pointer (the Mac) or by touch. Set by the page's host.
public enum ZeroKitInputIdiom: Sendable, Equatable {
    case pointer
    case touch
}

/// Tap targets on touch. A region that acts on a tap (`acts`) and is drawn smaller than
/// `minimumSide` in either direction takes taps over a larger rect: its drawn rect grown around its centre to
/// `minimumSide`. The control is still drawn at its own size (and its pressed look with it). The grown rect:
///
/// - stays inside the region's clip (the row's or the view's);
/// - never covers another control: where two neighbours' grown rects would overlap they split the gap between their
///   drawn rects at its middle (one that does not grow toward the other leaves the gap to the one that does);
/// - for a control drawn inside another (a pill on a header), stays inside its container's rect.
///
/// Regions that do not act on a tap (a message's body) neither grow nor stop others: a grown control takes the taps
/// over them.
///
/// A link inside running text (`inline`) does not grow to `minimumSide`: grown, it would take taps on the lines above
/// and below it. It keeps its own line and takes `inlineSlop` more at each end of it, and stops others as a control
/// does.
enum ZeroKitTouchTargets {
    static let minimumSide: CGFloat = 44
    /// What a link in running text takes beyond each end of its drawn rect, inside its line.
    static let inlineSlop: CGFloat = 4

    /// The roles of the regions that act on a tap (a message's body acts on none).
    static func acts(_ role: AXRole) -> Bool {
        switch role {
        case .button, .toggle, .tab, .slider, .popUpButton, .menu, .menuItem, .link, .image, .textField, .textArea, .searchField:
            true
        default:
            false
        }
    }

    /// `regions` (drawn sizes, in registration order) with touch sizes, in the same order. `inline`: the ids of the
    /// links inside running text.
    static func sized(_ regions: [HitRegion], inline: Set<String> = []) -> [HitRegion] {
        let acting = regions.indices.filter { regions[$0].isEnabled && regions[$0].isInteractive && acts(regions[$0].role) }
        guard !acting.isEmpty else { return regions }
        let drawn = acting.map { regions[$0].rectPt }
        var rects = acting.map { inline.contains(regions[$0].id) ? slopped(regions[$0]) : grown(regions[$0]) }

        // Containers (the smallest larger control whose drawn rect holds a control's): what a contained control may
        // take is bounded by its container's final rect.
        var containerOf = [Int?](repeating: nil, count: acting.count)
        for a in acting.indices {
            var best: Int?
            for b in acting.indices where b != a && contains(drawn[b], drawn[a]) && area(drawn[b]) > area(drawn[a]) {
                if let c = best, area(drawn[c]) <= area(drawn[b]) { continue }
                best = b
            }
            containerOf[a] = best
        }

        // Neighbours (neither holds the other) split what both would take.
        for a in acting.indices {
            for b in (a + 1)..<acting.count where rects[a].intersects(rects[b]) {
                if contains(drawn[a], drawn[b]) || contains(drawn[b], drawn[a]) { continue }
                var ra = rects[a], rb = rects[b]
                split(&ra, drawn[a], &rb, drawn[b])
                rects[a] = ra
                rects[b] = rb
            }
        }

        for a in acting.indices {
            var c = containerOf[a]
            while let k = c {
                rects[a] = rects[a].intersection(rects[k])
                c = containerOf[k]
            }
        }

        var out = regions
        for (i, index) in acting.enumerated() where rects[i] != drawn[i] {
            out[index] = HitRegion(
                id: regions[index].id, rectPt: rects[i], clipRectPt: regions[index].clipRectPt, zOrder: regions[index].zOrder,
                role: regions[index].role, label: regions[index].label, value: regions[index].value,
                groupID: regions[index].groupID, isSelected: regions[index].isSelected, isEnabled: regions[index].isEnabled,
                isInteractive: regions[index].isInteractive, bodyPivotPt: regions[index].bodyPivotPt,
                bodyAngleRad: regions[index].bodyAngleRad)
        }
        return out
    }

    /// The drawn rect grown around its centre to `minimumSide` in each direction, inside the clip. A control drawn
    /// wholly outside its clip (not shown) keeps its drawn rect: it takes no taps on what is shown.
    private static func grown(_ r: HitRegion) -> CGRect {
        let d = r.rectPt
        let dx = max(0, (minimumSide - d.width) / 2), dy = max(0, (minimumSide - d.height) / 2)
        let g = d.insetBy(dx: -dx, dy: -dy)
        guard let clip = r.clipRectPt else { return g }
        return d.intersects(clip) ? g.intersection(clip) : d
    }

    /// A link in running text: its drawn rect with `inlineSlop` more at each end of its line, inside the clip.
    private static func slopped(_ r: HitRegion) -> CGRect {
        let d = r.rectPt
        let g = d.insetBy(dx: -inlineSlop, dy: 0)
        guard let clip = r.clipRectPt else { return g }
        return d.intersects(clip) ? g.intersection(clip) : d
    }

    /// Two neighbours whose grown rects `ra` and `rb` overlap: each gives up what lies past the middle of the gap
    /// between their drawn rects `da` and `db`, along the direction they are apart in (the wider gap).
    private static func split(_ ra: inout CGRect, _ da: CGRect, _ rb: inout CGRect, _ db: CGRect) {
        let gapX = max(db.minX - da.maxX, da.minX - db.maxX)
        let gapY = max(db.minY - da.maxY, da.minY - db.maxY)
        // Drawn over each other without one holding the other: nothing sensible to split.
        guard gapX >= 0 || gapY >= 0 else { return }
        if gapX >= gapY {
            if da.maxX <= db.minX {
                cut(lowMax: &ra, lowDrawn: da.maxX, highMin: &rb, highDrawn: db.minX, horizontal: true)
            } else {
                cut(lowMax: &rb, lowDrawn: db.maxX, highMin: &ra, highDrawn: da.minX, horizontal: true)
            }
        } else {
            if da.maxY <= db.minY {
                cut(lowMax: &ra, lowDrawn: da.maxY, highMin: &rb, highDrawn: db.minY, horizontal: false)
            } else {
                cut(lowMax: &rb, lowDrawn: db.maxY, highMin: &ra, highDrawn: da.minY, horizontal: false)
            }
        }
    }

    /// `low` lies before `high` along the axis; their drawn edges facing each other are at `lowDrawn` and `highDrawn`.
    /// The boundary is the gap's middle, or the edge of the one that does not reach it.
    private static func cut(lowMax low: inout CGRect, lowDrawn: CGFloat, highMin high: inout CGRect, highDrawn: CGFloat, horizontal: Bool) {
        let lowEnd = horizontal ? low.maxX : low.maxY
        let highStart = horizontal ? high.minX : high.minY
        guard lowEnd > highStart else { return }
        var boundary = (lowDrawn + highDrawn) / 2
        if lowEnd < boundary { boundary = lowEnd } else if highStart > boundary { boundary = highStart }
        if horizontal {
            if low.maxX > boundary { low.size.width = max(0, boundary - low.minX) }
            if high.minX < boundary { high = CGRect(x: boundary, y: high.minY, width: max(0, high.maxX - boundary), height: high.height) }
        } else {
            if low.maxY > boundary { low.size.height = max(0, boundary - low.minY) }
            if high.minY < boundary { high = CGRect(x: high.minX, y: boundary, width: high.width, height: max(0, high.maxY - boundary)) }
        }
    }

    private static func contains(_ outer: CGRect, _ inner: CGRect) -> Bool {
        outer.insetBy(dx: -0.5, dy: -0.5).contains(inner)
    }

    private static func area(_ r: CGRect) -> CGFloat { r.width * r.height }
}
