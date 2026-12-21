import AppState
import CoreGraphics
import Foundation
import QuartzCore
import Testing
@testable import ChatHost
#if os(macOS)
import AppKit
import ZeroKitCore
import ZeroKitMac

/// Forwards a chat controller to its canvas and records when the canvas steps, builds and commits each frame.
@MainActor final class PacingProbePage: ZeroKitPageController {
    let inner: ZeroKitChatController
    weak var canvas: ZeroKitCanvasView?
    var onStep: ((_ called: CFTimeInterval, _ target: CFTimeInterval) -> Void)?
    var onBuild: (() -> Void)?
    var onCommit: ((_ drawableWaitMs: Double, _ appWorkMs: Double) -> Void)?
    /// Draws every frame whatever the page asks for (a canvas that animates without pause).
    var drawsEveryFrame = false
    init(_ inner: ZeroKitChatController) { self.inner = inner }

    func step(dt: Float, viewportPt: CGSize, now: CFTimeInterval) -> Bool {
        onStep?(CACurrentMediaTime(), now)
        return inner.step(dt: dt, viewportPt: viewportPt, now: now) || drawsEveryFrame
    }
    func buildScene(ctx: RenderContext, viewportPt: CGSize, scale: Float, isLightMode: Bool, hoveredID: String?,
                    focusedID: String?, pointerPt: CGPoint?) {
        onBuild?()
        inner.buildScene(ctx: ctx, viewportPt: viewportPt, scale: scale, isLightMode: isLightMode, hoveredID: hoveredID,
                         focusedID: focusedID, pointerPt: pointerPt)
    }
    func didCommitFrame(totalAppWorkMs: Double, cpuEncodeMs: Double, gpuExecMs: Double?) {
        onCommit?(canvas?.compositor.lastMetrics.drawableWaitMs ?? 0, totalAppWorkMs)
        inner.didCommitFrame(totalAppWorkMs: totalAppWorkMs, cpuEncodeMs: cpuEncodeMs, gpuExecMs: gpuExecMs)
    }
    func handleAction(id: String, pointPt: CGPoint, modifiers: KeyModifiers, clickCount: Int) {
        inner.handleAction(id: id, pointPt: pointPt, modifiers: modifiers, clickCount: clickCount)
    }
    func handleVerticalScroll(deltaY: Float, isPrecise: Bool, began: Bool, ended: Bool, isMomentum: Bool,
                              isStatelessPrecise: Bool, viewportPt: CGSize) {
        inner.handleVerticalScroll(deltaY: deltaY, isPrecise: isPrecise, began: began, ended: ended, isMomentum: isMomentum,
                                   isStatelessPrecise: isStatelessPrecise, viewportPt: viewportPt)
    }
}

/// Two real canvases side by side in an on-screen window, each on its own display link: canvas A idle, animating or
/// absent, canvas B fed a steady fingers-on scroll from a timed thread. Prints B's frame pacing per configuration.
/// Runs only with `YAHUI_PACING_PROBE=1` and an unlocked screen.
@Suite("ZeroKit pacing probe", .serialized)
@MainActor
struct ZeroKitPacingProbeTests {
    static let size = CGSize(width: 760, height: 820)

    final class ProbeLog: @unchecked Sendable {
        var frames: [Frame] = []
        var pendingEvents = 0
        var lastEventTime: CFTimeInterval = 0
        var arrivalLate: [Double] = []
        var aFrames: [(called: CFTimeInterval, target: CFTimeInterval)] = []
        var aWaits: [Double] = []
        var aWork: [Double] = []
    }

    struct Frame {
        var called: CFTimeInterval
        var target: CFTimeInterval
        var built = false
        var offset: Float = 0
        var events = 0
        var lastEventTime: CFTimeInterval = 0
        var drawableWaitMs: Double = 0
        var appWorkMs: Double = 0
    }

    static func pct(_ xs: [Double], _ p: Double) -> Double {
        guard !xs.isEmpty else { return .nan }
        let s = xs.sorted()
        return s[min(s.count - 1, max(0, Int((Double(s.count - 1) * p).rounded())))]
    }

    static func line(_ name: String, _ xs: [Double]) -> String {
        String(format: "%@ n=%d min=%.2f p50=%.2f p95=%.2f max=%.2f", name, xs.count, pct(xs, 0), pct(xs, 0.5), pct(xs, 0.95), pct(xs, 1))
    }

    static func chat(running: Bool) -> ZeroKitChatController {
        let c = ZeroKitChatController(machineId: "m1", paneId: running ? "pa" : "pb", model: nil)
        var items = ZeroKitChatMotionTests.fixture(copies: 8)
        if running {
            items += [ZeroKitLiveMotionTests.runningCall("live1", position: 90_000), ZeroKitLiveMotionTests.runningCall("live2", position: 90_010)]
        }
        c.applyPush(.apply(headerJSON: ZeroKitLiveMotionTests.header, upserts: items, removed: []))
        return c
    }

    static func spin(_ seconds: Double) {
        let end = CACurrentMediaTime() + seconds
        while CACurrentMediaTime() < end {
            _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.002))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["YAHUI_PACING_PROBE"] != nil))
    func pacingOfTwoCanvases() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.activate(ignoringOtherApps: true)
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: Self.size.width * 2 + 20, height: Self.size.height),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSView(frame: NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size))
        window.contentView = root
        window.level = .floating
        window.orderFrontRegardless()

        let chatB = Self.chat(running: false)
        let pageB = PacingProbePage(chatB)
        let canvasB = try ZeroKitCanvasView(frame: NSRect(x: Self.size.width + 20, y: 0, width: Self.size.width, height: Self.size.height))
        canvasB.controller = pageB
        pageB.canvas = canvasB
        chatB.canvasView = canvasB
        root.addSubview(canvasB)

        let chatAIdle = Self.chat(running: false)
        let chatARunning = Self.chat(running: true)
        let canvasA = try ZeroKitCanvasView(frame: NSRect(x: 0, y: 0, width: Self.size.width, height: Self.size.height))
        let pageAIdle = PacingProbePage(chatAIdle)
        let pageARunning = PacingProbePage(chatARunning)
        pageARunning.drawsEveryFrame = true
        pageAIdle.canvas = canvasA
        pageARunning.canvas = canvasA
        Self.spin(1.0)
        let screenHz = Double(window.screen?.maximumFramesPerSecond ?? 0)
        let occluded = !window.occlusionState.contains(.visible)
        var report = ["screen \(screenHz) Hz, window visible: \(!occluded), load: \(String(describing: try? String(contentsOfFile: "/private/tmp/yahui-test/zerokit-anim/load.txt", encoding: .utf8)))"]

        let log = ProbeLog()
        // A's frames and drawable waits, recorded by whichever A page is attached.
        for page in [pageAIdle, pageARunning] {
            page.onStep = { called, target in log.aFrames.append((called, target)) }
            page.onCommit = { wait, work in log.aWaits.append(wait); log.aWork.append(work) }
        }

        pageB.onStep = { called, target in log.frames.append(Frame(called: called, target: target)) }
        pageB.onBuild = {
            guard !log.frames.isEmpty else { return }
            log.frames[log.frames.count - 1].built = true
            log.frames[log.frames.count - 1].offset = chatB.scroll.offset
            log.frames[log.frames.count - 1].events = log.pendingEvents
            log.frames[log.frames.count - 1].lastEventTime = log.lastEventTime
            log.pendingEvents = 0
        }
        pageB.onCommit = { wait, work in
            guard !log.frames.isEmpty else { return }
            log.frames[log.frames.count - 1].drawableWaitMs = wait
            log.frames[log.frames.count - 1].appWorkMs = work
        }

        enum AState: String { case absent, idle, animating }
        let configs: [(AState, Double)] = [(.absent, 120), (.idle, 120), (.animating, 120), (.absent, 60), (.animating, 60)]
        for (aState, hz) in configs {
            canvasA.removeFromSuperview()
            switch aState {
            case .absent: break
            case .idle:
                canvasA.controller = pageAIdle
                chatAIdle.canvasView = canvasA
                root.addSubview(canvasA)
            case .animating:
                canvasA.controller = pageARunning
                chatARunning.canvasView = canvasA
                root.addSubview(canvasA)
            }
            chatB.isAutoFollow = false
            chatB.scroll.snapTo(chatB.scroll.maxOffset)
            canvasB.requestRender()
            Self.spin(1.5)
            log.frames.removeAll()
            log.aFrames.removeAll()
            log.aWaits.removeAll()
            log.aWork.removeAll()
            log.arrivalLate.removeAll()
            log.pendingEvents = 0
            let droppedBefore = canvasB.compositor.timingRing.summary().droppedFrames

            // The pump: fingers-on events at `hz`, each delivered to the main run loop at its time, as the system does.
            let duration = 4.0
            let count = Int(duration * hz)
            let delta: Float = Float(240.0 / hz)
            let t0 = CACurrentMediaTime() + 0.05
            let main = CFRunLoopGetMain()
            let pump = Thread {
                for k in 0..<count {
                    let t = t0 + Double(k) / hz
                    while CACurrentMediaTime() < t { usleep(200) }
                    CFRunLoopPerformBlock(main, CFRunLoopMode.commonModes.rawValue) {
                        MainActor.assumeIsolated {
                            log.arrivalLate.append((CACurrentMediaTime() - t) * 1000)
                            chatB.scrollEventTimeForTesting = t
                            canvasB.processScrollEvent(deltaX: 0, deltaY: -delta, locationPt: CGPoint(x: 6, y: 400), isPrecise: true,
                                                       phase: k == 0 ? .began : .changed, momentumPhase: [])
                            chatB.scrollEventTimeForTesting = nil
                            log.pendingEvents += 1
                            log.lastEventTime = t
                        }
                    }
                    CFRunLoopWakeUp(main)
                }
            }
            pump.qualityOfService = .userInteractive
            pump.start()
            Self.spin(duration + 0.2)
            canvasB.processScrollEvent(deltaX: 0, deltaY: 0, locationPt: CGPoint(x: 6, y: 400), isPrecise: true, phase: .ended, momentumPhase: [])
            let summary = canvasB.compositor.timingRing.summary()

            // Frames drawn from 0.3 s in to the end of the input.
            let built = log.frames.filter { $0.built && $0.target > t0 + 0.3 && $0.target < t0 + duration }
            let vsync = 1.0 / max(1, screenHz)
            var targetIntervals: [Double] = []
            var calledIntervals: [Double] = []
            var moves: [Double] = []
            var lateInFrame: [Double] = []
            var contentAge: [Double] = []
            var eventsHist: [Int: Int] = [:]
            for (i, f) in built.enumerated() {
                eventsHist[f.events, default: 0] += 1
                lateInFrame.append((f.called - (f.target - vsync)) * 1000)
                contentAge.append((f.target - f.lastEventTime) * 1000)
                if i > 0 {
                    targetIntervals.append((f.target - built[i - 1].target) * 1000)
                    calledIntervals.append((f.called - built[i - 1].called) * 1000)
                    moves.append(Double(built[i - 1].offset - f.offset))
                }
            }
            let missed = targetIntervals.filter { $0 > vsync * 1000 * 1.5 }.count
            let aBuilt = log.aWaits.count
            let aFps = Double(aBuilt) / duration
            let aFirst = log.aFrames.filter { a in built.contains { abs($0.target - a.target) < 0.001 && a.called < $0.called } }.count
            report.append("== A \(aState.rawValue), events \(Int(hz)) Hz x \(delta) pt, B frames \(built.count), missed vsyncs \(missed), ring drops \(summary.droppedFrames - droppedBefore), presented p50 \(String(format: "%.2f", summary.p50PresentedMs)) p95 \(String(format: "%.2f", summary.p95PresentedMs)) p99 \(String(format: "%.2f", summary.p99PresentedMs))")
            report.append(Self.line("  B target interval ms", targetIntervals))
            report.append(Self.line("  B callback interval ms", calledIntervals))
            report.append(Self.line("  B callback after vsync ms", lateInFrame))
            report.append(Self.line("  B move per frame pt", moves))
            report.append("  B events per frame: \(eventsHist.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: " "))")
            report.append(Self.line("  B frame target minus newest event ms", contentAge))
            report.append(Self.line("  B nextDrawable wait ms", built.map(\.drawableWaitMs)))
            report.append(Self.line("  B app work ms", built.map(\.appWorkMs)))
            report.append(Self.line("  event arrival after its time ms", log.arrivalLate))
            report.append("  A frames \(aBuilt) (\(Int(aFps)) per second), A ticks before B's in the same vsync \(aFirst) of \(built.count)")
            report.append(Self.line("  A nextDrawable wait ms", log.aWaits))
            report.append(Self.line("  A app work ms", log.aWork))
            let seq = built.prefix(90).map { "\($0.events)" }.joined()
            report.append("  B events per frame, first 90 frames: \(seq)")
            let mv = moves.prefix(60).map { String(format: "%.1f", $0) }.joined(separator: " ")
            report.append("  B moves, first 60: \(mv)")
            Self.spin(0.5)
        }
        let text = report.joined(separator: "\n")
        print(text)
        try? text.write(toFile: "/private/tmp/yahui-test/zerokit-anim/pacing-report.txt", atomically: true, encoding: .utf8)
        window.orderOut(nil)
    }
}
#endif
