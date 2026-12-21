import AppState
import CoreGraphics
import Foundation
import Testing
@testable import ChatHost
#if os(macOS)
import AppKit
import ZeroKitCore
import ZeroKitMac

/// A canvas host that counts the frames asked for instead of drawing them; whether it is on screen is set by the test.
@MainActor final class RecordingCanvasHost: ZeroKitCanvasHost {
    let canvas: ZeroKitCanvasView
    var renderRequests = 0
    var shown = true
    init(_ canvas: ZeroKitCanvasView) { self.canvas = canvas }
    var compositor: Compositor { canvas.compositor }
    var lastScene: RenderScene? { canvas.lastScene }
    func requestRender(immediateWake: Bool) { renderRequests += 1 }
    var isRenderingIdle: Bool { false }
    var framesPerSecond: Double { 0 }
    var isOnScreen: Bool { shown }
}

/// A spinner, the waiting dots or the streaming cursor keeps frames coming only while one is drawn where it can be
/// seen; out of view, or with the canvas off screen, the canvas draws nothing until the content or the scroll position
/// changes.
@Suite("ZeroKit chat live motion", .serialized)
@MainActor
struct ZeroKitLiveMotionTests {
    static let viewport = CGSize(width: 760, height: 640)
    static let header = #"{"info":{"title":"Live"}}"#

    static func runningCall(_ id: String, position: Int, state: String = "running") -> String {
        #"{"id":"\#(id)","position":"\#(position)","revision":"\#(state == "running" ? 1 : 2)","kind":"tool_call","call_id":"c\#(id)","name":"Bash","tool_kind":"execute","state":"\#(state)","summary":"swift build","display":{"type":"shell","command":"swift build"}}"#
    }

    /// The motion fixture, with two running tool calls after it at the end of the last turn when `running`.
    @MainActor final class Rig {
        let controller: ZeroKitChatController
        let canvas: ZeroKitCanvasView
        let host: RecordingCanvasHost
        var now: CFTimeInterval = 100

        init(running: Bool = true) throws {
            _ = NSApplication.shared
            controller = ZeroKitChatController(machineId: "m1", paneId: "p1", model: nil)
            var items = ZeroKitChatMotionTests.fixture(copies: 4)
            if running {
                items += [ZeroKitLiveMotionTests.runningCall("live1", position: 90_000), ZeroKitLiveMotionTests.runningCall("live2", position: 90_010)]
            }
            controller.applyPush(.apply(headerJSON: ZeroKitLiveMotionTests.header, upserts: items, removed: []))
            canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: ZeroKitLiveMotionTests.viewport))
            canvas.controller = controller
            host = RecordingCanvasHost(canvas)
            controller.canvasHost = host
            draw()
            controller.isAutoFollow = false
        }

        func draw() {
            _ = try? canvas.captureHeadlessSnapshot(scaleOverride: 2)
        }

        /// The canvas's frame loop at 60 Hz for `seconds`: each tick steps the controller and draws a frame when the
        /// step is active or a frame was asked for. Returns the frames drawn.
        @discardableResult
        func run(_ seconds: Double) -> Int {
            var frames = 0
            for _ in 0..<Int((seconds * 60).rounded()) {
                now += 1.0 / 60.0
                let active = controller.step(dt: 1.0 / 60.0, viewportPt: ZeroKitLiveMotionTests.viewport, now: now)
                let asked = host.renderRequests > 0
                host.renderRequests = 0
                if active || asked {
                    draw()
                    frames += 1
                }
            }
            return frames
        }

        func scroll(to offset: Float) {
            controller.scroll.snapTo(offset)
            draw()
            run(1.0)
        }
    }

    @Test func aSpinnerOutOfViewAsksForNoFrames() throws {
        let rig = try Rig()
        rig.controller.showFrameRate = true
        rig.scroll(to: rig.controller.scroll.maxOffset)
        #expect(rig.run(1.0) >= 55, "the running rows are on screen: their spinners keep frames coming")

        rig.scroll(to: 0)
        #expect(rig.controller.scroll.maxOffset > Float(Self.viewport.height) * 2.5)
        #expect(!rig.controller.step(dt: 1.0 / 60.0, viewportPt: Self.viewport, now: rig.now + 1.0 / 60.0))
        #expect(rig.run(3.0) == 0, "the spinners are out of view: no frames, frame rate badge or not")

        rig.scroll(to: rig.controller.scroll.maxOffset)
        #expect(rig.run(1.0) >= 55, "scrolled back into view, the spinners move again")
    }

    @Test func aCanvasOffScreenAsksForNoFrames() throws {
        let rig = try Rig()
        rig.scroll(to: rig.controller.scroll.maxOffset)
        rig.host.shown = false
        rig.run(1.0)
        #expect(rig.run(3.0) == 0, "the window is covered: the spinners on the canvas ask for nothing")
        rig.host.shown = true
        rig.draw()
        #expect(rig.run(1.0) >= 55)
    }

    @Test func aRowFinishingOutOfViewDrawsOneFrame() throws {
        let rig = try Rig()
        rig.scroll(to: 0)
        #expect(rig.run(1.0) == 0)
        let before = rig.controller.rowsOnScreenForTesting().map(\.screenTop)
        // One of the two running rows finishes; the other still runs, out of view.
        rig.controller.applyPush(.apply(headerJSON: Self.header, upserts: [Self.runningCall("live1", position: 90_000, state: "succeeded")], removed: []))
        #expect(rig.run(2.0) == 1, "one frame for the change, then nothing")
        #expect(rig.controller.rowsOnScreenForTesting().map(\.screenTop) == before)
    }

    @Test func aRowGrowingOutOfViewDrawsOneFrame() throws {
        let rig = try Rig(running: false)
        rig.scroll(to: 0)
        #expect(rig.run(1.0) == 0)
        let before = rig.controller.rowsOnScreenForTesting().map(\.screenTop)
        let longer = Array(repeating: "A longer answer line that wraps across the column.", count: 12).joined(separator: "\\n\\n")
        rig.controller.applyPush(.apply(headerJSON: Self.header, upserts: [
            #"{"id":"a3","position":"4020","revision":"2","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"\#(longer)"}}]}"#
        ], removed: []))
        #expect(rig.run(2.0) == 1, "the row grows out of view: one frame for the change, no grow animation")
        #expect(rig.controller.rowsOnScreenForTesting().map(\.screenTop) == before)
    }
}
#endif
