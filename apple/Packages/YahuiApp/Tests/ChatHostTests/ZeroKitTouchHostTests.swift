#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import Testing
import ZeroKitCore
import ZeroKitMac
@testable import ChatHost

/// The controller core as the touch host drives it (content insets, the touch scroller), drawn here in the Mac canvas.
@MainActor
@Suite("ZeroKit touch host", .serialized)
struct ZeroKitTouchHostTests {
    private func controller(rows: Int) -> ZeroKitChatController {
        let c = ZeroKitChatController(machineId: "m1", paneId: "p1", model: nil)
        var upserts: [String] = []
        for i in 0..<rows {
            upserts.append(#"{"id":"a\#(i)","position":"\#((i + 1) * 100)","revision":"1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"Message \#(i) line 1\n\nMessage \#(i) line 2"}}]}"#)
        }
        c.applyPush(.apply(headerJSON: #"{"info":{"title":"Touch"}}"#, upserts: upserts, removed: []))
        return c
    }

    private func canvas(_ c: ZeroKitChatController, _ size: CGSize) throws -> ZeroKitCanvasView {
        let v = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: size))
        v.controller = c
        c.canvasView = v
        v.layoutSubtreeIfNeeded()
        return v
    }

    @Test func theFirstRowStartsBelowTheTopInsetAndRowsScrollUnderIt() throws {
        let short = controller(rows: 2)
        short.contentInsetTop = 100
        let sv = try canvas(short, CGSize(width: 390, height: 700))
        _ = try sv.captureHeadlessSnapshot(scaleOverride: 2.0)
        let first = try #require(short.rowsOnScreenForTesting().first)
        #expect(first.id == "a0")
        #expect(abs(first.screenTop - 116) < 0.5)

        let long = controller(rows: 30)
        long.contentInsetTop = 100
        let lv = try canvas(long, CGSize(width: 390, height: 700))
        _ = try lv.captureHeadlessSnapshot(scaleOverride: 2.0)
        long.isAutoFollow = false
        long.scroll.snapTo(0)
        _ = try lv.captureHeadlessSnapshot(scaleOverride: 2.0)
        #expect(abs((long.rowsOnScreenForTesting().first?.screenTop ?? 0) - 116) < 0.5)
        long.scroll.snapTo(300)
        _ = try lv.captureHeadlessSnapshot(scaleOverride: 2.0)
        #expect((long.rowsOnScreenForTesting().first?.screenTop ?? 100) < 100)
    }

    @Test func aShrinkingViewportKeepsTheBottomWhileFollowing() throws {
        let c = controller(rows: 30)
        let v = try canvas(c, CGSize(width: 390, height: 700))
        _ = try v.captureHeadlessSnapshot(scaleOverride: 2.0)
        #expect(c.isAutoFollow)
        #expect(abs(c.scroll.offset - c.scroll.maxOffset) < 0.5)
        v.setFrameSize(NSSize(width: 390, height: 420))
        v.layoutSubtreeIfNeeded()
        _ = try v.captureHeadlessSnapshot(scaleOverride: 2.0)
        #expect(c.scroll.maxOffset > 0)
        #expect(abs(c.scroll.offset - c.scroll.maxOffset) < 0.5)
    }

    @Test func theContentFollowsTheFingerAndATouchStopsAFlingWithoutTapping() throws {
        let viewport = CGSize(width: 390, height: 700)
        let c = controller(rows: 40)
        let v = try canvas(c, viewport)
        _ = try v.captureHeadlessSnapshot(scaleOverride: 2.0)
        let start = c.scroll.offset
        #expect(start > 600)

        // A touch on content at rest may tap.
        c.touchBegan(now: 10)
        #expect(c.takeTouchTap())
        c.touchPanBegan(fingerY: 10, now: 10)
        c.touchPanChanged(fingerY: 110)
        #expect(abs(c.scroll.offset - (start - 100)) < 0.01)
        #expect(!c.isAutoFollow)

        // Released moving down: the content decelerates toward the start.
        c.touchPanEnded(fingerVelocityY: 2000, now: 10.02)
        _ = c.step(dt: 1.0 / 120, viewportPt: viewport, now: 10.1)
        let moving = c.scroll.offset
        #expect(moving < start - 140)
        #expect(c.touchScroller.phase == .decelerating)

        // A finger stops it where it is (on the pixel grid, within half a pixel) and it is drawn there; its lift
        // taps nothing, and nothing moves after the lift, also once the chat is drawn at rest.
        c.touchBegan(now: 10.1)
        _ = c.step(dt: 1.0 / 120, viewportPt: viewport, now: 10.4)
        #expect(abs(c.scroll.offset - moving) <= 0.25)
        _ = try v.captureHeadlessSnapshot(scaleOverride: 2.0)
        let held = c.scroll.offset
        let drawn = c.rowsOnScreenForTesting().map { "\($0.id)@\($0.screenTop)" }
        #expect(!drawn.isEmpty)
        #expect(!c.takeTouchTap())
        c.touchEnded(now: 10.5)
        #expect(c.touchScroller.phase == .idle)
        #expect(c.scroll.offset == held)
        for i in 1...3 { _ = c.step(dt: 1.0 / 120, viewportPt: viewport, now: 10.5 + Double(i) / 120) }
        _ = try v.captureHeadlessSnapshot(scaleOverride: 2.0)
        #expect(c.scroll.offset == held, "the caught fling does not move on: \(held) → \(c.scroll.offset)")
        #expect(c.rowsOnScreenForTesting().map { "\($0.id)@\($0.screenTop)" } == drawn)
    }

    /// A tap at rest on blank space or a message's body puts the keyboard away; one on a button, one that moves past
    /// the slop, a cancelled one, one during a drag and one that stops a fling do not.
    @Test func aTapOnNothingThatActsPutsTheKeyboardAwayAndATouchThatStopsAFlingDoesNot() throws {
        let viewport = CGSize(width: 390, height: 700)
        let c = controller(rows: 40)
        let v = try canvas(c, viewport)
        _ = try v.captureHeadlessSnapshot(scaleOverride: 2.0)
        var rule = ZeroKitTouchKeyboardRule()
        let p = CGPoint(x: 200, y: 300)
        func tap(at now: Double, hit: AXRole?, moveBy: CGFloat = 0, cancelled: Bool = false, drag: Bool = false) -> Bool {
            let touch = NSObject(), id = ObjectIdentifier(touch)
            c.touchBegan(now: now)
            rule.began(id, at: p, caught: c.swallowsTouchTap, hit: hit)
            if drag { rule.dragBegan() }
            c.touchEnded(now: now + 0.1)
            _ = c.takeTouchTap()
            return withExtendedLifetime(touch) { rule.ended(id, at: CGPoint(x: p.x, y: p.y + moveBy), cancelled: cancelled) }
        }
        #expect(tap(at: 10, hit: nil), "blank space")
        #expect(tap(at: 11, hit: .group), "a message's body")
        #expect(tap(at: 12, hit: nil, moveBy: 7), "within the slop")
        #expect(!tap(at: 13, hit: .button), "a button")
        #expect(!tap(at: 14, hit: .link), "a link")
        #expect(!tap(at: 15, hit: nil, moveBy: 12), "past the slop")
        #expect(!tap(at: 16, hit: nil, cancelled: true), "cancelled")
        #expect(!tap(at: 17, hit: nil, drag: true), "a drag")

        // A fling caught by the touch.
        c.touchBegan(now: 20)
        c.touchPanBegan(fingerY: 10, now: 20)
        c.touchPanChanged(fingerY: 110)
        c.touchPanEnded(fingerVelocityY: 2000, now: 20.02)
        _ = c.step(dt: 1.0 / 120, viewportPt: viewport, now: 20.1)
        #expect(c.touchScroller.phase == .decelerating)
        #expect(!tap(at: 20.1, hit: nil), "a touch that stops a fling")
    }

    // MARK: - Tap targets, sideways zones, boxes, scroll to the top

    private static func json(_ raw: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [raw])
        return String(String(data: data, encoding: .utf8)!.dropFirst().dropLast())
    }

    /// Sixteen messages, one with a code block wider than the view (a sideways zone), then a shell call with a long
    /// output, open (a box that scrolls on its own); on touch, at the latest message.
    private func zonesPane() throws -> (ZeroKitChatController, ZeroKitCanvasView, CGSize) {
        let c = ZeroKitChatController(machineId: "m1", paneId: "p1", model: nil)
        c.inputIdiom = .touch
        var upserts: [String] = []
        for i in 0..<16 {
            upserts.append(#"{"id":"a\#(i)","position":"\#((i + 1) * 100)","revision":"1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"Message \#(i) line 1\n\nMessage \#(i) line 2"}}]}"#)
        }
        let code = "Wide code:\n\n```swift\nlet a = 1\nlet groups = segments.sorted(by: bySize).reduce(into: []) { out, s in out.append([s]) } // and a comment that runs on past the edge of the view\nlet b = 2\n```"
        upserts.append(#"{"id":"code1","position":"1700","revision":"1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":\#(Self.json(code))}}]}"#)
        let longOut = (1...60).map { "output line \($0) from the shell" }.joined(separator: "\n")
        upserts.append(#"{"id":"tc2","position":"1800","revision":"1","turn_id":"t1","kind":"tool_call","call_id":"call-2","name":"run_command","tool_kind":"execute","state":"succeeded","display":{"type":"shell","command":"cat notes.txt","exit_code":0},"output":{"text":\#(Self.json(longOut))}}"#)
        c.applyPush(.apply(headerJSON: #"{"info":{"title":"Zones"}}"#, upserts: upserts, removed: []))
        let viewport = CGSize(width: 390, height: 900)
        let v = try canvas(c, viewport)
        _ = try v.captureHeadlessSnapshot(scaleOverride: 2.0)
        c.handleAction(id: "tool:tc2", pointPt: .zero, modifiers: [], clickCount: 1)
        _ = try v.captureHeadlessSnapshot(scaleOverride: 2.0)
        for i in 0..<120 { _ = c.step(dt: 1.0 / 120, viewportPt: viewport, now: 1 + Double(i) / 120) }
        c.snapToLatest()
        _ = try v.captureHeadlessSnapshot(scaleOverride: 2.0)
        // Until the rows drawn have their measured heights and the conversation rests at the latest message.
        var now = 2.0
        for _ in 0..<8 {
            let before = c.scroll.offset
            for _ in 0..<60 {
                now += 1.0 / 120
                _ = c.step(dt: 1.0 / 120, viewportPt: viewport, now: now)
            }
            _ = try v.captureHeadlessSnapshot(scaleOverride: 2.0)
            if c.scroll.offset == before && abs(c.scroll.offset - c.scroll.maxOffset) < 0.5 { break }
        }
        #expect(abs(c.scroll.offset - c.scroll.maxOffset) < 0.5, "at rest at the latest message")
        return (c, v, viewport)
    }

    /// On touch every region that acts on a tap takes taps over at least 44 pt each way where it has room (the code
    /// block's 18 pt Copy button), holds its drawn rect, stays inside its clip and overlaps no other control; a tap
    /// just above the drawn button is the button's. With a pointer (the Mac) the regions are the drawn ones.
    @Test func onTouchControlsTakeTapsOverAFingersSizeAndWithAPointerTheirDrawnSize() throws {
        let (c, v, _) = try zonesPane()
        let touch = try v.captureHeadlessSnapshot(scaleOverride: 2.0).scene
        c.inputIdiom = .pointer
        let pointer = try v.captureHeadlessSnapshot(scaleOverride: 2.0).scene
        let drawn = try #require(pointer.hitRegions.first { $0.id.hasPrefix("copy-code:") })
        #expect(abs(drawn.rectPt.height - 18) < 0.001, "the Mac's size: \(drawn.rectPt)")
        let sized = try #require(touch.hitRegions.first { $0.id == drawn.id })
        #expect(sized.rectPt.height >= 44 - 0.001 && sized.rectPt.width >= 44 - 0.001, "\(sized.rectPt)")
        #expect(sized.rectPt.contains(drawn.rectPt))
        let above = CGPoint(x: drawn.rectPt.midX, y: drawn.rectPt.minY - 10)
        #expect(touch.hitTest(pointPt: above)?.id == drawn.id)
        #expect(pointer.hitTest(pointPt: above)?.id != drawn.id)

        #expect(touch.hitRegions.map(\.id) == pointer.hitRegions.map(\.id), "the same regions in the same order")
        let acting = touch.hitRegions.filter { $0.isEnabled && $0.isInteractive && ZeroKitTouchKeyboardRule.acts($0.role) }
        #expect(acting.count >= 2, "\(acting.map(\.id))")
        let drawnRects = Dictionary(pointer.hitRegions.map { ($0.id, $0.rectPt) }, uniquingKeysWith: { a, _ in a })
        for (i, a) in acting.enumerated() {
            let mac = try #require(drawnRects[a.id])
            let shown = a.clipRectPt.map { mac.intersection($0) } ?? mac
            if shown.isNull || shown.isEmpty {
                #expect(a.rectPt == mac, "\(a.id) is not shown: its drawn rect")
                continue
            }
            #expect(a.rectPt.insetBy(dx: -0.5, dy: -0.5).contains(shown), "\(a.id) holds its shown rect")
            if let clip = a.clipRectPt { #expect(clip.insetBy(dx: -0.001, dy: -0.001).contains(a.rectPt), "\(a.id) in its clip") }
            // Controls drawn over each other (one on another) are not neighbours.
            for b in acting[(i + 1)...] where !(drawnRects[b.id] ?? .null).intersects(mac) {
                let o = a.rectPt.intersection(b.rectPt)
                #expect(o.isNull || o.width < 0.001 || o.height < 0.001, "\(a.id) and \(b.id) overlap")
            }
        }
    }

    /// On touch a link inside a paragraph keeps its own line: a tap on the line above or below it is not the link's
    /// (the text around it keeps its taps), a tap on it or just past its end is.
    @Test func onTouchALinkInRunningTextKeepsItsOwnLine() throws {
        let c = ZeroKitChatController(machineId: "m1", paneId: "p1", model: nil)
        c.inputIdiom = .touch
        let text = "Read the first part of the notes, then follow [the guide](https://example.com/guide) to its end, where the steps for the index and the segments are listed one by one with what each of them does and why."
        c.applyPush(.apply(headerJSON: #"{"info":{"title":"Links"}}"#,
                           upserts: [#"{"id":"a1","position":"100","revision":"1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":\#(Self.json(text))}}]}"#],
                           removed: []))
        let v = try canvas(c, CGSize(width: 390, height: 700))
        let scene = try v.captureHeadlessSnapshot(scaleOverride: 2.0).scene
        let links = scene.hitRegions.filter { $0.id.hasPrefix("link:") }
        let link = try #require(links.first, "\(scene.hitRegions.map(\.id))")
        #expect(link.rectPt.height < 24, "the link's own line: \(link.rectPt)")
        let line = link.rectPt.height
        for l in links {
            #expect(scene.hitTest(pointPt: CGPoint(x: l.rectPt.midX, y: l.rectPt.minY - line / 2))?.id != l.id, "the line above is not \(l.id)")
            #expect(scene.hitTest(pointPt: CGPoint(x: l.rectPt.midX, y: l.rectPt.maxY + line / 2))?.id != l.id, "the line below is not \(l.id)")
            #expect(scene.hitTest(pointPt: CGPoint(x: l.rectPt.midX, y: l.rectPt.midY))?.id == l.id)
        }
    }

    /// The first travel decides: mostly sideways and begun in a sideways zone moves that zone, sideways elsewhere
    /// nothing here; up or down begun in a box that can move that way moves the box, else the conversation.
    @Test func aDragsFirstTravelChoosesWhatItMoves() throws {
        let (c, _, _) = try zonesPane()
        let (zoneID, zone) = try #require(c.horizontalZoneRects.first { $0.key.hasPrefix("code:") })
        let box = try #require(c.nestedVerticalZones.first { $0.id == "tool-scroll:tc2:term" && $0.maxOffsetY > 100 })
        c.nestedVerticalOffsets[box.id] = 0
        let inZone = CGPoint(x: zone.midX, y: zone.midY)
        let inBox = CGPoint(x: box.rectPt.midX, y: box.rectPt.midY)
        let plain = CGPoint(x: zone.midX, y: zone.minY - 30)
        #expect(!zone.contains(plain) && !box.rectPt.contains(plain))

        #expect(c.touchPanShouldBegin(translation: CGSize(width: -10, height: 3), from: inZone))
        #expect(c.touchPanTarget == .sideways(zoneID))
        #expect(!c.touchPanShouldBegin(translation: CGSize(width: -10, height: 3), from: plain), "sideways outside a zone")
        #expect(!c.touchPanShouldBegin(translation: CGSize(width: 10, height: -2), from: inBox), "sideways in a box")
        #expect(c.touchPanShouldBegin(translation: CGSize(width: -6, height: 9), from: inZone))
        #expect(c.touchPanTarget == .page, "mostly down in a sideways zone")
        #expect(c.touchPanShouldBegin(translation: CGSize(width: 1, height: -10), from: inBox))
        #expect(c.touchPanTarget == .box(box.id), "up in a box that can show more below")
        #expect(c.touchPanShouldBegin(translation: CGSize(width: 1, height: 10), from: inBox))
        #expect(c.touchPanTarget == .page, "down in a box at its top")
        #expect(c.touchPanShouldBegin(translation: CGSize(width: 0, height: 10), from: plain))
        #expect(c.touchPanTarget == .page)
    }

    /// A sideways zone follows the finger 1:1, glides on by itself after a fling, is stopped by a finger on it (not by
    /// one elsewhere), is resisted past an end and springs back, and a fling into its end overshoots and comes to rest
    /// on it; the conversation does not move meanwhile.
    @Test func aSidewaysZoneScrollsWithItsOwnMomentumAndEndsWhileTheConversationStays() throws {
        let (c, _, viewport) = try zonesPane()
        let (id, zone) = try #require(c.horizontalZoneRects.first { $0.key.hasPrefix("code:") })
        let page = c.scroll.offset
        let p = CGPoint(x: zone.midX, y: zone.midY)
        var now = 20.0
        func frames(_ seconds: Double) {
            let end = now + seconds
            while now < end - 1e-9 {
                now += 1.0 / 120
                _ = c.step(dt: 1.0 / 120, viewportPt: viewport, now: now)
            }
        }
        func drag(by dx: CGFloat, velocity: CGFloat) {
            c.touchBegan(now: now, at: p)
            #expect(c.touchPanShouldBegin(translation: CGSize(width: dx > 0 ? 12 : -12, height: 1), from: p))
            c.touchPanBegan(finger: CGPoint(x: dx > 0 ? 12 : -12, y: 1), now: now)
            c.touchPanChanged(finger: CGPoint(x: (dx > 0 ? 12 : -12) + dx, y: 3))
            c.touchPanEnded(fingerVelocity: CGPoint(x: velocity, y: 0), now: now)
            c.touchEnded(now: now)
            _ = c.takeTouchTap()
        }

        // 1:1, then a glide.
        c.touchBegan(now: now, at: p)
        #expect(c.touchPanShouldBegin(translation: CGSize(width: -12, height: 1), from: p))
        c.touchPanBegan(finger: CGPoint(x: -12, y: 1), now: now)
        c.touchPanChanged(finger: CGPoint(x: -72, y: 4))
        #expect(abs(c.horizontalScrollOffset(for: id) - 60) < 0.01)
        #expect(c.scroll.offset == page)
        let maxX = try #require(c.touchZones[id]).scroller.maxOffset
        #expect(maxX > 150, "the zone's width past the view: \(maxX)")
        c.touchPanEnded(fingerVelocity: CGPoint(x: -300, y: 0), now: now)
        c.touchEnded(now: now)
        _ = c.takeTouchTap()
        #expect(c.touchZones[id]?.scroller.phase == .decelerating)
        frames(0.05)
        let gliding = c.horizontalScrollOffset(for: id)
        #expect(gliding > 61)

        // A touch elsewhere leaves it gliding; a touch on it stops it there, and its lift taps nothing.
        c.touchBegan(now: now, at: CGPoint(x: zone.midX, y: zone.minY - 30))
        #expect(!c.swallowsTouchTap)
        c.touchEnded(now: now)
        _ = c.takeTouchTap()
        #expect(c.touchZones[id]?.scroller.isMoving == true)
        frames(0.05)
        c.touchBegan(now: now, at: p)
        #expect(c.swallowsTouchTap)
        let caught = c.horizontalScrollOffset(for: id)
        frames(0.3)
        #expect(abs(c.horizontalScrollOffset(for: id) - caught) < 0.01)
        c.touchEnded(now: now)
        #expect(!c.takeTouchTap())
        frames(0.3)
        #expect(c.touchZones[id] == nil)
        #expect(abs(c.horizontalScrollOffset(for: id) - caught) < 0.01)
        #expect(c.scroll.offset == page)

        // A fling into the end: past it a little, then at rest on it.
        drag(by: -40, velocity: -5000)
        var furthest: Float = 0
        for _ in 0..<360 {
            frames(1.0 / 120)
            furthest = max(furthest, c.horizontalScrollOffset(for: id))
        }
        #expect(furthest > maxX + 1, "overshoots the end: \(furthest) / \(maxX)")
        #expect(c.horizontalScrollOffset(for: id) == maxX)
        #expect(c.touchZones[id] == nil)
        #expect(c.scroll.offset == page)

        // Dragged past the start: resisted, then back to it.
        c.touchBegan(now: now, at: p)
        #expect(c.touchPanShouldBegin(translation: CGSize(width: 12, height: 1), from: p))
        c.touchPanBegan(finger: CGPoint(x: 12, y: 1), now: now)
        c.touchPanChanged(finger: CGPoint(x: 12 + CGFloat(maxX) + 100, y: 2))
        let resisted = c.horizontalScrollOffset(for: id)
        #expect(resisted < 0 && resisted > -100, "\(resisted)")
        c.touchPanEnded(fingerVelocity: .zero, now: now)
        c.touchEnded(now: now)
        frames(2)
        #expect(c.horizontalScrollOffset(for: id) == 0)
        #expect(c.touchZones.isEmpty)
        #expect(c.scroll.offset == page)
    }

    /// A drag begun in a box moves the box. Keep scrolling inside output and code off: past the box's end the rest of
    /// the drag moves the conversation, which takes the fling. On: the box alone, resisted past its end and back to
    /// it, the conversation still.
    @Test func aBoxTakesADragAndKeepInsideDecidesWhatHappensPastItsEnd() throws {
        for keep in [false, true] {
            let (c, _, viewport) = try zonesPane()
            c.keepInnerScrollForTesting = keep
            let box = try #require(c.nestedVerticalZones.first { $0.id == "tool-scroll:tc2:term" && $0.maxOffsetY > 100 })
            c.nestedVerticalOffsets[box.id] = box.maxOffsetY
            let page = c.scroll.offset
            #expect(page > 300)
            let p = CGPoint(x: box.rectPt.midX, y: box.rectPt.midY)
            var now = 20.0
            c.touchBegan(now: now, at: p)
            #expect(c.touchPanShouldBegin(translation: CGSize(width: 0, height: 10), from: p))
            #expect(c.touchPanTarget == .box(box.id))
            c.touchPanBegan(finger: CGPoint(x: 0, y: 10), now: now)
            c.touchPanChanged(finger: CGPoint(x: 0, y: 10 + CGFloat(box.maxOffsetY) / 2))
            #expect(abs((c.nestedVerticalOffsets[box.id] ?? -1) - box.maxOffsetY / 2) < 0.01, "follows the finger (keep \(keep))")
            #expect(c.scroll.offset == page)
            c.touchPanChanged(finger: CGPoint(x: 0, y: 10 + CGFloat(box.maxOffsetY) + 100))
            if keep {
                let resisted = c.nestedVerticalOffsets[box.id] ?? 0
                #expect(resisted < 0 && resisted > -100, "resisted past its top: \(resisted)")
                #expect(c.scroll.offset == page, "the conversation stays")
            } else {
                #expect(abs(c.nestedVerticalOffsets[box.id] ?? -1) < 0.01, "at its top")
                #expect(abs(c.scroll.offset - (page - 100)) < 0.01, "the rest moves the conversation")
                #expect(!c.isAutoFollow)
            }
            c.touchPanEnded(fingerVelocity: CGPoint(x: 0, y: 800), now: now)
            c.touchEnded(now: now)
            let released = c.scroll.offset
            for _ in 0..<240 {
                now += 1.0 / 120
                _ = c.step(dt: 1.0 / 120, viewportPt: viewport, now: now)
            }
            #expect(abs(c.nestedVerticalOffsets[box.id] ?? -1) < 0.01, "at rest at its top (keep \(keep))")
            #expect(c.touchZones.isEmpty)
            if keep {
                #expect(c.scroll.offset == page)
            } else {
                #expect(c.scroll.offset < released - 100, "the conversation took the fling: \(released) → \(c.scroll.offset)")
            }
        }
    }

    /// A tap on the status bar takes the conversation to its start by itself; a finger stops it where it is (not a
    /// tap) and it stays; left alone it arrives at the start and rests there.
    @Test func aStatusBarTapGoesToTheStartAndAFingerStopsIt() throws {
        let viewport = CGSize(width: 390, height: 700)
        let c = controller(rows: 40)
        let v = try canvas(c, viewport)
        _ = try v.captureHeadlessSnapshot(scaleOverride: 2.0)
        let start = c.scroll.offset
        #expect(start > 600)
        c.touchScrollToTop(now: 10)
        #expect(c.touchScroller.phase == .animating)
        #expect(!c.isAutoFollow)
        _ = c.step(dt: 1.0 / 120, viewportPt: viewport, now: 10.1)
        let moving = c.scroll.offset
        #expect(moving < start - 100 && moving > 0, "\(start) → \(moving)")

        c.touchBegan(now: 10.1)
        #expect(c.swallowsTouchTap)
        for i in 1...30 { _ = c.step(dt: 1.0 / 120, viewportPt: viewport, now: 10.1 + Double(i) / 120) }
        #expect(abs(c.scroll.offset - moving) <= 0.25)
        c.touchEnded(now: 10.4)
        #expect(!c.takeTouchTap())
        let held = c.scroll.offset
        for i in 1...30 { _ = c.step(dt: 1.0 / 120, viewportPt: viewport, now: 10.4 + Double(i) / 120) }
        #expect(c.scroll.offset == held)

        c.touchScrollToTop(now: 11)
        for i in 1...80 { _ = c.step(dt: 1.0 / 120, viewportPt: viewport, now: 11 + Double(i) / 120) }
        #expect(c.scroll.offset == 0)
        #expect(c.touchScroller.phase == .idle)
        _ = try v.captureHeadlessSnapshot(scaleOverride: 2.0)
        #expect(c.rowsOnScreenForTesting().first?.id == "a0")
    }
}
#endif
