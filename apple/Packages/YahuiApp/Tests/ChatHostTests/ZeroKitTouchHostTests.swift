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
}
#endif
