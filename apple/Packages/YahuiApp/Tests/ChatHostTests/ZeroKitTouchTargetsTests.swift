import CoreGraphics
import Testing
import ZeroKitCore
@testable import ChatHost

@Suite("ZeroKit touch targets")
struct ZeroKitTouchTargetsTests {
    private func button(_ id: String, _ r: CGRect, clip: CGRect? = nil, role: AXRole = .button, z: Int = 8) -> HitRegion {
        HitRegion(id: id, rectPt: r, clipRectPt: clip, zOrder: z, role: role, label: id)
    }

    private func rects(_ regions: [HitRegion]) -> [String: CGRect] {
        Dictionary(uniqueKeysWithValues: regions.map { ($0.id, $0.rectPt) })
    }

    /// Acting regions of `sized` pairwise apart, each holding its drawn rect and inside its clip.
    private func expectSound(_ drawn: [HitRegion], _ sized: [HitRegion]) {
        let acting = sized.filter { ZeroKitTouchKeyboardRule.acts($0.role) }
        for (i, a) in acting.enumerated() {
            for b in acting[(i + 1)...] where !a.rectPt.contains(b.rectPt) && !b.rectPt.contains(a.rectPt) {
                let overlap = a.rectPt.intersection(b.rectPt)
                #expect(overlap.isNull || overlap.width < 0.001 || overlap.height < 0.001, "\(a.id) and \(b.id) overlap: \(overlap)")
            }
        }
        for (d, s) in zip(drawn, sized) {
            #expect(s.rectPt.insetBy(dx: -0.001, dy: -0.001).contains(d.rectPt), "\(s.id) keeps its drawn rect")
            guard let clip = s.clipRectPt else { continue }
            if d.rectPt.intersects(clip) {
                #expect(clip.insetBy(dx: -0.001, dy: -0.001).contains(s.rectPt), "\(s.id) inside its clip")
            } else {
                #expect(s.rectPt == d.rectPt, "\(s.id) is not drawn: it does not grow")
            }
        }
    }

    /// A row of four small buttons side by side (30×18, 6 pt apart): each takes taps 44 pt high, and sideways up to the
    /// middle of the gap to its neighbours; the outer ones grow outward to half of what 44 pt needs. A lone control far
    /// away is 44×44 around its centre; the message body under them neither grows nor stops them.
    @Test func aRowOfSmallControlsGrowsToTouchSizeSplittingTheGapsInsideItsClip() {
        let row = CGRect(x: 0, y: 100, width: 390, height: 60)
        var regions = [HitRegion(id: "body", rectPt: CGRect(x: 0, y: 90, width: 390, height: 300), zOrder: 1, role: .group, label: "body")]
        for (i, x) in [200.0, 236, 272, 308].enumerated() {
            regions.append(button("b\(i)", CGRect(x: x, y: 121, width: 30, height: 18), clip: row))
        }
        regions.append(button("lone", CGRect(x: 40, y: 300, width: 20, height: 16), role: .link))
        let sized = ZeroKitTouchTargets.sized(regions)
        let r = rects(sized)
        #expect(r["body"] == regions[0].rectPt)
        for i in 0..<4 {
            let b = r["b\(i)"]!
            #expect(abs(b.height - 44) < 0.001 && abs(b.midY - 130) < 0.001, "b\(i): \(b)")
        }
        #expect(abs(r["b0"]!.minX - 193) < 0.001 && abs(r["b0"]!.maxX - 233) < 0.001)
        #expect(abs(r["b1"]!.minX - 233) < 0.001 && abs(r["b1"]!.maxX - 269) < 0.001)
        #expect(abs(r["b2"]!.minX - 269) < 0.001 && abs(r["b2"]!.maxX - 305) < 0.001)
        #expect(abs(r["b3"]!.minX - 305) < 0.001 && abs(r["b3"]!.maxX - 345) < 0.001)
        #expect(r["lone"] == CGRect(x: 28, y: 286, width: 44, height: 44))
        expectSound(regions, sized)
    }

    /// The clip bounds the growth (a row 30 pt high keeps its buttons 30 pt high). A control just past the clip (not
    /// drawn) does not grow into it.
    @Test func theClipBoundsTheGrowth() {
        let row = CGRect(x: 0, y: 100, width: 390, height: 30)
        let regions = [button("a", CGRect(x: 10, y: 106, width: 30, height: 18), clip: row),
                       button("b", CGRect(x: 360, y: 106, width: 24, height: 18), clip: row),
                       button("hidden", CGRect(x: 150, y: 132, width: 30, height: 18), clip: row)]
        let sized = ZeroKitTouchTargets.sized(regions)
        let r = rects(sized)
        #expect(r["a"] == CGRect(x: 3, y: 100, width: 44, height: 30))
        #expect(r["b"] == CGRect(x: 350, y: 100, width: 40, height: 30))
        #expect(r["hidden"] == regions[2].rectPt)
        expectSound(regions, sized)
    }

    /// A pill drawn on a header takes taps inside the header only; the header (a toggle 300×28) grows to 44 pt.
    /// Next to a control that does not grow toward it, a small one takes the whole gap.
    @Test func aControlOnAnotherStaysOnItAndALargeNeighbourLeavesTheGap() {
        let regions = [button("header", CGRect(x: 20, y: 200, width: 300, height: 28), role: .toggle, z: 5),
                       button("pill", CGRect(x: 250, y: 205, width: 40, height: 18), z: 9),
                       button("big", CGRect(x: 20, y: 400, width: 120, height: 50)),
                       button("small", CGRect(x: 150, y: 415, width: 20, height: 20))]
        let sized = ZeroKitTouchTargets.sized(regions)
        let r = rects(sized)
        #expect(r["header"] == CGRect(x: 20, y: 192, width: 300, height: 44))
        #expect(r["pill"] == CGRect(x: 248, y: 192, width: 44, height: 44))
        #expect(r["big"] == regions[2].rectPt)
        #expect(r["small"] == CGRect(x: 140, y: 403, width: 42, height: 44))
        expectSound(regions, sized)
    }

    /// A link in running text keeps its line (no growth up or down) and takes 4 pt more at each end; a button beside
    /// it still grows to 44 pt but leaves the link its rect.
    @Test func aLinkInRunningTextKeepsItsLine() {
        let text = CGRect(x: 0, y: 0, width: 390, height: 400)
        let regions = [button("link", CGRect(x: 120, y: 100, width: 60, height: 19.5), clip: text, role: .link),
                       button("copy", CGRect(x: 300, y: 130, width: 30, height: 18), clip: text)]
        let sized = ZeroKitTouchTargets.sized(regions, inline: ["link"])
        let r = rects(sized)
        #expect(r["link"] == CGRect(x: 116, y: 100, width: 68, height: 19.5))
        #expect(abs(r["copy"]!.height - 44) < 0.001 && abs(r["copy"]!.width - 44) < 0.001, "\(r["copy"]!)")
        expectSound(regions, sized)
        // Not marked inline, the same link grows as a control does.
        #expect(rects(ZeroKitTouchTargets.sized(regions))["link"]!.height == 44)
    }

    /// Controls stacked closer than 44 pt split the gap up and down.
    @Test func stackedControlsSplitTheGapUpAndDown() {
        let regions = [button("top", CGRect(x: 100, y: 100, width: 60, height: 20)),
                       button("bottom", CGRect(x: 100, y: 130, width: 60, height: 20))]
        let r = rects(ZeroKitTouchTargets.sized(regions))
        #expect(r["top"] == CGRect(x: 100, y: 88, width: 60, height: 37))
        #expect(r["bottom"] == CGRect(x: 100, y: 125, width: 60, height: 37))
    }
}
