import CoreGraphics
import DesignSystem
import Testing
@testable import ShellUI

/// The touch tab row in a narrow window: a tab keeps a readable width (the selected one the wider), the
/// strip scrolls sideways when they do not fit, and the selected tab is kept in view. The Mac's widths do
/// not change.
@Suite("Tab strip scroll")
struct TabStripScrollTests {
    /// The Mac's tabs share the capsule however narrow (and truncate).
    @Test func theMacSharesTheCapsule() {
        let content: [CGFloat] = [200, 200, 200, 200, 200, 200]
        #expect(TabWidth.fill.widths(content: content, available: 600, contentMax: 260, fillMin: 260) == Array(repeating: 100, count: 6))
        #expect(TabWidth.fixed.widths(content: [80, 300], available: 600, contentMax: 260, fillMin: 260) == [80, 260])
    }

    /// By touch the selected tab keeps its tile, about eight characters and its close button (148 pt); a tab
    /// that is not selected its tile and about six characters, with no close button (114 pt).
    @Test func twoMinimumsFromTheLayoutTokens() {
        #expect(TabWidth.touchMinimum == 148)
        #expect(TabWidth.touchMinimumUnselected == 114)
    }

    /// The tabs share the room equally; past that the selected tab keeps its minimum and the others share
    /// what is left down to theirs; then the strip scrolls.
    @Test func theTabsShareTheRoomDownToTheirMinimums() {
        let wide = TabWidth.touch(room: 1200, count: 5, selected: 2)
        #expect(wide.widths == Array(repeating: 240, count: 5) && !wide.scrolls, "room enough: equal shares")
        let tight = TabWidth.touch(room: 600, count: 5, selected: 0)
        #expect(tight.widths == [148] + Array(repeating: 114, count: 4) && tight.scrolls, "452 for four: under their minimum")
        let shared = TabWidth.touch(room: 700, count: 5, selected: 4)
        #expect(shared.widths == Array(repeating: 138, count: 4) + [148] && !shared.scrolls, "the selected tab first, the rest share")
        let none = TabWidth.touch(room: 400, count: 4, selected: nil)
        #expect(none.widths == Array(repeating: 114, count: 4) && none.scrolls, "nothing selected: the narrower minimum")
        let one = TabWidth.touch(room: 100, count: 1, selected: 0)
        #expect(one.widths == [148] && one.scrolls, "one tab keeps its minimum too")
        #expect(TabWidth.touch(room: 900, count: 0, selected: nil).widths.isEmpty)
    }

    /// How many tabs fit before the strip scrolls: one selected at its minimum, the rest at theirs
    /// (1 + floor((room − 148) / 114)); one more scrolls. The same rule on every device: only the room differs.
    @Test func howManyFit() {
        let fits: [(room: CGFloat, tabs: Int)] = [(1200, 10), (872, 7), (1004, 8), (676, 5), (775, 6), (447, 3), (568, 4), (493, 4)]
        for (room, n) in fits {
            for selected in [0, n - 1] {
                #expect(!TabWidth.touch(room: room, count: n, selected: selected).scrolls, "\(n) tabs fit in \(room)")
                #expect(TabWidth.touch(room: room, count: n + 1, selected: selected).scrolls, "\(n + 1) tabs scroll in \(room)")
            }
            let w = TabWidth.touch(room: room, count: n, selected: 0).widths
            #expect(abs(w.reduce(0, +) - room) < 0.001, "they fill the strip: \(w)")
            #expect(w.dropFirst().allSatisfy { $0 >= TabWidth.touchMinimumUnselected } && w[0] >= TabWidth.touchMinimum)
        }
    }

    /// The strip's room on the iPads' screens in landscape, the window filling the screen, the sidebar and the
    /// inspector hidden: the screen less the row's insets, Toggle Sidebar, three gaps, the capsule's padding, New
    /// Tab and Show Inspector (touch sizes). At that room as many tabs as fit at 148 pt for the selected one and
    /// 114 pt for the others; one more scrolls, every tab at its minimum.
    @Test func theIPadScreens() {
        typealias L = DesignTokens.Layout
        // The iPad's touch sizes (`Platform.touch`: at least 44 pt).
        let button = max(L.macRoundButton, 44), toggle = max(L.macSidebarToggle, 44)
        let chrome = 2 * L.macSidebarInset + toggle + 3 * L.macTabbarSpacing + 2 * L.macTabCapsulePadding + 2 * button
        let screens: [(width: CGFloat, tabs: Int)] = [(1376, 10), (1210, 8), (1133, 8), (951, 6)]
        for (screen, n) in screens {
            let room = screen - chrome
            let fit = TabWidth.touch(room: room, count: n, selected: n / 2)
            #expect(!fit.scrolls, "\(n) tabs fit on a \(screen) pt screen (room \(room))")
            #expect(fit.widths[n / 2] >= 148 && fit.widths.enumerated().allSatisfy { $0.offset == n / 2 || $0.element >= 114 })
            let past = TabWidth.touch(room: room, count: n + 1, selected: n / 2)
            #expect(past.scrolls, "\(n + 1) tabs scroll on a \(screen) pt screen")
            #expect(past.widths == (0...n).map { CGFloat($0 == n / 2 ? 148 : 114) }, "past the room: each at its minimum")
        }
    }

    /// The selection's fill lies on the selected tab as the row lays it out; another selection moves it from
    /// that tab's place to the other's (the row's spring animates both together).
    @Test func theSelectionsFillLiesOnTheSelectedTab() {
        // 700 pt, five tabs: the selected one 148, the others 138.
        let at = { (s: Int?) in TabWidth.touchSelection(room: 700, count: 5, selected: s).map { [$0.x, $0.width] } }
        #expect(at(0) == [0, 148])
        #expect(at(2) == [276, 148])
        #expect(at(4) == [552, 148])
        #expect(at(nil) == nil && at(5) == nil, "no selected tab: no fill")
        for room: CGFloat in [400, 700, 1030, 1196] {
            for s in 0..<6 {
                let w = TabWidth.touch(room: room, count: 6, selected: s).widths
                let f = TabWidth.touchSelection(room: room, count: 6, selected: s)
                #expect(f?.x == w[..<s].reduce(0, +) && f?.width == w[s], "room \(room), tab \(s)")
            }
        }
    }

    @Test func dragAndFling() {
        // Six tabs of 148 in 600: the strip rests between 0 and -288.
        #expect(TabStripScroll.range(room: 600, content: 888) == -288...0)
        #expect(TabStripScroll.range(room: 600, content: 400) == 0...0, "it fits: no scroll")
        #expect(TabStripScroll.dragged(-100, room: 600, content: 888) == -100)
        #expect(TabStripScroll.dragged(40, room: 600, content: 888) == 40 * TabStripScroll.rubber, "past the start: rubber band")
        #expect(TabStripScroll.dragged(-388, room: 600, content: 888) == -288 - 100 * TabStripScroll.rubber)
    }

    /// The release's coast, frame by frame at 120 Hz until it rests: where, after how long, and each frame's place.
    func coast(from x: CGFloat, velocity: CGFloat, room: CGFloat = 600, content: CGFloat = 2000) -> (rest: CGFloat, seconds: Double, path: [CGFloat]) {
        var c = TabStripScroll.Coast(x: x, velocity: velocity)
        var path: [CGFloat] = [x], frames = 0
        while !c.step(1.0 / 120, room: room, content: content), frames < 2400 {
            path.append(c.x)
            frames += 1
        }
        return (c.x, Double(frames) / 120, path)
    }

    /// Let go with speed, the strip keeps it and slows as a scroll view does (its normal deceleration rate): it goes
    /// on about v / 2 points, for well over a second, each frame less far, and rests where it stops, wherever that is
    /// (no tab's edge, no page). Let go still, it rests at once where it is.
    @Test func aReleaseGoesOnAndSlowsLikeAScrollView() {
        #expect(TabStripScroll.deceleration == 0.998)
        let fast = coast(from: -300, velocity: -1000)
        #expect(abs(fast.rest - (-300 - 500)) < 5, "about v / 2 further: \(fast.rest)")
        #expect(fast.seconds > 2 && fast.seconds < 4, "it slows for seconds: \(fast.seconds)")
        let steps = zip(fast.path, fast.path.dropFirst()).map { $0 - $1 }
        #expect(steps.allSatisfy { $0 >= 0 }, "always the same way")
        #expect(zip(steps, steps.dropFirst()).allSatisfy { $0 >= $1 }, "each frame less far")
        let after = coast(from: -300, velocity: -1000).path
        #expect(after.count > 120 && abs(after[120] - after[108]) > 1, "still moving a second after the release")
        // Two releases end at places that differ by what the finger gave them, to the point.
        let slow = coast(from: -300, velocity: -400)
        #expect(abs(slow.rest - (-300 - 200)) < 3, "\(slow.rest)")
        #expect(abs(coast(from: -300, velocity: -401).rest - slow.rest) > 0.3, "a little faster goes a little further")
        let still = coast(from: -123.4, velocity: 0)
        #expect(still.rest == -123.4 && still.seconds == 0, "let go still: rests where it is")
        #expect(coast(from: -123.4, velocity: 3).rest == -123.4, "below the rest speed: rests where it is")
        #expect(coast(from: -300, velocity: 1000).rest > -300, "the other way too")
    }

    /// A release that reaches an end goes past it and springs back to it; a rubber band let go comes back to its
    /// end; where the tabs fit, the strip comes back to its start. It rests exactly at the end.
    @Test func pastAnEndItSpringsBack() {
        let toEnd = coast(from: -1300, velocity: -1000, room: 600, content: 2000)
        #expect(toEnd.rest == -1400, "rests at the end: \(toEnd.rest)")
        #expect((toEnd.path.min() ?? 0) < -1400, "it went past the end first")
        #expect(toEnd.seconds < 2, "and came back within a second or so: \(toEnd.seconds)")
        let band = coast(from: 30, velocity: 0, room: 600, content: 888)
        #expect(band.rest == 0 && band.path.allSatisfy { $0 >= 0 }, "a rubber band comes back to the start, not past it")
        #expect(coast(from: -320, velocity: 0, room: 600, content: 888).rest == -288, "and to the end")
        #expect(coast(from: 20, velocity: 0, room: 600, content: 400).rest == 0, "the tabs fit: back to the start")
        #expect(coast(from: 0, velocity: 800, room: 600, content: 400).rest == 0, "a fling where they fit comes back")
    }

    /// Where the tabs fit, a drag gives at the rubber band's rate at first, slows, and never passes `fitGive`,
    /// the same either way; a release springs back. Where they do not fit, past an end: the rubber band's rate.
    @Test func aLightBounceWhereTheTabsFit() {
        let limit = TabStripScroll.fitGive
        #expect(limit == 48)
        var last: CGFloat = 0
        for d in stride(from: 10, through: 5000, by: 10) {
            let right = TabStripScroll.dragged(CGFloat(d), room: 600, content: 400)
            #expect(right > last && right <= limit, "\(d) pt: \(right)")
            #expect(TabStripScroll.dragged(-CGFloat(d), room: 600, content: 400) == -right, "the same to the left")
            last = right
        }
        let at200 = TabStripScroll.dragged(200, room: 600, content: 400)
        #expect(at200 > 25 && at200 < 40, "a 200 pt drag gives about 30: \(at200)")
        #expect(abs(TabStripScroll.dragged(1, room: 600, content: 400) - TabStripScroll.rubber) < 0.02, "at first the rubber band's rate")
        #expect(TabStripScroll.dragged(200, room: 600, content: 600) == at200, "just fits")
        #expect(coast(from: at200, velocity: 0, room: 600, content: 400).rest == 0, "the release springs back")
        // One point too wide: it scrolls, and past either end the rubber band has no limit.
        #expect(TabStripScroll.dragged(200, room: 600, content: 601) == 200 * TabStripScroll.rubber)
        #expect(TabStripScroll.dragged(-201, room: 600, content: 601) == -1 - 200 * TabStripScroll.rubber)
        #expect(TabStripScroll.dragged(-0.5, room: 600, content: 601) == -0.5, "inside the range: the finger's")
    }

    /// An edge fades the tabs out by how far they go on past it, up to `fadeWidth`: none at an end the strip has
    /// reached (or pulled past), none where the tabs fit, following the offset point by point.
    @Test func theEdgesFadeWhereTabsGoOnPastThem() {
        let w = TabStripScroll.fadeWidth
        #expect(w == 16)
        func fade(_ scroll: CGFloat, content: CGFloat = 888) -> [CGFloat] {
            let f = TabStripScroll.fade(scroll: scroll, room: 600, content: content)
            return [f.leading, f.trailing]
        }
        // Six tabs of 148 in 600: the strip rests between 0 and -288.
        #expect(fade(0) == [0, 1], "at the start: only the end fades")
        #expect(fade(30) == [0, 1], "pulled past the start")
        #expect(fade(-8) == [0.5, 1], "8 pt past the start: half")
        #expect(fade(-144) == [1, 1])
        #expect(fade(-280) == [1, 0.5], "8 pt short of the end: half")
        #expect(fade(-288) == [1, 0], "at the end: only the start fades")
        #expect(fade(-318) == [1, 0], "pulled past the end")
        for scroll in [0, 30, -30, 200] as [CGFloat] {
            #expect(fade(scroll, content: 400) == [0, 0], "the tabs fit: no fade at \(scroll)")
            #expect(fade(scroll, content: 600) == [0, 0], "just fit: no fade at \(scroll)")
        }
        var previous = fade(0)
        for scroll in stride(from: CGFloat(0), through: -288, by: -1) {
            let f = fade(scroll)
            #expect(abs(f[0] - previous[0]) <= 1 / w + 1e-9 && abs(f[1] - previous[1]) <= 1 / w + 1e-9, "continuous at \(scroll)")
            previous = f
        }
    }

    /// The selected tab is brought whole into view with a margin, moving the strip as little as it can.
    @Test func theSelectedTabIsKeptInView() {
        let w: CGFloat = 148
        // The fifth tab (x 592) at rest: off the end; the strip moves so it ends 16 short of the capsule's end.
        #expect(TabStripScroll.reveal(x: 592, width: w, scroll: 0, room: 600, content: 888) == 600 - 16 - 592 - w)
        // Already in view: nothing moves.
        #expect(TabStripScroll.reveal(x: 148, width: w, scroll: 0, room: 600, content: 888) == 0)
        // Scrolled to the end, the first tab selected: back to the start (not past it).
        #expect(TabStripScroll.reveal(x: 0, width: w, scroll: -288, room: 600, content: 888) == 0)
        // The last tab: the strip's end, not past it.
        #expect(TabStripScroll.reveal(x: 740, width: w, scroll: 0, room: 600, content: 888) == -288)
        // No room measured yet: as it is.
        #expect(TabStripScroll.reveal(x: 740, width: w, scroll: -10, room: 0, content: 888) == -10)
    }

    /// The tabs' places come from their widths in the order drawn, not from the x read back from
    /// geometry, which moved with the strip's scroll (a reveal answering it never came to rest).
    @Test func theTabsAreLaidFromTheirWidths() {
        let read: [String: CGRect] = [
            "bench": CGRect(x: 20, y: 4, width: 148, height: 36),
            "logs": CGRect(x: 168, y: 4, width: 148, height: 36),
            "docs": CGRect(x: -999, y: 4, width: 160, height: 36),
        ]
        let laid = TabStripScroll.lay(["bench", "logs", "notes", "docs"], measured: read)
        #expect(laid["bench"] == CGRect(x: 0, y: 4, width: 148, height: 36))
        #expect(laid["logs"] == CGRect(x: 148, y: 4, width: 148, height: 36))
        #expect(laid["notes"] == nil, "not measured yet: no frame, no room")
        #expect(laid["docs"] == CGRect(x: 296, y: 4, width: 160, height: 36))
        // Laid at a scroll, the reveal keeps the strip where it put it.
        let room: CGFloat = 400, content: CGFloat = 456
        let scroll = TabStripScroll.reveal(x: laid["docs"]!.minX, width: 160, scroll: 0, room: room, content: content)
        #expect(scroll == -56)
        #expect(TabStripScroll.reveal(x: laid["docs"]!.minX, width: 160, scroll: scroll, room: room, content: content) == scroll)
    }

    /// The reveal answers the selected tab moving in the row, not the last bits of widths read back
    /// while the strip moves (after a scroll it took the strip back to the selected tab).
    @Test func aRevealAnswersAMoveNotNoise() {
        let at = TabStripScroll.Place(CGRect(x: 592, y: 4, width: 148, height: 36))
        #expect(at == TabStripScroll.Place(CGRect(x: 592.000000000001, y: 4, width: 147.99999999999997, height: 36)))
        #expect(at != TabStripScroll.Place(CGRect(x: 444, y: 4, width: 148, height: 36)), "a tab closed before it")
        #expect(at != TabStripScroll.Place(CGRect(x: 592, y: 4, width: 120, height: 36)), "the widths shared anew")
        #expect(at != TabStripScroll.Place(nil), "not measured yet")
    }
}
